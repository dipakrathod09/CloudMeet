/**
 * Service class for Razorpay payment integration.
 * Handles payment link creation, refunds, and webhook signature verification.
 */
public without sharing class RazorpayService {
  private static final String NAMED_CREDENTIAL = 'callout:Razorpay_API';
  private static final Integer DEFAULT_EXPIRY_MINUTES = 60;

  public class RazorpayException extends Exception {
  }

  public class PaymentLinkResponse {
    public String id;
    public String short_url;
    public Long expire_by;
    public Integer amount;
    public String currencyCode; // mapped manually — 'currency' is a reserved word in Apex
    public String status;
  }

  public class RefundResponse {
    public String id;
    public String payment_id;
    public Integer amount;
    public String currency_code;
    public String status;
  }

  public class OrderResponse {
    public String id;
    public Integer amount;
    public String currencyCode;
    public String status;
    public String receipt;
  }

  public class PaymentDetails {
    public String id;
    public String order_id;
    public String status;
    public Integer amount;
    public String currencyCode;
  }

  /**
   * Creates a Razorpay Order for in-page Checkout Modal (no redirect).
   */
  public static OrderResponse createOrder(
    Lead leadRecord,
    Product2 eventProduct,
    Decimal amount
  ) {
    if (
      leadRecord == null ||
      eventProduct == null ||
      amount == null ||
      amount <= 0
    ) {
      throw new RazorpayException('Invalid parameters for order creation.');
    }

    try {
      Razorpay_Settings__mdt settings = getRazorpaySettings();
      Integer amountInPaise = Integer.valueOf(amount * 100);
      Integer seatCount = (leadRecord.Group_Seat_Count__c != null &&
        leadRecord.Group_Seat_Count__c > 1 &&
        !leadRecord.Is_VIP_Request__c)
        ? leadRecord.Group_Seat_Count__c.intValue()
        : 1;

      Map<String, Object> requestBody = new Map<String, Object>{
        'amount' => amountInPaise,
        'currency' => String.isNotBlank(settings.Default_Currency__c)
          ? settings.Default_Currency__c
          : 'INR',
        'receipt' => String.valueOf(leadRecord.Id),
        'payment_capture' => 1,
        'notes' => new Map<String, String>{
          'lead_id' => leadRecord.Id,
          'event_id' => eventProduct.Id,
          'event_name' => eventProduct.Name,
          'seat_count' => String.valueOf(seatCount)
        }
      };

      HttpRequest req = new HttpRequest();
      req.setEndpoint(NAMED_CREDENTIAL + '/v1/orders');
      req.setMethod('POST');
      req.setHeader('Content-Type', 'application/json');
      req.setBody(JSON.serialize(requestBody));
      req.setTimeout(30000);

      HttpResponse res = new Http().send(req);
      if (res.getStatusCode() == 200 || res.getStatusCode() == 201) {
        Map<String, Object> raw = (Map<String, Object>) JSON.deserializeUntyped(
          res.getBody()
        );
        OrderResponse order = new OrderResponse();
        order.id = (String) raw.get('id');
        order.status = (String) raw.get('status');
        order.receipt = (String) raw.get('receipt');
        order.currencyCode = (String) raw.get('currency');
        Object amtRaw = raw.get('amount');
        if (amtRaw != null) {
          order.amount = Integer.valueOf(String.valueOf(amtRaw));
        }
        return order;
      }
      throw new RazorpayException(
        'Razorpay order API error: ' +
          res.getStatusCode() +
          ' - ' +
          res.getBody()
      );
    } catch (RazorpayException ex) {
      throw ex;
    } catch (Exception ex) {
      throw new RazorpayException('Failed to create order: ' + ex.getMessage());
    }
  }

  /**
   * Creates or reuses an active Pending Payment__c backed by a Razorpay Order ID.
   * Performs HTTP callout BEFORE DML so it runs safely inside @AuraEnabled transactions.
   */
  public static Payment__c createAndPersistOrder(Id leadId) {
    if (leadId == null) {
      throw new RazorpayException('Lead ID is required.');
    }

    List<Payment__c> existing = [
      SELECT Id, Razorpay_Order_Id__c, Amount__c, Currency_Code__c, Status__c
      FROM Payment__c
      WHERE
        Lead__c = :leadId
        AND Status__c = 'Pending'
        AND Razorpay_Order_Id__c != NULL
        AND Expires_At__c > :System.now()
      WITH SYSTEM_MODE
      ORDER BY CreatedDate DESC
      LIMIT 1
    ];
    if (!existing.isEmpty()) {
      return existing[0];
    }

    List<Lead> leads = [
      SELECT
        Id,
        FirstName,
        LastName,
        Email,
        Phone,
        Event_Product__c,
        Event_Product__r.Name,
        Event_Product__r.Ticket_Price__c,
        Group_Seat_Count__c,
        Is_VIP_Request__c
      FROM Lead
      WHERE Id = :leadId
      WITH SYSTEM_MODE
      LIMIT 1
    ];
    if (leads.isEmpty()) {
      throw new RazorpayException('Lead not found: ' + leadId);
    }

    Lead leadRecord = leads[0];
    if (
      leadRecord.Event_Product__r?.Ticket_Price__c == null ||
      leadRecord.Event_Product__r.Ticket_Price__c <= 0
    ) {
      throw new RazorpayException('Invalid ticket price for Lead: ' + leadId);
    }

    Integer seatCount = (leadRecord.Group_Seat_Count__c != null &&
      leadRecord.Group_Seat_Count__c > 1 &&
      !leadRecord.Is_VIP_Request__c)
      ? leadRecord.Group_Seat_Count__c.intValue()
      : 1;
    Decimal totalAmount =
      leadRecord.Event_Product__r.Ticket_Price__c * seatCount;

    OrderResponse order = createOrder(
      leadRecord,
      leadRecord.Event_Product__r,
      totalAmount
    );

    Payment__c payment = new Payment__c(
      Lead__c = leadId,
      Event_Product__c = leadRecord.Event_Product__c,
      Amount__c = totalAmount,
      Currency_Code__c = String.isNotBlank(order.currencyCode)
        ? order.currencyCode
        : 'INR',
      Status__c = 'Pending',
      Razorpay_Order_Id__c = order.id,
      Expires_At__c = System.now().addMinutes(DEFAULT_EXPIRY_MINUTES)
    );
    insert as system payment;
    return payment;
  }

  /**
   * Verifies a captured/authorized Razorpay payment server-side via Named Credential.
   */
  public static PaymentDetails fetchPayment(String razorpayPaymentId) {
    if (String.isBlank(razorpayPaymentId)) {
      throw new RazorpayException('Payment ID is required.');
    }

    HttpRequest req = new HttpRequest();
    req.setEndpoint(
      NAMED_CREDENTIAL +
        '/v1/payments/' +
        EncodingUtil.urlEncode(razorpayPaymentId.trim(), 'UTF-8')
    );
    req.setMethod('GET');
    req.setTimeout(30000);

    HttpResponse res = new Http().send(req);
    if (res.getStatusCode() != 200) {
      throw new RazorpayException(
        'Razorpay payment lookup failed: ' +
          res.getStatusCode() +
          ' - ' +
          res.getBody()
      );
    }

    Map<String, Object> raw = (Map<String, Object>) JSON.deserializeUntyped(
      res.getBody()
    );
    PaymentDetails details = new PaymentDetails();
    details.id = (String) raw.get('id');
    details.order_id = (String) raw.get('order_id');
    details.status = (String) raw.get('status');
    details.currencyCode = (String) raw.get('currency');
    Object amtRaw = raw.get('amount');
    if (amtRaw != null) {
      details.amount = Integer.valueOf(String.valueOf(amtRaw));
    }
    return details;
  }

  /**
   * Creates a Razorpay payment link for a Lead registration.
   *
   * @param leadRecord The Lead record for which payment link is being created
   * @param eventProduct The Product2 (Event) record
   * @param amount The payment amount in rupees (will be converted to paise)
   * @param expiryMinutes Payment link expiry time in minutes
   * @return PaymentLinkResponse containing payment link details
   */
  public static PaymentLinkResponse createPaymentLink(
    Lead leadRecord,
    Product2 eventProduct,
    Decimal amount,
    Integer expiryMinutes
  ) {
    if (
      leadRecord == null ||
      eventProduct == null ||
      amount == null ||
      amount <= 0
    ) {
      throw new RazorpayException(
        'Invalid parameters for payment link creation.'
      );
    }

    try {
      // Get settings from Custom Metadata
      Razorpay_Settings__mdt settings = getRazorpaySettings();

      // Convert amount to paise (Razorpay uses smallest currency unit)
      Integer amountInPaise = Integer.valueOf(amount * 100);

      // Calculate expiry timestamp (Unix timestamp in seconds)
      Long expireBy =
        System.now()
          .addMinutes(
            expiryMinutes != null ? expiryMinutes : DEFAULT_EXPIRY_MINUTES
          )
          .getTime() / 1000;

      // Build callback URL
      String callbackUrl = buildCallbackUrl(settings, leadRecord.Id);

      Integer seatCount = (leadRecord.Group_Seat_Count__c != null &&
        leadRecord.Group_Seat_Count__c > 1)
        ? leadRecord.Group_Seat_Count__c.intValue()
        : 1;
      String descSuffix = seatCount > 1 ? ' (' + seatCount + ' seats)' : '';

      // Prepare request body
      Map<String, Object> requestBody = new Map<String, Object>{
        'amount' => amountInPaise,
        'currency' => String.isNotBlank(settings.Default_Currency__c)
          ? settings.Default_Currency__c
          : 'INR',
        'description' => 'Event Registration - ' +
        eventProduct.Name +
        descSuffix,
        'customer' => new Map<String, Object>{
          'name' => (leadRecord.FirstName != null
            ? leadRecord.FirstName + ' '
            : '') + leadRecord.LastName,
          'email' => leadRecord.Email,
          'contact' => leadRecord.Phone
        },
        'callback_url' => callbackUrl,
        'callback_method' => 'get',
        'expire_by' => expireBy,
        'reference_id' => leadRecord.Id,
        'notes' => new Map<String, String>{
          'lead_id' => leadRecord.Id,
          'event_id' => eventProduct.Id,
          'event_name' => eventProduct.Name,
          'seat_count' => String.valueOf(seatCount)
        }
      };

      // Make HTTP callout
      HttpRequest req = new HttpRequest();
      req.setEndpoint(NAMED_CREDENTIAL + '/v1/payment_links');
      req.setMethod('POST');
      req.setHeader('Content-Type', 'application/json');
      req.setBody(JSON.serialize(requestBody));
      req.setTimeout(120000);

      Http http = new Http();
      HttpResponse res = http.send(req);

      if (res.getStatusCode() == 200 || res.getStatusCode() == 201) {
        // Deserialize manually because 'currency' is a reserved word in Apex
        Map<String, Object> raw = (Map<String, Object>) JSON.deserializeUntyped(
          res.getBody()
        );
        PaymentLinkResponse response = new PaymentLinkResponse();
        response.id = (String) raw.get('id');
        response.short_url = (String) raw.get('short_url');
        response.status = (String) raw.get('status');
        response.amount = (Integer) raw.get('amount');
        response.currencyCode = (String) raw.get('currency');
        Object expireByRaw = raw.get('expire_by');
        if (expireByRaw != null) {
          response.expire_by = Long.valueOf(String.valueOf(expireByRaw));
        }
        return response;
      } else {
        String errorMsg =
          'Razorpay API error: ' +
          res.getStatusCode() +
          ' - ' +
          res.getBody();
        System.debug(LoggingLevel.ERROR, errorMsg);
        throw new RazorpayException(errorMsg);
      }
    } catch (Exception ex) {
      System.debug(
        LoggingLevel.ERROR,
        'Payment link creation failed: ' + ex.getMessage()
      );
      throw new RazorpayException(
        'Failed to create payment link: ' + ex.getMessage()
      );
    }
  }

  /**
   * Refunds a payment (used for sold-out race conditions or cancellations).
   *
   * @param razorpayPaymentId The Razorpay payment ID to refund
   * @param amount The refund amount in rupees (null for full refund)
   * @return RefundResponse containing refund details
   */
  public static RefundResponse refundPayment(
    String razorpayPaymentId,
    Decimal amount
  ) {
    if (String.isBlank(razorpayPaymentId)) {
      throw new RazorpayException('Payment ID is required for refund.');
    }

    try {
      Map<String, Object> requestBody = new Map<String, Object>();

      if (amount != null && amount > 0) {
        requestBody.put('amount', Integer.valueOf(amount * 100));
      }

      HttpRequest req = new HttpRequest();
      req.setEndpoint(
        NAMED_CREDENTIAL + '/v1/payments/' + razorpayPaymentId + '/refund'
      );
      req.setMethod('POST');
      req.setHeader('Content-Type', 'application/json');
      req.setBody(JSON.serialize(requestBody));
      req.setTimeout(120000);

      Http http = new Http();
      HttpResponse res = http.send(req);

      if (res.getStatusCode() == 200 || res.getStatusCode() == 201) {
        RefundResponse response = (RefundResponse) JSON.deserialize(
          res.getBody(),
          RefundResponse.class
        );
        return response;
      } else {
        String errorMsg =
          'Razorpay refund error: ' +
          res.getStatusCode() +
          ' - ' +
          res.getBody();
        System.debug(LoggingLevel.ERROR, errorMsg);
        throw new RazorpayException(errorMsg);
      }
    } catch (Exception ex) {
      System.debug(
        LoggingLevel.ERROR,
        'Payment refund failed: ' + ex.getMessage()
      );
      throw new RazorpayException(
        'Failed to process refund: ' + ex.getMessage()
      );
    }
  }

  /**
   * Verifies the webhook signature from Razorpay.
   *
   * @param rawBody The raw webhook payload body
   * @param signature The X-Razorpay-Signature header value
   * @return true if signature is valid, false otherwise
   */
  public static Boolean verifyWebhookSignature(
    String rawBody,
    String signature
  ) {
    if (String.isBlank(rawBody) || String.isBlank(signature)) {
      return false;
    }

    try {
      Razorpay_Settings__mdt settings = getRazorpaySettings();

      if (String.isBlank(settings.Web__c)) {
        System.debug(
          LoggingLevel.ERROR,
          'Webhook secret not configured in Razorpay_Settings__mdt'
        );
        return false;
      }

      // Generate HMAC-SHA256 signature
      Blob secretBlob = Blob.valueOf(settings.Web__c);
      Blob dataBlob = Blob.valueOf(rawBody);
      Blob signatureBlob = Crypto.generateMac(
        'hmacSHA256',
        dataBlob,
        secretBlob
      );
      String expectedSignature = EncodingUtil.convertToHex(signatureBlob);

      // Compare signatures (case-insensitive)
      return expectedSignature.equalsIgnoreCase(signature);
    } catch (Exception ex) {
      System.debug(
        LoggingLevel.ERROR,
        'Signature verification failed: ' + ex.getMessage()
      );
      return false;
    }
  }

  /**
   * Retrieves Razorpay settings from Custom Metadata.
   *
   * @return Razorpay_Settings__mdt record
   */
  @TestVisible
  public static Razorpay_Settings__mdt getRazorpaySettings() {
    List<Razorpay_Settings__mdt> settings = [
      SELECT Default_Currency__c, Callback_Base_URL__c, Web__c, Key_Id__c
      FROM Razorpay_Settings__mdt
      WHERE DeveloperName = 'Default'
      WITH SYSTEM_MODE
      LIMIT 1
    ];

    if (settings.isEmpty()) {
      throw new RazorpayException(
        'Razorpay settings not configured. Please create a Custom Metadata record.'
      );
    }

    return settings[0];
  }

  /**
   * Builds the callback URL for payment completion redirect.
   *
   * @param settings Razorpay settings
   * @param leadId The Lead ID to include in callback
   * @return Full callback URL
   */
  private static String buildCallbackUrl(
    Razorpay_Settings__mdt settings,
    String leadId
  ) {
    String baseUrl = settings.Callback_Base_URL__c;

    if (String.isBlank(baseUrl)) {
      throw new RazorpayException(
        'Callback Base URL not configured in Razorpay_Settings__mdt'
      );
    }

    // Ensure baseUrl doesn't end with /
    if (baseUrl.endsWith('/')) {
      baseUrl = baseUrl.substring(0, baseUrl.length() - 1);
    }

    return baseUrl + '?lead_id=' + leadId;
  }

  /**
   * Queueable class for async payment link creation (used by LeadHandler).
   */
  public class CreatePaymentLinkQueueable implements Queueable, Database.AllowsCallouts {
    private Id leadId;
    private Integer expiryMinutes;

    public CreatePaymentLinkQueueable(Id leadId, Integer expiryMinutes) {
      this.leadId = leadId;
      this.expiryMinutes = expiryMinutes;
    }

    public void execute(QueueableContext context) {
      try {
        List<Lead> leads = [
          SELECT
            Id,
            FirstName,
            LastName,
            Email,
            Phone,
            Event_Product__c,
            Event_Product__r.Name,
            Event_Product__r.Ticket_Price__c,
            Group_Seat_Count__c,
            Group_Key__c,
            Status,
            Is_VIP_Request__c
          FROM Lead
          WHERE Id = :leadId
          WITH SYSTEM_MODE
          LIMIT 1
        ];

        if (leads.isEmpty()) {
          System.debug(LoggingLevel.ERROR, 'Lead not found: ' + leadId);
          return;
        }

        Lead leadRecord = leads[0];

        if (
          leadRecord.Event_Product__r.Ticket_Price__c == null ||
          leadRecord.Event_Product__r.Ticket_Price__c <= 0
        ) {
          System.debug(
            LoggingLevel.ERROR,
            'Invalid ticket price for Lead: ' + leadId
          );
          return;
        }

        Integer seatCount = (leadRecord.Group_Seat_Count__c != null &&
          leadRecord.Group_Seat_Count__c > 1 &&
          !leadRecord.Is_VIP_Request__c)
          ? leadRecord.Group_Seat_Count__c.intValue()
          : 1;
        Decimal totalAmount =
          leadRecord.Event_Product__r.Ticket_Price__c * seatCount;

        // Create payment link
        PaymentLinkResponse response = createPaymentLink(
          leadRecord,
          leadRecord.Event_Product__r,
          totalAmount,
          expiryMinutes
        );

        // Create Payment__c record
        Payment__c payment = new Payment__c(
          Lead__c = leadId,
          Event_Product__c = leadRecord.Event_Product__c,
          Amount__c = totalAmount,
          Currency_Code__c = response.currencyCode,
          Status__c = 'Pending',
          Razorpay_Payment_Link_Id__c = response.id,
          Payment_URL__c = response.short_url,
          Expires_At__c = Datetime.newInstance(response.expire_by * 1000)
        );

        insert as system payment;

        // Update Lead with payment URL
        leadRecord.Payment_URL__c = response.short_url;
        update as system leadRecord;

        // Send email with payment link
        RazorpayService.sendCheckoutEmail(
          leadRecord,
          leadRecord.Event_Product__r,
          totalAmount,
          response.short_url,
          expiryMinutes
        );
      } catch (Exception ex) {
        System.debug(
          LoggingLevel.ERROR,
          'CreatePaymentLinkQueueable failed: ' + ex.getMessage()
        );

        // Persist the failure so it is visible on the Payment tab
        try {
          List<Lead> failedLeads = [
            SELECT Id, Event_Product__c
            FROM Lead
            WHERE Id = :leadId
            WITH SYSTEM_MODE
            LIMIT 1
          ];
          insert as system new Payment__c(
            Lead__c = leadId,
            Event_Product__c = failedLeads.isEmpty()
              ? null
              : failedLeads[0].Event_Product__c,
            Status__c = 'Failed',
            Failure_Reason__c = ('Payment link creation failed: ' +
              ex.getMessage())
              .left(255)
          );
        } catch (Exception innerEx) {
          System.debug(
            LoggingLevel.ERROR,
            'Failed to persist payment failure record: ' + innerEx.getMessage()
          );
        }
      }
    }
  }

  /**
   * Sends the Razorpay payment/checkout email for standard and VIP-approved Leads.
   */
  public static void sendCheckoutEmail(
    Lead leadRecord,
    Product2 eventProduct,
    Decimal amount,
    String paymentUrl,
    Integer expiryMinutes
  ) {
    try {
      if (leadRecord == null || String.isBlank(leadRecord.Email)) {
        return;
      }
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
      String eventName = eventProduct != null ? eventProduct.Name : 'the event';
      String amountLabel = amount != null
        ? 'INR ' + amount.setScale(2).format()
        : '';
      Integer mins = expiryMinutes != null
        ? expiryMinutes
        : DEFAULT_EXPIRY_MINUTES;
      String expiryLabel = (mins >= 60 &&
        Math.mod(mins, 60) == 0)
        ? (mins / 60) + ((mins / 60) == 1 ? ' hour' : ' hours')
        : mins + ' minutes';

      String subject = leadRecord.Is_VIP_Request__c
        ? 'VIP Access Approved — Complete Payment for ' + eventName
        : 'Complete Your Payment for ' + eventName;

      String intro = leadRecord.Is_VIP_Request__c
        ? 'Great news! Our Event Coordinator has approved your VIP request for ' +
          eventName +
          '.\n\n' +
          'Please complete your payment' +
          (String.isNotBlank(amountLabel) ? ' of ' + amountLabel : '') +
          ' within ' +
          expiryLabel +
          ' to lock in your VIP pass and receive your confirmation email:\n'
        : 'Thank you for registering for ' +
          eventName +
          '!\n\n' +
          'Your registration is currently pending payment. Please complete your payment' +
          (String.isNotBlank(amountLabel) ? ' of ' + amountLabel : '') +
          ' within ' +
          expiryLabel +
          ' to confirm your seat:\n';

      String body =
        'Hi ' +
        greeting +
        ',\n\n' +
        intro +
        paymentUrl +
        '\n\n' +
        'Once payment succeeds, your seat will be confirmed immediately and we will email your booking reference.\n\n' +
        'Warm regards,\n' +
        'The Events Team';

      Messaging.SingleEmailMessage mail = new Messaging.SingleEmailMessage();
      mail.setToAddresses(new List<String>{ leadRecord.Email });
      mail.setSubject(subject);
      mail.setPlainTextBody(body);

      if (!owes.isEmpty()) {
        mail.setOrgWideEmailAddressId(owes[0].Id);
      }

      PublicRegistrationService.dispatchEmails(
        new List<Messaging.SingleEmailMessage>{ mail }
      );
    } catch (Exception ex) {
      System.debug(
        LoggingLevel.ERROR,
        'Payment link email failed: ' + ex.getMessage()
      );
    }
  }

  /**
   * Queueable class for async refund processing.
   */
  public class RefundPaymentQueueable implements Queueable, Database.AllowsCallouts {
    private String razorpayPaymentId;
    private Decimal amount;
    private Id paymentRecordId;
    private Boolean markFullRefund;
    private List<Id> refundedOppIds;

    public RefundPaymentQueueable(
      String razorpayPaymentId,
      Decimal amount,
      Id paymentRecordId
    ) {
      this(razorpayPaymentId, amount, paymentRecordId, true, null);
    }

    public RefundPaymentQueueable(
      String razorpayPaymentId,
      Decimal amount,
      Id paymentRecordId,
      Boolean markFullRefund
    ) {
      this(razorpayPaymentId, amount, paymentRecordId, markFullRefund, null);
    }

    public RefundPaymentQueueable(
      String razorpayPaymentId,
      Decimal amount,
      Id paymentRecordId,
      Boolean markFullRefund,
      List<Id> refundedOppIds
    ) {
      this.razorpayPaymentId = razorpayPaymentId;
      this.amount = amount;
      this.paymentRecordId = paymentRecordId;
      this.markFullRefund = markFullRefund != false;
      this.refundedOppIds = refundedOppIds;
    }

    public void execute(QueueableContext context) {
      try {
        RefundResponse response = refundPayment(razorpayPaymentId, amount);

        // Update Payment__c record
        if (paymentRecordId != null) {
          Payment__c payment = new Payment__c(
            Id = paymentRecordId,
            Status__c = markFullRefund ? 'Refunded' : 'Paid',
            Failure_Reason__c = (markFullRefund
                ? 'Refund processed: '
                : 'Partial refund (' + amount + '): ') + response.id
          );
          update as system payment;
        }

        if (refundedOppIds != null && !refundedOppIds.isEmpty()) {
          sendManualRefundEmails(refundedOppIds, response.id, amount);
        }
      } catch (Exception ex) {
        System.debug(
          LoggingLevel.ERROR,
          'RefundPaymentQueueable failed: ' + ex.getMessage()
        );

        // Update Payment__c with refund failure
        if (paymentRecordId != null) {
          Payment__c payment = new Payment__c(
            Id = paymentRecordId,
            Status__c = 'Refund Required',
            Failure_Reason__c = 'Refund failed: ' + ex.getMessage()
          );
          update as system payment;
        }
      }
    }
  }

  /**
   * Cancels paid Opportunity registrations and enqueues Razorpay refunds
   * (handles both standalone tickets and partial/full refunds on group payments).
   */
  @InvocableMethod(
    label='Refund and Cancel Registration'
    description='Initiates a Razorpay refund and marks the Opportunity Closed Lost and Refunded.'
  )
  public static void refundAndCancelOpportunities(List<Id> opportunityIds) {
    if (opportunityIds == null || opportunityIds.isEmpty()) {
      return;
    }

    List<Opportunity> opps = [
      SELECT
        Id,
        StageName,
        Payment_Status__c,
        Razorpay_Payment_Id__c,
        Amount,
        Group_Payment__c
      FROM Opportunity
      WHERE Id IN :opportunityIds
      WITH SYSTEM_MODE
    ];

    Set<Id> groupPaymentIds = new Set<Id>();
    for (Opportunity opp : opps) {
      if (opp.Group_Payment__c != null) {
        groupPaymentIds.add(opp.Group_Payment__c);
      }
    }

    Map<Id, Payment__c> paymentById = new Map<Id, Payment__c>();
    Map<Id, Payment__c> paymentByOppId = new Map<Id, Payment__c>();
    for (Payment__c p : [
      SELECT Id, Opportunity__c, Amount__c, Razorpay_Payment_Id__c, Status__c
      FROM Payment__c
      WHERE
        (Opportunity__c IN :opportunityIds
        OR Id IN :groupPaymentIds)
        AND Status__c = 'Paid'
      WITH SYSTEM_MODE
      ORDER BY CreatedDate DESC
    ]) {
      paymentById.put(p.Id, p);
      if (
        p.Opportunity__c != null &&
        !paymentByOppId.containsKey(p.Opportunity__c)
      ) {
        paymentByOppId.put(p.Opportunity__c, p);
      }
    }

    Map<Id, Integer> remainingActiveGroupOpps = new Map<Id, Integer>();
    if (!paymentById.isEmpty()) {
      for (AggregateResult ar : [
        SELECT Group_Payment__c payId, COUNT(Id) cnt
        FROM Opportunity
        WHERE
          Group_Payment__c IN :paymentById.keySet()
          AND Id NOT IN :opportunityIds
          AND StageName != 'Closed Lost'
        WITH SYSTEM_MODE
        GROUP BY Group_Payment__c
      ]) {
        remainingActiveGroupOpps.put(
          (Id) ar.get('payId'),
          Integer.valueOf(ar.get('cnt'))
        );
      }
    }

    List<Opportunity> oppsToUpdate = new List<Opportunity>();
    Map<Id, Decimal> refundTotalByPaymentId = new Map<Id, Decimal>();
    Map<Id, String> rzpPayIdByPaymentId = new Map<Id, String>();
    Map<Id, List<Id>> oppIdsByPaymentId = new Map<Id, List<Id>>();
    List<Opportunity> standaloneRefundOpps = new List<Opportunity>();

    for (Opportunity opp : opps) {
      if (
        opp.StageName == 'Closed Lost' &&
        opp.Payment_Status__c == 'Refunded'
      ) {
        continue;
      }

      Payment__c pay = opp.Group_Payment__c != null &&
        paymentById.containsKey(opp.Group_Payment__c)
        ? paymentById.get(opp.Group_Payment__c)
        : paymentByOppId.get(opp.Id);
      String razorpayPayId = String.isNotBlank(opp.Razorpay_Payment_Id__c)
        ? opp.Razorpay_Payment_Id__c
        : (pay != null ? pay.Razorpay_Payment_Id__c : null);

      opp.StageName = 'Closed Lost';
      if (String.isNotBlank(razorpayPayId)) {
        opp.Payment_Status__c = 'Refunded';
        Decimal seatRefund = (opp.Amount != null &&
          opp.Amount > 0)
          ? opp.Amount
          : (pay != null ? pay.Amount__c : null);
        if (pay != null) {
          Decimal runningTotal = refundTotalByPaymentId.containsKey(pay.Id)
            ? refundTotalByPaymentId.get(pay.Id)
            : 0;
          refundTotalByPaymentId.put(
            pay.Id,
            runningTotal + (seatRefund != null ? seatRefund : 0)
          );
          rzpPayIdByPaymentId.put(pay.Id, razorpayPayId);
          if (!oppIdsByPaymentId.containsKey(pay.Id)) {
            oppIdsByPaymentId.put(pay.Id, new List<Id>());
          }
          oppIdsByPaymentId.get(pay.Id).add(opp.Id);
        } else {
          standaloneRefundOpps.add(opp);
        }
      }
      oppsToUpdate.add(opp);
    }

    List<Payment__c> paymentsToMark = new List<Payment__c>();
    for (Id payId : refundTotalByPaymentId.keySet()) {
      Payment__c pay = paymentById.get(payId);
      Decimal requestedRefund = refundTotalByPaymentId.get(payId);
      Decimal cappedRefund = pay.Amount__c != null &&
        requestedRefund > pay.Amount__c
        ? pay.Amount__c
        : requestedRefund;
      Boolean noOtherActiveSeats =
        !remainingActiveGroupOpps.containsKey(payId) ||
        remainingActiveGroupOpps.get(payId) == 0;
      Boolean isFullRefund =
        noOtherActiveSeats ||
        (pay.Amount__c != null &&
        cappedRefund >= pay.Amount__c);

      if (isFullRefund) {
        pay.Status__c = 'Refund Required';
        pay.Failure_Reason__c = 'Manual refund requested by organizer';
      } else {
        pay.Failure_Reason__c =
          'Partial refund requested (' +
          cappedRefund +
          ')';
      }
      paymentsToMark.add(pay);

      System.enqueueJob(
        new RefundPaymentQueueable(
          rzpPayIdByPaymentId.get(payId),
          cappedRefund,
          pay.Id,
          isFullRefund,
          oppIdsByPaymentId.get(payId)
        )
      );
    }

    for (Opportunity orphanOpp : standaloneRefundOpps) {
      System.enqueueJob(
        new RefundPaymentQueueable(
          orphanOpp.Razorpay_Payment_Id__c,
          orphanOpp.Amount,
          null,
          true,
          new List<Id>{ orphanOpp.Id }
        )
      );
    }

    if (!paymentsToMark.isEmpty()) {
      update as system paymentsToMark;
    }
    if (!oppsToUpdate.isEmpty()) {
      update as system oppsToUpdate;
    }
  }

  private static void sendManualRefundEmails(
    List<Id> oppIds,
    String refundId,
    Decimal fallbackAmount
  ) {
    try {
      List<OrgWideEmailAddress> owes = [
        SELECT Id
        FROM OrgWideEmailAddress
        WHERE Address = 'workevoqdipak@gmail.com'
        WITH SYSTEM_MODE
        LIMIT 1
      ];
      Id oweaId = owes.isEmpty() ? null : owes[0].Id;

      List<Messaging.SingleEmailMessage> mails = new List<Messaging.SingleEmailMessage>();
      for (Opportunity opp : [
        SELECT
          Booking_Reference__c,
          Amount,
          Attendee__r.FirstName,
          Attendee__r.Email,
          Event_Product__r.Name
        FROM Opportunity
        WHERE Id IN :oppIds
        WITH SYSTEM_MODE
      ]) {
        if (String.isBlank(opp.Attendee__r?.Email)) {
          continue;
        }
        String greeting = String.isBlank(opp.Attendee__r.FirstName)
          ? 'there'
          : opp.Attendee__r.FirstName;
        String eventName = String.isNotBlank(opp.Event_Product__r?.Name)
          ? opp.Event_Product__r.Name
          : 'the event';
        String bookingRef = String.isNotBlank(opp.Booking_Reference__c)
          ? opp.Booking_Reference__c
          : String.valueOf(opp.Id);
        Decimal amt = (opp.Amount != null &&
          opp.Amount > 0)
          ? opp.Amount
          : fallbackAmount;
        String amtLabel = amt != null ? 'INR ' + amt.setScale(2).format() : '';

        String body =
          'Hi ' +
          greeting +
          ',\n\n' +
          'Your registration for ' +
          eventName +
          ' (Reference: ' +
          bookingRef +
          ') has been cancelled and your refund' +
          (String.isNotBlank(amtLabel) ? ' of ' + amtLabel : '') +
          ' has been processed.\n\n' +
          (String.isNotBlank(refundId)
            ? 'Razorpay Refund ID: ' + refundId + '\n'
            : '') +
          'The refunded amount will reflect in your original payment method within 5-7 business days.\n\n' +
          'Warm regards,\n' +
          'The Events Team';

        Messaging.SingleEmailMessage mail = new Messaging.SingleEmailMessage();
        mail.setToAddresses(new List<String>{ opp.Attendee__r.Email });
        mail.setSubject(
          'Refund Processed — ' + eventName + ' (' + bookingRef + ')'
        );
        mail.setPlainTextBody(body);
        if (oweaId != null) {
          mail.setOrgWideEmailAddressId(oweaId);
        }
        mails.add(mail);
      }

      if (!mails.isEmpty()) {
        PublicRegistrationService.dispatchEmails(mails);
      }
    } catch (Exception ex) {
      System.debug(
        LoggingLevel.ERROR,
        'Manual refund email failed: ' + ex.getMessage()
      );
    }
  }
}
