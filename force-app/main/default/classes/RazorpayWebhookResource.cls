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
  private static final String EVENT_ORDER_PAID = 'order.paid';
  private static final String EVENT_PAYMENT_CAPTURED = 'payment.captured';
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
      if (
        eventType == EVENT_PAID ||
        eventType == EVENT_ORDER_PAID ||
        eventType == EVENT_PAYMENT_CAPTURED
      ) {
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
   * Handles payment_link.paid, order.paid, and payment.captured events.
   * Delegates seat locking, auto-refund, and conversion to PublicRegistrationService.settleConfirmedPayment.
   */
  private static WebhookResponse handlePaymentSuccess(
    Map<String, Object> payload
  ) {
    WebhookResponse response = new WebhookResponse();

    try {
      Map<String, Object> paymentLink = extractEntity(payload, 'payment_link');
      Map<String, Object> paymentData = extractEntity(payload, 'payment');
      Map<String, Object> orderData = extractEntity(payload, 'order');

      String paymentLinkId = paymentLink != null
        ? (String) paymentLink.get('id')
        : null;
      String paymentId = paymentData != null
        ? (String) paymentData.get('id')
        : null;
      String orderId = orderData != null
        ? (String) orderData.get('id')
        : (paymentData != null ? (String) paymentData.get('order_id') : null);

      if (String.isBlank(paymentLinkId) && String.isBlank(orderId)) {
        response.message = 'Missing payment_link or order identifier in payload';
        return response;
      }

      List<Payment__c> payments = String.isNotBlank(paymentLinkId)
        ? [
            SELECT
              Id,
              Status__c,
              Lead__c,
              Event_Product__c,
              Amount__c,
              Currency_Code__c,
              Razorpay_Order_Id__c,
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
              Lead__r.Duplicate_Warning__c
            FROM Payment__c
            WHERE Razorpay_Payment_Link_Id__c = :paymentLinkId
            WITH SYSTEM_MODE
            LIMIT 1
          ]
        : [
            SELECT
              Id,
              Status__c,
              Lead__c,
              Event_Product__c,
              Amount__c,
              Currency_Code__c,
              Razorpay_Order_Id__c,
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
              Lead__r.Duplicate_Warning__c
            FROM Payment__c
            WHERE Razorpay_Order_Id__c = :orderId
            WITH SYSTEM_MODE
            LIMIT 1
          ];

      if (payments.isEmpty()) {
        response.message =
          'Payment record not found for ' +
          (String.isNotBlank(paymentLinkId) ? paymentLinkId : orderId);
        return response;
      }

      Payment__c payment = payments[0];
      if (payment.Status__c == 'Paid') {
        response.success = true;
        response.message = 'Payment already processed';
        response.status = 'Already Processed';
        return response;
      }

      String outcome = PublicRegistrationService.settleConfirmedPayment(
        payment,
        paymentId
      );
      response.success = true;
      response.status = outcome;
      response.message = outcome == 'Refund Initiated'
        ? 'Event sold out - refund initiated'
        : 'Payment processed successfully';
      return response;
    } catch (Exception ex) {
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
      String orderId = paymentData != null
        ? (String) paymentData.get('order_id')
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
      if (payments.isEmpty() && String.isNotBlank(orderId)) {
        payments = [
          SELECT Id, Status__c, Lead__c, Lead__r.Group_Key__c
          FROM Payment__c
          WHERE Razorpay_Order_Id__c = :orderId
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
}
