/**
 * REST Resource for handling Razorpay webhook callbacks.
 * URL: /services/apexrest/razorpay/webhook
 *
 * Handles events:
 * - payment_link.paid: Processes successful payments and converts Lead to Opportunity
 * - payment_link.expired: Marks payment as expired
 * - payment.failed: Marks payment as failed
 */
@RestResource(urlMapping='/razorpay/webhook')
global without sharing class RazorpayWebhookResource {
  private static final String EVENT_PAID = 'payment_link.paid';
  private static final String EVENT_EXPIRED = 'payment_link.expired';
  private static final String EVENT_FAILED = 'payment.failed';

  global class WebhookRequest {
    global String event;
    global Map<String, Object> payload;
    global Long created_at;
  }

  global class WebhookResponse {
    global Boolean success;
    global String message;
    global String status;
  }

  /**
   * Handles incoming webhook POST requests from Razorpay.
   */
  @HttpPost
  global static WebhookResponse handleWebhook() {
    RestRequest req = RestContext.request;
    RestResponse res = RestContext.response;

    WebhookResponse response = new WebhookResponse();
    response.success = false;

    try {
      // Get raw body and signature (case-insensitive because Site proxies lowercase headers)
      String rawBody = req.requestBody.toString();
      String signature = null;
      for (String headerKey : req.headers.keySet()) {
        if (
          headerKey != null &&
          headerKey.equalsIgnoreCase('X-Razorpay-Signature')
        ) {
          signature = req.headers.get(headerKey);
          break;
        }
      }

      // Verify signature
      if (!RazorpayService.verifyWebhookSignature(rawBody, signature)) {
        res.statusCode = 401;
        response.message = 'Invalid signature';
        return response;
      }

      // Parse webhook payload (deserializeUntyped required because payload has nested Maps)
      Map<String, Object> rawWebhook = (Map<String, Object>) JSON.deserializeUntyped(
        rawBody
      );
      String eventType = rawWebhook != null
        ? (String) rawWebhook.get('event')
        : null;
      Map<String, Object> payload = rawWebhook != null
        ? (Map<String, Object>) rawWebhook.get('payload')
        : null;

      if (String.isBlank(eventType) || payload == null) {
        res.statusCode = 400;
        response.message = 'Invalid payload';
        return response;
      }

      // Route to appropriate handler
      if (eventType == EVENT_PAID) {
        return handlePaymentSuccess(payload);
      } else if (eventType == EVENT_EXPIRED) {
        return handlePaymentExpired(payload);
      } else if (eventType == EVENT_FAILED) {
        return handlePaymentFailed(payload);
      } else {
        // Unknown event type - acknowledge but don't process
        res.statusCode = 200;
        response.success = true;
        response.message = 'Event type not handled: ' + eventType;
        return response;
      }
    } catch (Exception ex) {
      System.debug(
        LoggingLevel.ERROR,
        'Webhook processing error: ' + ex.getMessage()
      );
      System.debug(LoggingLevel.ERROR, ex.getStackTraceString());
      res.statusCode = 500;
      response.message = 'Internal error processing webhook';
      return response;
    }
  }

  /**
   * Handles payment_link.paid event.
   * Converts Lead to Account/Contact/Opportunity and confirms booking.
   */
  private static WebhookResponse handlePaymentSuccess(
    Map<String, Object> payload
  ) {
    WebhookResponse response = new WebhookResponse();
    Savepoint sp = Database.setSavepoint();

    try {
      // Extract payment link data (supports both Razorpay .entity wrapper and flat map)
      Map<String, Object> paymentLink = extractEntity(payload, 'payment_link');
      Map<String, Object> paymentData = extractEntity(payload, 'payment');

      if (paymentLink == null) {
        response.message = 'Missing payment_link in payload';
        return response;
      }

      String paymentLinkId = (String) paymentLink.get('id');
      String paymentId = paymentData != null
        ? (String) paymentData.get('id')
        : null;

      // Look up Payment__c record
      List<Payment__c> payments = [
        SELECT
          Id,
          Status__c,
          Lead__c,
          Event_Product__c,
          Amount__c,
          Currency_Code__c,
          Lead__r.Id,
          Lead__r.FirstName,
          Lead__r.LastName,
          Lead__r.Email,
          Lead__r.Phone,
          Lead__r.Company,
          Lead__r.Title,
          Lead__r.Status,
          Lead__r.Is_VIP_Request__c,
          Lead__r.Qualification__c,
          Lead__r.Years_of_Experience__c,
          Lead__r.Group_Key__c,
          Lead__r.Group_Seat_Count__c,
          Lead__r.Primary_Group_Lead__c,
          Lead__r.Potential_Duplicate__c,
          Lead__r.Duplicate_Warning__c,
          Event_Product__r.Id,
          Event_Product__r.Name,
          Event_Product__r.Remaining_Seats__c,
          Event_Product__r.Start_DateTime__c,
          Event_Product__r.Allow_Special_Requests__c,
          Event_Product__r.Ticket_Price__c,
          Event_Product__r.CreatedById
        FROM Payment__c
        WHERE Razorpay_Payment_Link_Id__c = :paymentLinkId
        WITH SYSTEM_MODE
        LIMIT 1
      ];

      if (payments.isEmpty()) {
        response.message =
          'Payment record not found for link: ' + paymentLinkId;
        return response;
      }

      Payment__c payment = payments[0];

      // Idempotency check - if already paid, return success
      if (payment.Status__c == 'Paid') {
        response.success = true;
        response.message = 'Payment already processed';
        response.status = 'Already Processed';
        return response;
      }

      // Lock Product2 record to check seat availability
      List<Product2> products = [
        SELECT
          Id,
          Name,
          Remaining_Seats__c,
          Allow_Special_Requests__c,
          Ticket_Price__c,
          Start_DateTime__c,
          CreatedById
        FROM Product2
        WHERE Id = :payment.Event_Product__c
        WITH SYSTEM_MODE
        FOR UPDATE
      ];

      if (products.isEmpty()) {
        Database.rollback(sp);
        response.message = 'Event not found';
        return response;
      }

      Product2 eventProduct = products[0];
      Lead leadRecord = payment.Lead__r;

      List<Lead> groupLeads = String.isNotBlank(leadRecord.Group_Key__c)
        ? [
            SELECT
              Id,
              FirstName,
              LastName,
              Email,
              Phone,
              Company,
              Title,
              Status,
              Is_VIP_Request__c,
              Qualification__c,
              Years_of_Experience__c,
              Group_Key__c,
              Group_Seat_Count__c,
              Primary_Group_Lead__c,
              Potential_Duplicate__c,
              Duplicate_Warning__c
            FROM Lead
            WHERE
              Group_Key__c = :leadRecord.Group_Key__c
              AND IsConverted = FALSE
            WITH SYSTEM_MODE
            ORDER BY Primary_Group_Lead__c NULLS FIRST, CreatedDate ASC
          ]
        : new List<Lead>{ leadRecord };
      if (groupLeads.isEmpty()) {
        groupLeads.add(leadRecord);
      }

      Integer expectedSeatCount = (leadRecord.Group_Seat_Count__c != null &&
        leadRecord.Group_Seat_Count__c > groupLeads.size())
        ? leadRecord.Group_Seat_Count__c.intValue()
        : groupLeads.size();

      // **SOLD-OUT / PARTIAL GROUP CAPACITY RACE CONDITION CHECK**
      // Must hold enough regular seats for the entire group or refund cleanly.
      if (
        !leadRecord.Is_VIP_Request__c &&
        eventProduct.Remaining_Seats__c < expectedSeatCount
      ) {
        // Mark payment for full refund
        payment.Status__c = 'Refund Required';
        payment.Failure_Reason__c = 'Event sold out - automatic refund initiated';
        payment.Razorpay_Payment_Id__c = paymentId;
        update as system payment;

        // Update all group Leads to waitlist
        for (Lead gl : groupLeads) {
          gl.Status = 'Closed - Not Converted';
          gl.LeadSource = 'Event Waitlist';
        }
        update as system groupLeads;

        // Enqueue full refund
        if (String.isNotBlank(paymentId)) {
          System.enqueueJob(
            new RazorpayService.RefundPaymentQueueable(
              paymentId,
              payment.Amount__c,
              payment.Id,
              true
            )
          );
        }

        // Send apology email
        sendRefundNotificationEmail(leadRecord, eventProduct);

        response.success = true;
        response.message = 'Event sold out - refund initiated';
        response.status = 'Refund Initiated';
        return response;
      }

      // **NORMAL SUCCESS PATH - Bulk Convert Group Leads to Accounts/Contacts/Opportunities**

      // Determine owner for new records
      Id ownerId = resolveInternalOwnerId(eventProduct.CreatedById);
      if (ownerId == null) {
        Database.rollback(sp);
        response.message = 'No active internal user available for record ownership';
        return response;
      }

      String stageName = leadRecord.Is_VIP_Request__c
        ? 'Approved'
        : 'Confirmed';
      Decimal unitPrice = groupLeads.size() > 0 &&
        payment.Amount__c != null
        ? (payment.Amount__c / groupLeads.size())
            .setScale(2, RoundingMode.HALF_UP)
        : payment.Amount__c;

      List<Opportunity> createdOpps = PublicRegistrationService.convertGroupLeadsAndCreateBookings(
        groupLeads,
        eventProduct,
        ownerId,
        stageName,
        leadRecord.Group_Key__c,
        payment.Id,
        unitPrice,
        paymentId,
        false,
        true
      );

      // Update Payment__c record
      payment.Status__c = 'Paid';
      payment.Opportunity__c = createdOpps.isEmpty() ? null : createdOpps[0].Id;
      payment.Razorpay_Payment_Id__c = paymentId;
      payment.Paid_At__c = System.now();
      update as system payment;

      response.success = true;
      response.message = 'Payment processed successfully';
      response.status = 'Confirmed';
      return response;
    } catch (Exception ex) {
      Database.rollback(sp);
      System.debug(
        LoggingLevel.ERROR,
        'Payment success handler error: ' + ex.getMessage()
      );
      System.debug(LoggingLevel.ERROR, ex.getStackTraceString());
      response.message = 'Error processing payment: ' + ex.getMessage();
      return response;
    }
  }

  /**
   * Handles payment_link.expired event.
   */
  private static WebhookResponse handlePaymentExpired(
    Map<String, Object> payload
  ) {
    WebhookResponse response = new WebhookResponse();

    try {
      Map<String, Object> paymentLink = extractEntity(payload, 'payment_link');
      if (paymentLink == null) {
        response.message = 'Missing payment_link in payload';
        return response;
      }
      String paymentLinkId = (String) paymentLink.get('id');

      List<Payment__c> payments = [
        SELECT
          Id,
          Status__c,
          Lead__c,
          Lead__r.Is_VIP_Request__c,
          Lead__r.Group_Key__c
        FROM Payment__c
        WHERE Razorpay_Payment_Link_Id__c = :paymentLinkId
        WITH SYSTEM_MODE
        LIMIT 1
      ];

      if (!payments.isEmpty()) {
        Payment__c payment = payments[0];
        payment.Status__c = 'Expired';
        update as system payment;

        String targetStatus = payment.Lead__r.Is_VIP_Request__c
          ? 'VIP Payment Expired'
          : 'Payment Failed';
        updateGroupLeadsStatus(
          payment.Lead__c,
          payment.Lead__r.Group_Key__c,
          targetStatus
        );
      }

      response.success = true;
      response.message = 'Payment expiration processed';
      return response;
    } catch (Exception ex) {
      System.debug(
        LoggingLevel.ERROR,
        'Payment expired handler error: ' + ex.getMessage()
      );
      response.message = 'Error processing expiration';
      return response;
    }
  }

  /**
   * Handles payment.failed event.
   */
  private static WebhookResponse handlePaymentFailed(
    Map<String, Object> payload
  ) {
    WebhookResponse response = new WebhookResponse();

    try {
      Map<String, Object> paymentData = extractEntity(payload, 'payment');
      Map<String, Object> paymentLink = extractEntity(payload, 'payment_link');
      if (paymentData == null && paymentLink == null) {
        response.message = 'Missing payment in payload';
        return response;
      }
      String paymentId = paymentData != null
        ? (String) paymentData.get('id')
        : null;
      String paymentLinkId = paymentLink != null
        ? (String) paymentLink.get('id')
        : null;
      String errorReason = paymentData != null
        ? (String) paymentData.get('error_reason')
        : null;

      Id noteLeadId;
      if (
        paymentData != null &&
        paymentData.get('notes') instanceof Map<String, Object>
      ) {
        Map<String, Object> notes = (Map<String, Object>) paymentData.get(
          'notes'
        );
        String rawLeadId = notes != null ? (String) notes.get('lead_id') : null;
        if (String.isNotBlank(rawLeadId)) {
          try {
            noteLeadId = Id.valueOf(rawLeadId.trim());
          } catch (Exception ignoreEx) {
            noteLeadId = null;
          }
        }
      }

      List<Payment__c> payments = new List<Payment__c>();
      if (String.isNotBlank(paymentLinkId)) {
        payments = [
          SELECT Id, Status__c, Lead__c, Lead__r.Group_Key__c
          FROM Payment__c
          WHERE Razorpay_Payment_Link_Id__c = :paymentLinkId
          WITH SYSTEM_MODE
          ORDER BY CreatedDate DESC
          LIMIT 1
        ];
      }
      if (payments.isEmpty() && String.isNotBlank(paymentId)) {
        payments = [
          SELECT Id, Status__c, Lead__c, Lead__r.Group_Key__c
          FROM Payment__c
          WHERE Razorpay_Payment_Id__c = :paymentId
          WITH SYSTEM_MODE
          ORDER BY CreatedDate DESC
          LIMIT 1
        ];
      }
      if (payments.isEmpty() && noteLeadId != null) {
        payments = [
          SELECT Id, Status__c, Lead__c, Lead__r.Group_Key__c
          FROM Payment__c
          WHERE Lead__c = :noteLeadId AND Status__c = 'Pending'
          WITH SYSTEM_MODE
          ORDER BY CreatedDate DESC
          LIMIT 1
        ];
      }

      if (!payments.isEmpty()) {
        Payment__c payment = payments[0];
        payment.Status__c = 'Failed';
        if (String.isNotBlank(paymentId)) {
          payment.Razorpay_Payment_Id__c = paymentId;
        }
        payment.Failure_Reason__c = errorReason;
        update as system payment;

        updateGroupLeadsStatus(
          payment.Lead__c,
          payment.Lead__r.Group_Key__c,
          'Payment Failed'
        );
      }

      response.success = true;
      response.message = 'Payment failure processed';
      return response;
    } catch (Exception ex) {
      System.debug(
        LoggingLevel.ERROR,
        'Payment failed handler error: ' + ex.getMessage()
      );
      response.message = 'Error processing failure';
      return response;
    }
  }

  private static void updateGroupLeadsStatus(
    Id primaryLeadId,
    String groupKey,
    String newStatus
  ) {
    List<Lead> toUpdate = String.isNotBlank(groupKey)
      ? [
          SELECT Id
          FROM Lead
          WHERE Group_Key__c = :groupKey AND IsConverted = FALSE
          WITH SYSTEM_MODE
        ]
      : new List<Lead>();

    if (toUpdate.isEmpty() && primaryLeadId != null) {
      toUpdate.add(new Lead(Id = primaryLeadId));
    }

    for (Lead l : toUpdate) {
      l.Status = newStatus;
    }
    if (!toUpdate.isEmpty()) {
      update as system toUpdate;
    }
  }

  private static Map<String, Object> extractEntity(
    Map<String, Object> payload,
    String key
  ) {
    if (payload == null || !payload.containsKey(key)) {
      return null;
    }
    Map<String, Object> wrapper = (Map<String, Object>) payload.get(key);
    if (wrapper != null && wrapper.containsKey('entity')) {
      return (Map<String, Object>) wrapper.get('entity');
    }
    return wrapper;
  }

  /**
   * Resolves an active internal user for record ownership.
   */
  private static Id resolveInternalOwnerId(Id preferredOwnerId) {
    if (preferredOwnerId != null) {
      List<User> preferred = [
        SELECT Id
        FROM User
        WHERE
          Id = :preferredOwnerId
          AND IsActive = TRUE
          AND UserType = 'Standard'
        WITH SYSTEM_MODE
        LIMIT 1
      ];
      if (!preferred.isEmpty()) {
        return preferred[0].Id;
      }
    }

    List<User> organizers = [
      SELECT Id
      FROM User
      WHERE
        IsActive = TRUE
        AND UserType = 'Standard'
        AND Profile.Name = 'Event_Organizer'
      WITH SYSTEM_MODE
      LIMIT 1
    ];
    if (!organizers.isEmpty()) {
      return organizers[0].Id;
    }

    List<User> admins = [
      SELECT Id
      FROM User
      WHERE
        IsActive = TRUE
        AND UserType = 'Standard'
        AND Profile.Name = 'System Administrator'
      WITH SYSTEM_MODE
      LIMIT 1
    ];
    return admins.isEmpty() ? null : admins[0].Id;
  }

  /**
   * Sends refund notification email to attendee.
   */
  private static void sendRefundNotificationEmail(
    Lead leadRecord,
    Product2 eventProduct
  ) {
    try {
      List<OrgWideEmailAddress> owes = [
        SELECT Id
        FROM OrgWideEmailAddress
        WHERE Address = 'workevoqdipak@gmail.com'
        WITH SYSTEM_MODE
        LIMIT 1
      ];

      String greeting = String.isBlank(leadRecord.FirstName)
        ? 'there'
        : leadRecord.FirstName;

      String body =
        'Hi ' +
        greeting +
        ',\n\n' +
        'We sincerely apologize, but ' +
        eventProduct.Name +
        ' has reached full capacity.\n\n' +
        'Your payment has been automatically refunded to your original payment method within 5-7 business days.\n\n' +
        'You have been added to our waitlist and will be notified if seats become available.\n\n' +
        'We appreciate your interest and hope to see you at future events!\n\n' +
        'Best regards,\n' +
        'The Events Team';

      Messaging.SingleEmailMessage mail = new Messaging.SingleEmailMessage();
      mail.setToAddresses(new List<String>{ leadRecord.Email });
      mail.setSubject('Event Sold Out - Refund Initiated');
      mail.setPlainTextBody(body);

      if (!owes.isEmpty()) {
        mail.setOrgWideEmailAddressId(owes[0].Id);
      }

      Messaging.sendEmail(
        new List<Messaging.SingleEmailMessage>{ mail },
        false
      );
    } catch (Exception ex) {
      System.debug(
        LoggingLevel.ERROR,
        'Refund notification email failed: ' + ex.getMessage()
      );
    }
  }
}
