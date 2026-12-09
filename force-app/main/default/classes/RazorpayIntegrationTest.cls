@IsTest
private class RazorpayIntegrationTest {
  private class RazorpayHttpMock implements HttpCalloutMock {
    private Integer statusCode;
    private Boolean failCallout;

    public RazorpayHttpMock() {
      this(201, false);
    }

    public RazorpayHttpMock(Integer statusCode, Boolean failCallout) {
      this.statusCode = statusCode;
      this.failCallout = failCallout;
    }

    public HttpResponse respond(HttpRequest req) {
      HttpResponse res = new HttpResponse();
      if (failCallout) {
        res.setStatusCode(statusCode);
        res.setBody('{"error":{"description":"Simulated Razorpay failure"}}');
        return res;
      }

      if (req.getEndpoint().contains('/v1/payment_links')) {
        res.setStatusCode(statusCode);
        res.setBody(
          '{"id":"plink_test_001","short_url":"https://rzp.io/i/test001",' +
          '"status":"created","amount":49900,"currency":"INR","expire_by":1893456000}'
        );
      } else if (req.getEndpoint().contains('/v1/orders')) {
        res.setStatusCode(200);
        res.setBody(
          '{"id":"order_test_001","status":"created","amount":49900,"currency":"INR"}'
        );
      } else if (req.getEndpoint().contains('/refund')) {
        res.setStatusCode(200);
        res.setBody(
          '{"id":"rfnd_test_001","payment_id":"pay_test_001",' +
          '"amount":49900,"currency":"INR","status":"processed"}'
        );
      } else if (
        req.getMethod() == 'GET' && req.getEndpoint().contains('/v1/payments/')
      ) {
        res.setStatusCode(200);
        res.setBody(
          '{"id":"pay_order_001","order_id":"order_test_001","status":"captured","amount":49900,"currency":"INR"}'
        );
      } else {
        res.setStatusCode(200);
        res.setBody('{"items":[]}');
      }
      return res;
    }
  }

  private static Product2 createPaidEvent(
    String name,
    Integer maxSeats,
    Decimal price,
    Boolean allowVip
  ) {
    Id eventRtId = PublicRegistrationService.getEventProductRecordTypeId();
    Product2 prod = new Product2(
      Name = name,
      RecordTypeId = eventRtId,
      Published__c = true,
      IsActive = true,
      Max_Seats__c = maxSeats,
      Remaining_Seats__c = maxSeats,
      Ticket_Price__c = price,
      Allow_Special_Requests__c = allowVip,
      Start_DateTime__c = System.now().addDays(10)
    );
    insert as system prod;
    return prod;
  }

  private static Map<String, Object> buildPayload(Id eventId, String email) {
    return new Map<String, Object>{
      'firstName' => 'Riya',
      'lastName' => 'Sharma',
      'email' => email,
      'phone' => '9876543210',
      'company' => 'Acme Events Pvt Ltd',
      'jobTitle' => 'Manager',
      'qualification' => 'MBA',
      'yearsOfExperience' => '4',
      'eventId' => String.valueOf(eventId)
    };
  }

  private static String signBody(String rawBody) {
    Razorpay_Settings__mdt settings = [
      SELECT Web__c
      FROM Razorpay_Settings__mdt
      WHERE DeveloperName = 'Default'
      LIMIT 1
    ];
    Blob mac = Crypto.generateMac(
      'hmacSHA256',
      Blob.valueOf(rawBody),
      Blob.valueOf(settings.Web__c)
    );
    return EncodingUtil.convertToHex(mac);
  }

  private static void setupRestContext(String rawBody, String signature) {
    RestRequest req = new RestRequest();
    req.requestURI = '/services/apexrest/razorpay/webhook';
    req.httpMethod = 'POST';
    req.requestBody = Blob.valueOf(rawBody);
    if (signature != null) {
      req.headers.put('X-Razorpay-Signature', signature);
    }
    RestContext.request = req;
    RestContext.response = new RestResponse();
  }

  @IsTest
  static void testPaidOpenEventRegistrationAndWebhookSuccess() {
    Product2 paidEvent = createPaidEvent('Paid Tech Summit', 5, 499, false);
    String email = 'paid.open@example.com';

    List<User> guests = [
      SELECT Id
      FROM User
      WHERE UserType = 'Guest' AND IsActive = TRUE
      LIMIT 1
    ];
    if (guests.isEmpty()) {
      return;
    }

    Test.setMock(HttpCalloutMock.class, new RazorpayHttpMock());

    Test.startTest();
    String regResult;
    System.runAs(guests[0]) {
      regResult = EventController.registerCandidate(
        buildPayload(paidEvent.Id, email)
      );
    }
    System.assertEquals(
      'REQUEST_RECEIVED',
      regResult,
      'Paid registration must return REQUEST_RECEIVED initially.'
    );

    Lead pendingLead = [
      SELECT Id, Status, IsConverted
      FROM Lead
      WHERE Email = :email AND Event_Product__c = :paidEvent.Id
      WITH SYSTEM_MODE
      LIMIT 1
    ];
    System.assertEquals('Pending Payment', pendingLead.Status);
    System.assertEquals(false, pendingLead.IsConverted);

    // Deliver Platform Event and execute Queueable callout
    Test.getEventBus().deliver();
    Test.stopTest();

    Payment__c createdPayment = [
      SELECT Id, Payment_URL__c, Razorpay_Payment_Link_Id__c, Status__c
      FROM Payment__c
      WHERE Lead__c = :pendingLead.Id
      WITH SYSTEM_MODE
      LIMIT 1
    ];
    String paymentUrl = createdPayment.Payment_URL__c;
    String paymentLinkId = createdPayment.Razorpay_Payment_Link_Id__c;
    System.assertEquals('https://rzp.io/i/test001', paymentUrl);
    System.assertEquals('Pending', createdPayment.Status__c);

    // Re-submitting while Payment__c is Pending returns PAYMENT_REQUIRED JSON
    System.runAs(guests[0]) {
      String retryResult = EventController.registerCandidate(
        buildPayload(paidEvent.Id, email)
      );
      Map<String, Object> parsed = (Map<String, Object>) JSON.deserializeUntyped(
        retryResult
      );
      System.assertEquals('PAYMENT_REQUIRED', parsed.get('status'));
      System.assertEquals(paymentUrl, parsed.get('paymentUrl'));
    }

    Map<String, Object> pendingStatus = EventController.getPaymentStatus(
      paymentLinkId
    );
    System.assertEquals('PENDING', pendingStatus.get('status'));

    String paidPayload = JSON.serialize(
      new Map<String, Object>{
        'event' => 'payment_link.paid',
        'payload' => new Map<String, Object>{
          'payment_link' => new Map<String, Object>{
            'entity' => new Map<String, Object>{ 'id' => paymentLinkId }
          },
          'payment' => new Map<String, Object>{
            'entity' => new Map<String, Object>{ 'id' => 'pay_test_open_001' }
          }
        }
      }
    );
    setupRestContext(paidPayload, signBody(paidPayload));
    RazorpayWebhookResource.WebhookResponse webhookRes = RazorpayWebhookResource.handleWebhook();
    System.assertEquals(true, webhookRes.success, webhookRes.message);
    System.assertEquals('Confirmed', webhookRes.status);

    // Idempotency check on duplicate webhook
    setupRestContext(paidPayload, signBody(paidPayload));
    RazorpayWebhookResource.WebhookResponse dupRes = RazorpayWebhookResource.handleWebhook();
    System.assertEquals(true, dupRes.success);
    System.assertEquals('Already Processed', dupRes.status);

    Lead convertedLead = [
      SELECT IsConverted, ConvertedContactId
      FROM Lead
      WHERE Id = :pendingLead.Id
      WITH SYSTEM_MODE
    ];
    System.assertEquals(true, convertedLead.IsConverted);

    Opportunity opp = [
      SELECT StageName, Payment_Status__c, Razorpay_Payment_Id__c
      FROM Opportunity
      WHERE
        Event_Product__c = :paidEvent.Id
        AND Attendee__c = :convertedLead.ConvertedContactId
      WITH SYSTEM_MODE
      LIMIT 1
    ];
    System.assertEquals('Confirmed', opp.StageName);
    System.assertEquals('Paid', opp.Payment_Status__c);
    System.assertEquals('pay_test_open_001', opp.Razorpay_Payment_Id__c);

    Product2 refreshed = [
      SELECT Remaining_Seats__c
      FROM Product2
      WHERE Id = :paidEvent.Id
      WITH SYSTEM_MODE
    ];
    System.assertEquals(4, refreshed.Remaining_Seats__c);

    Map<String, Object> confirmedStatus = EventController.getPaymentStatus(
      paymentLinkId
    );
    System.assertEquals('CONFIRMED', confirmedStatus.get('status'));
  }

  @IsTest
  static void testWebhookSecurityAndUnhandledEvent() {
    String body = '{"event":"invoice.issued","payload":{}}';
    setupRestContext(body, 'invalid_signature');
    RazorpayWebhookResource.WebhookResponse badSig = RazorpayWebhookResource.handleWebhook();
    System.assertEquals(false, badSig.success);
    System.assertEquals(401, RestContext.response.statusCode);

    setupRestContext(body, signBody(body));
    RazorpayWebhookResource.WebhookResponse unhandled = RazorpayWebhookResource.handleWebhook();
    System.assertEquals(true, unhandled.success);
    System.assertEquals(200, RestContext.response.statusCode);
  }

  @IsTest
  static void testSoldOutRaceConditionAutoRefund() {
    Product2 soldOutEvent = createPaidEvent(
      'Sold Out Paid Event',
      1,
      499,
      false
    );

    Lead leadRec = new Lead(
      FirstName = 'Late',
      LastName = 'Payer',
      Email = 'late.payer@example.com',
      Company = 'Late Co',
      Status = 'Pending Payment',
      Event_Product__c = soldOutEvent.Id,
      Is_VIP_Request__c = false
    );
    insert as system leadRec;

    Payment__c payment = new Payment__c(
      Lead__c = leadRec.Id,
      Event_Product__c = soldOutEvent.Id,
      Amount__c = 499,
      Currency_Code__c = 'INR',
      Status__c = 'Pending',
      Razorpay_Payment_Link_Id__c = 'plink_race_001'
    );
    insert as system payment;

    // Fill the last seat before the webhook arrives
    soldOutEvent.Remaining_Seats__c = 0;
    update as system soldOutEvent;

    Test.setMock(HttpCalloutMock.class, new RazorpayHttpMock());

    Test.startTest();
    String paidPayload = JSON.serialize(
      new Map<String, Object>{
        'event' => 'payment_link.paid',
        'payload' => new Map<String, Object>{
          'payment_link' => new Map<String, Object>{ 'id' => 'plink_race_001' },
          'payment' => new Map<String, Object>{ 'id' => 'pay_race_001' }
        }
      }
    );
    setupRestContext(paidPayload, signBody(paidPayload));
    RazorpayWebhookResource.WebhookResponse res = RazorpayWebhookResource.handleWebhook();
    System.assertEquals(
      true,
      res.success,
      'SoldOut webhook failed: ' + res.message
    );
    System.assertEquals('Refund Initiated', res.status);
    Test.stopTest();

    Lead afterLead = [
      SELECT IsConverted, LeadSource, Status
      FROM Lead
      WHERE Id = :leadRec.Id
      WITH SYSTEM_MODE
    ];
    System.assertEquals(false, afterLead.IsConverted);
    System.assertEquals('Event Waitlist', afterLead.LeadSource);

    Payment__c afterPayment = [
      SELECT Status__c
      FROM Payment__c
      WHERE Id = :payment.Id
      WITH SYSTEM_MODE
    ];
    System.assertEquals('Refunded', afterPayment.Status__c);
    System.assertEquals(
      'REFUNDED',
      EventController.getPaymentStatus('plink_race_001').get('status')
    );
  }

  @IsTest
  static void testWebhookExpiredAndFailedAndNotFoundStatus() {
    Product2 ev = createPaidEvent('Expiry Test Event', 5, 499, true);

    Lead vipLead = new Lead(
      FirstName = 'Vip',
      LastName = 'Expired',
      Email = 'vip.expired@example.com',
      Company = 'VIP Co',
      Status = 'VIP Approved - Awaiting Payment',
      Event_Product__c = ev.Id,
      Is_VIP_Request__c = true
    );
    insert as system vipLead;

    Payment__c payment = new Payment__c(
      Lead__c = vipLead.Id,
      Event_Product__c = ev.Id,
      Amount__c = 499,
      Currency_Code__c = 'INR',
      Status__c = 'Pending',
      Razorpay_Payment_Link_Id__c = 'plink_exp_001',
      Razorpay_Payment_Id__c = 'pay_fail_001'
    );
    insert as system payment;

    Test.startTest();
    String expPayload = JSON.serialize(
      new Map<String, Object>{
        'event' => 'payment_link.expired',
        'payload' => new Map<String, Object>{
          'payment_link' => new Map<String, Object>{ 'id' => 'plink_exp_001' }
        }
      }
    );
    setupRestContext(expPayload, signBody(expPayload));
    RazorpayWebhookResource.WebhookResponse expRes = RazorpayWebhookResource.handleWebhook();
    System.assertEquals(
      true,
      expRes.success,
      'Expired webhook failed: ' + expRes.message
    );
    System.assertEquals(
      'EXPIRED',
      EventController.getPaymentStatus('plink_exp_001').get('status')
    );

    String failPayload = JSON.serialize(
      new Map<String, Object>{
        'event' => 'payment.failed',
        'payload' => new Map<String, Object>{
          'payment' => new Map<String, Object>{
            'id' => 'pay_fail_001',
            'error_reason' => 'card_declined'
          }
        }
      }
    );
    setupRestContext(failPayload, signBody(failPayload));
    RazorpayWebhookResource.WebhookResponse failRes = RazorpayWebhookResource.handleWebhook();
    System.assertEquals(
      true,
      failRes.success,
      'Failed webhook failed: ' + failRes.message
    );
    System.assertEquals(
      'FAILED',
      EventController.getPaymentStatus('plink_exp_001').get('status')
    );
    System.assertEquals(
      'NOT_FOUND',
      EventController.getPaymentStatus('plink_unknown_999').get('status')
    );
    Test.stopTest();
  }

  @IsTest
  static void testLeadHandlerVIPApprovalAndRejection() {
    Product2 vipEvent = createPaidEvent('VIP Gala', 1, 999, true);
    vipEvent.Remaining_Seats__c = 0;
    update as system vipEvent;

    Lead approvedLead = new Lead(
      FirstName = 'Vip',
      LastName = 'Approved',
      Email = 'vip.approved@example.com',
      Phone = '9876500001',
      Company = 'VIP Corp',
      Status = 'Pending VIP Approval',
      Event_Product__c = vipEvent.Id,
      Is_VIP_Request__c = true
    );
    Lead rejectedLead = new Lead(
      FirstName = 'Vip',
      LastName = 'Rejected',
      Email = 'vip.rejected@example.com',
      Phone = '9876500002',
      Company = 'VIP Corp',
      Status = 'Pending VIP Approval',
      Event_Product__c = vipEvent.Id,
      Is_VIP_Request__c = true
    );
    insert as system new List<Lead>{ approvedLead, rejectedLead };

    Test.setMock(HttpCalloutMock.class, new RazorpayHttpMock());

    Test.startTest();
    approvedLead.Status = 'VIP Approved - Awaiting Payment';
    rejectedLead.Status = 'Closed - Not Converted';
    rejectedLead.LeadSource = 'VIP Rejected';
    update as system new List<Lead>{ approvedLead, rejectedLead };
    System.enqueueJob(
      new RazorpayService.CreatePaymentLinkQueueable(approvedLead.Id, 2880)
    );
    Test.stopTest();

    Lead refreshedApproved = [
      SELECT Payment_URL__c
      FROM Lead
      WHERE Id = :approvedLead.Id
      WITH SYSTEM_MODE
    ];
    System.assertEquals(
      'https://rzp.io/i/test001',
      refreshedApproved.Payment_URL__c
    );

    Integer payCount = [
      SELECT COUNT()
      FROM Payment__c
      WHERE Lead__c = :approvedLead.Id AND Status__c = 'Pending'
      WITH SYSTEM_MODE
    ];
    System.assertEquals(1, payCount);
  }

  @IsTest
  static void testGuestPaidVIPRequestSubmitsLeadApproval() {
    Product2 vipEvent = createPaidEvent('Guest VIP Paid Event', 1, 999, true);
    vipEvent.Remaining_Seats__c = 0;
    update as system vipEvent;

    List<User> guests = [
      SELECT Id
      FROM User
      WHERE UserType = 'Guest' AND IsActive = TRUE
      LIMIT 1
    ];
    if (guests.isEmpty()) {
      return;
    }

    String vipEmail = 'guest.paid.vip@example.com';
    Test.startTest();
    String result;
    System.runAs(guests[0]) {
      result = EventController.registerCandidate(
        buildPayload(vipEvent.Id, vipEmail)
      );
    }
    Test.stopTest();

    System.assertEquals('REQUEST_RECEIVED', result);
    Lead vipLead = [
      SELECT Id, Status, Is_VIP_Request__c
      FROM Lead
      WHERE Email = :vipEmail AND Event_Product__c = :vipEvent.Id
      WITH SYSTEM_MODE
      LIMIT 1
    ];
    System.assertEquals('Pending VIP Approval', vipLead.Status);
    System.assertEquals(true, vipLead.Is_VIP_Request__c);
    List<ProcessInstanceWorkitem> workitems = [
      SELECT Id
      FROM ProcessInstanceWorkitem
      WHERE ProcessInstance.TargetObjectId = :vipLead.Id
      WITH SYSTEM_MODE
    ];
    System.assert(
      workitems.size() >= 1,
      'Paid VIP Lead must be submitted to VIP_Lead_Approval.'
    );

    // Approve the Lead via Approval Process (just like ORGWALA / DIPAK RATHOD)
    Approval.ProcessWorkitemRequest approveReq = new Approval.ProcessWorkitemRequest();
    approveReq.setWorkitemId(workitems[0].Id);
    approveReq.setAction('Approve');
    approveReq.setComments('Approved in test');
    Approval.ProcessResult approveRes = Approval.process(approveReq);
    System.assertEquals(
      true,
      approveRes.isSuccess(),
      'VIP Lead approval must succeed.'
    );

    Payment__c vipPayment = new Payment__c(
      Lead__c = vipLead.Id,
      Event_Product__c = vipEvent.Id,
      Amount__c = 999,
      Currency_Code__c = 'INR',
      Status__c = 'Pending',
      Razorpay_Payment_Link_Id__c = 'plink_vip_paid_001'
    );
    insert as system vipPayment;

    String paidPayload = JSON.serialize(
      new Map<String, Object>{
        'event' => 'payment_link.paid',
        'payload' => new Map<String, Object>{
          'payment_link' => new Map<String, Object>{
            'entity' => new Map<String, Object>{ 'id' => 'plink_vip_paid_001' }
          },
          'payment' => new Map<String, Object>{
            'entity' => new Map<String, Object>{ 'id' => 'pay_vip_paid_001' }
          }
        }
      }
    );
    setupRestContext(paidPayload, signBody(paidPayload));
    RazorpayWebhookResource.WebhookResponse vipRes = RazorpayWebhookResource.handleWebhook();
    System.assertEquals(true, vipRes.success, vipRes.message);

    Opportunity vipOpp = [
      SELECT StageName, Payment_Status__c
      FROM Opportunity
      WHERE
        Event_Product__c = :vipEvent.Id
        AND Razorpay_Payment_Id__c = 'pay_vip_paid_001'
      WITH SYSTEM_MODE
      LIMIT 1
    ];
    System.assertEquals(
      'Approved',
      vipOpp.StageName,
      'Paid VIP Opportunity must stay Approved, not Pending Approval.'
    );
    System.assertEquals('Paid', vipOpp.Payment_Status__c);
  }

  @IsTest
  static void testManualRefundAndCancelOpportunity() {
    Product2 ev = createPaidEvent('Refundable Event', 5, 499, false);
    Account acc = new Account(Name = 'Refund Test Account');
    insert as system acc;
    Contact con = new Contact(
      FirstName = 'Refund',
      LastName = 'User',
      Email = 'refund.user@example.com',
      AccountId = acc.Id
    );
    insert as system con;

    Opportunity opp = new Opportunity(
      Name = 'Event Interest - Refundable Event',
      RecordTypeId = PublicRegistrationService.getEventRegistrationRecordTypeId(),
      AccountId = acc.Id,
      Attendee__c = con.Id,
      Event_Product__c = ev.Id,
      StageName = 'Confirmed',
      CloseDate = Date.today(),
      Payment_Status__c = 'Paid',
      Razorpay_Payment_Id__c = 'pay_manual_rfnd_001'
    );
    insert as system opp;

    Payment__c pay = new Payment__c(
      Opportunity__c = opp.Id,
      Event_Product__c = ev.Id,
      Amount__c = 499,
      Currency_Code__c = 'INR',
      Status__c = 'Paid',
      Razorpay_Payment_Link_Id__c = 'plink_manual_rfnd_001',
      Razorpay_Payment_Id__c = 'pay_manual_rfnd_001'
    );
    insert as system pay;

    System.assertEquals(
      4,
      [SELECT Remaining_Seats__c FROM Product2 WHERE Id = :ev.Id]
      .Remaining_Seats__c
    );

    Test.setMock(HttpCalloutMock.class, new RazorpayHttpMock());
    Test.startTest();
    RazorpayService.refundAndCancelOpportunities(new List<Id>{ opp.Id });
    Test.stopTest();

    Opportunity afterOpp = [
      SELECT StageName, Payment_Status__c
      FROM Opportunity
      WHERE Id = :opp.Id
      WITH SYSTEM_MODE
    ];
    System.assertEquals('Closed Lost', afterOpp.StageName);
    System.assertEquals('Refunded', afterOpp.Payment_Status__c);

    Payment__c afterPay = [
      SELECT Status__c
      FROM Payment__c
      WHERE Id = :pay.Id
      WITH SYSTEM_MODE
    ];
    System.assertEquals('Refunded', afterPay.Status__c);
    System.assertEquals(
      5,
      [SELECT Remaining_Seats__c FROM Product2 WHERE Id = :ev.Id]
      .Remaining_Seats__c
    );

    List<Map<String, Object>> lookupRows = PublicRegistrationService.lookupRegistration(
      'refund.user@example.com',
      'User'
    );
    System.assertEquals(1, lookupRows.size());
    System.assertEquals(
      'Cancelled & Refunded',
      lookupRows[0].get('statusLabel')
    );
  }

  @IsTest
  static void testRazorpayServiceErrorAndValidationPaths() {
    Product2 ev = createPaidEvent('Error Path Event', 5, 499, false);
    Lead leadRec = new Lead(
      FirstName = 'Err',
      LastName = 'Test',
      Email = 'err.test@example.com',
      Company = 'Err Co',
      Status = 'Pending Payment',
      Event_Product__c = ev.Id
    );
    insert as system leadRec;

    Boolean invalidThrown = false;
    try {
      RazorpayService.createPaymentLink(null, ev, 0, null);
    } catch (RazorpayService.RazorpayException ex) {
      invalidThrown = true;
    }
    System.assertEquals(true, invalidThrown);

    System.assertEquals(
      false,
      RazorpayService.verifyWebhookSignature('', 'abc')
    );
    System.assertEquals(
      false,
      RazorpayService.verifyWebhookSignature('body', '')
    );

    Test.setMock(HttpCalloutMock.class, new RazorpayHttpMock(400, true));
    Test.startTest();
    Boolean apiErrorThrown = false;
    try {
      RazorpayService.createPaymentLink(leadRec, ev, 499, 60);
    } catch (RazorpayService.RazorpayException ex) {
      apiErrorThrown = true;
    }
    System.assertEquals(true, apiErrorThrown);

    Boolean refundErrorThrown = false;
    try {
      RazorpayService.refundPayment('pay_err_001', 499);
    } catch (RazorpayService.RazorpayException ex) {
      refundErrorThrown = true;
    }
    System.assertEquals(true, refundErrorThrown);
    Test.stopTest();
  }

  @IsTest
  static void testPaidGroupRegistrationWebhookAndPartialRefund() {
    Product2 paidEvent = createPaidEvent(
      'Group Paid Conference',
      5,
      500,
      false
    );

    List<User> guests = [
      SELECT Id
      FROM User
      WHERE UserType = 'Guest' AND IsActive = TRUE
      LIMIT 1
    ];
    if (guests.isEmpty()) {
      return;
    }

    Map<String, Object> payload = buildPayload(
      paidEvent.Id,
      'group.buyer@example.com'
    );
    payload.put('groupKey', 'TEST-GRP-PAID-01');
    payload.put(
      'additionalAttendees',
      new List<Object>{
        new Map<String, Object>{
          'firstName' => 'Co',
          'lastName' => 'Attendee',
          'email' => 'group.guest2@example.com'
        }
      }
    );

    Test.setMock(HttpCalloutMock.class, new RazorpayHttpMock());
    Test.startTest();
    System.runAs(guests[0]) {
      System.assertEquals(
        'REQUEST_RECEIVED',
        EventController.registerCandidate(payload)
      );
    }
    Test.getEventBus().deliver();
    Test.stopTest();

    List<Lead> createdLeads = [
      SELECT Id, Status, Primary_Group_Lead__c, Group_Seat_Count__c
      FROM Lead
      WHERE Group_Key__c = 'TEST-GRP-PAID-01'
      WITH SYSTEM_MODE
      ORDER BY Primary_Group_Lead__c NULLS FIRST
    ];
    System.assertEquals(
      2,
      createdLeads.size(),
      'Both buyer and guest Leads must be created.'
    );
    System.assertEquals('Pending Payment', createdLeads[0].Status);
    System.assertEquals(null, createdLeads[0].Primary_Group_Lead__c);
    System.assertEquals(2, createdLeads[0].Group_Seat_Count__c);
    System.assertEquals(
      createdLeads[0].Id,
      createdLeads[1].Primary_Group_Lead__c
    );

    List<Payment__c> payments = [
      SELECT Id, Amount__c, Razorpay_Payment_Link_Id__c
      FROM Payment__c
      WHERE Lead__c = :createdLeads[0].Id
      WITH SYSTEM_MODE
    ];
    System.assertEquals(
      1,
      payments.size(),
      'Only one group payment link should be created.'
    );
    System.assertEquals(
      1000,
      payments[0].Amount__c,
      'Payment amount must cover 2 seats (2 x 500).'
    );

    String webhookBody = JSON.serialize(
      new Map<String, Object>{
        'event' => 'payment_link.paid',
        'payload' => new Map<String, Object>{
          'payment_link' => new Map<String, Object>{
            'entity' => new Map<String, Object>{
              'id' => payments[0].Razorpay_Payment_Link_Id__c
            }
          },
          'payment' => new Map<String, Object>{
            'entity' => new Map<String, Object>{ 'id' => 'pay_grp_paid_001' }
          }
        }
      }
    );
    setupRestContext(webhookBody, signBody(webhookBody));
    RazorpayWebhookResource.WebhookResponse webhookRes = RazorpayWebhookResource.handleWebhook();
    System.assertEquals(true, webhookRes.success);
    System.assertEquals('Confirmed', webhookRes.status);

    List<Opportunity> groupOpps = [
      SELECT Id, StageName, Amount, Group_Payment__c, Booking_Reference__c
      FROM Opportunity
      WHERE Group_Key__c = 'TEST-GRP-PAID-01'
      WITH SYSTEM_MODE
      ORDER BY CreatedDate ASC
    ];
    System.assertEquals(
      2,
      groupOpps.size(),
      'Webhook must convert both Leads into 2 Opportunities.'
    );
    System.assertEquals(payments[0].Id, groupOpps[0].Group_Payment__c);
    System.assertEquals(payments[0].Id, groupOpps[1].Group_Payment__c);
    System.assertEquals(
      3,
      [SELECT Remaining_Seats__c FROM Product2 WHERE Id = :paidEvent.Id]
      .Remaining_Seats__c
    );

    Map<String, Object> payStatus = PublicRegistrationService.getPaymentStatus(
      payments[0].Razorpay_Payment_Link_Id__c
    );
    System.assertEquals(2, payStatus.get('seatCount'));

    // Partial refund: canceling ONLY 1 of the 2 tickets keeps Payment__c Paid with partial refund note
    RazorpayService.refundAndCancelOpportunities(
      new List<Id>{ groupOpps[1].Id }
    );
    Opportunity canceledOpp = [
      SELECT StageName, Payment_Status__c
      FROM Opportunity
      WHERE Id = :groupOpps[1].Id
    ];
    Opportunity activeOpp = [
      SELECT StageName
      FROM Opportunity
      WHERE Id = :groupOpps[0].Id
    ];
    Payment__c afterPartialPay = [
      SELECT Status__c, Failure_Reason__c
      FROM Payment__c
      WHERE Id = :payments[0].Id
    ];
    System.assertEquals('Closed Lost', canceledOpp.StageName);
    System.assertEquals('Refunded', canceledOpp.Payment_Status__c);
    System.assertEquals('Confirmed', activeOpp.StageName);
    System.assertEquals('Paid', afterPartialPay.Status__c);
    System.assert(afterPartialPay.Failure_Reason__c.contains('Partial refund'));
    System.assertEquals(
      4,
      [SELECT Remaining_Seats__c FROM Product2 WHERE Id = :paidEvent.Id]
      .Remaining_Seats__c
    );
  }

  @IsTest
  static void testPaidGroupPartialCapacityTriggersFullRefund() {
    Product2 paidEvent = createPaidEvent('Tiny Group Event', 2, 500, false);

    Lead lead1 = new Lead(
      FirstName = 'Lead',
      LastName = 'One',
      Email = 'tiny1@example.com',
      Company = 'Tiny Co',
      Status = 'Pending Payment',
      Event_Product__c = paidEvent.Id,
      Group_Key__c = 'TEST-GRP-SHORT-01',
      Group_Seat_Count__c = 2
    );
    insert as system lead1;

    Lead lead2 = new Lead(
      FirstName = 'Lead',
      LastName = 'Two',
      Email = 'tiny2@example.com',
      Company = 'Tiny Co',
      Status = 'Open - Not Contacted',
      Event_Product__c = paidEvent.Id,
      Group_Key__c = 'TEST-GRP-SHORT-01',
      Group_Seat_Count__c = 1,
      Primary_Group_Lead__c = lead1.Id
    );
    insert as system lead2;

    Payment__c pay = new Payment__c(
      Lead__c = lead1.Id,
      Event_Product__c = paidEvent.Id,
      Amount__c = 1000,
      Currency_Code__c = 'INR',
      Status__c = 'Pending',
      Razorpay_Payment_Link_Id__c = 'plink_tiny_short_01',
      Expires_At__c = System.now().addHours(1)
    );
    insert as system pay;

    // Reduce remaining seats from 2 down to 1 before webhook fires
    Contact c = new Contact(
      FirstName = 'Fast',
      LastName = 'Buyer',
      Email = 'fast@example.com'
    );
    insert as system c;
    insert as system new Opportunity(
      Name = 'Fast Seat',
      RecordTypeId = PublicRegistrationService.getEventRegistrationRecordTypeId(),
      Event_Product__c = paidEvent.Id,
      Attendee__c = c.Id,
      StageName = 'Confirmed',
      CloseDate = Date.today()
    );
    System.assertEquals(
      1,
      [SELECT Remaining_Seats__c FROM Product2 WHERE Id = :paidEvent.Id]
      .Remaining_Seats__c
    );

    String webhookBody = JSON.serialize(
      new Map<String, Object>{
        'event' => 'payment_link.paid',
        'payload' => new Map<String, Object>{
          'payment_link' => new Map<String, Object>{
            'entity' => new Map<String, Object>{ 'id' => 'plink_tiny_short_01' }
          },
          'payment' => new Map<String, Object>{
            'entity' => new Map<String, Object>{ 'id' => 'pay_tiny_short_01' }
          }
        }
      }
    );

    Test.setMock(HttpCalloutMock.class, new RazorpayHttpMock());
    setupRestContext(webhookBody, signBody(webhookBody));
    Test.startTest();
    RazorpayWebhookResource.WebhookResponse res = RazorpayWebhookResource.handleWebhook();
    Test.stopTest();

    System.assertEquals(true, res.success);
    System.assertEquals('Refund Initiated', res.status);
    System.assertEquals(
      0,
      [
        SELECT COUNT()
        FROM Opportunity
        WHERE Group_Key__c = 'TEST-GRP-SHORT-01'
        WITH SYSTEM_MODE
      ]
    );
    for (Lead l : [
      SELECT Status, LeadSource
      FROM Lead
      WHERE Group_Key__c = 'TEST-GRP-SHORT-01'
    ]) {
      System.assertEquals('Closed - Not Converted', l.Status);
      System.assertEquals('Event Waitlist', l.LeadSource);
    }
  }

  @IsTest
  static void testPaymentFailedByNotesLeadIdAndFastFailPoll() {
    Product2 ev = createPaidEvent('Fail Match Summit', 5, 499, false);
    Lead leadRec = new Lead(
      FirstName = 'Fail',
      LastName = 'Attendee',
      Email = 'fail.match@example.com',
      Company = 'Fail Co',
      Status = 'Pending Payment',
      Event_Product__c = ev.Id,
      Group_Key__c = 'TEST-FAIL-NOTE-1'
    );
    insert as system leadRec;

    // Real Razorpay link-created state: Razorpay_Payment_Id__c is null until paid
    Payment__c pendingPay = new Payment__c(
      Lead__c = leadRec.Id,
      Event_Product__c = ev.Id,
      Amount__c = 499,
      Currency_Code__c = 'INR',
      Status__c = 'Pending',
      Razorpay_Payment_Link_Id__c = 'plink_fail_note_01',
      Expires_At__c = System.now().addHours(1)
    );
    insert as system pendingPay;

    String failBody = JSON.serialize(
      new Map<String, Object>{
        'event' => 'payment.failed',
        'payload' => new Map<String, Object>{
          'payment' => new Map<String, Object>{
            'entity' => new Map<String, Object>{
              'id' => 'pay_declined_note_01',
              'error_reason' => 'insufficient_funds',
              'notes' => new Map<String, Object>{
                'lead_id' => String.valueOf(leadRec.Id)
              }
            }
          }
        }
      }
    );

    Test.startTest();
    setupRestContext(failBody, signBody(failBody));
    RazorpayWebhookResource.WebhookResponse res = RazorpayWebhookResource.handleWebhook();
    Map<String, Object> pollRes = PublicRegistrationService.getPendingPaymentByGroup(
      'fail.match@example.com',
      ev.Id,
      'TEST-FAIL-NOTE-1'
    );
    Test.stopTest();

    System.assertEquals(true, res.success);
    Payment__c updatedPay = [
      SELECT Status__c, Razorpay_Payment_Id__c, Failure_Reason__c
      FROM Payment__c
      WHERE Id = :pendingPay.Id
    ];
    System.assertEquals('Failed', updatedPay.Status__c);
    System.assertEquals(
      'pay_declined_note_01',
      updatedPay.Razorpay_Payment_Id__c
    );
    System.assertEquals('insufficient_funds', updatedPay.Failure_Reason__c);
    System.assertEquals(
      'Payment Failed',
      [SELECT Status FROM Lead WHERE Id = :leadRec.Id].Status
    );
    System.assertEquals('FAILED', pollRes.get('status'));
  }

  @IsTest
  static void testCreateCheckoutOrderReturnsOpenModal() {
    Product2 paidEvent = createPaidEvent('Modal Create Conf', 5, 499, false);
    List<User> guests = [
      SELECT Id
      FROM User
      WHERE UserType = 'Guest' AND IsActive = TRUE
      LIMIT 1
    ];
    System.assert(!guests.isEmpty());

    Map<String, Object> payload = buildPayload(
      paidEvent.Id,
      'modal.create@example.com'
    );
    payload.put('groupKey', 'CM-MODAL-CREATE-01');
    payload.put('directCheckout', 'true');

    String regJson;
    System.runAs(guests[0]) {
      regJson = EventController.registerCandidate(payload);
    }

    Map<String, Object> ready = (Map<String, Object>) JSON.deserializeUntyped(
      regJson
    );
    System.assertEquals('CHECKOUT_READY', ready.get('status'));
    String leadId = (String) ready.get('leadId');
    String groupKey = (String) ready.get('groupKey');
    String token = (String) ready.get('checkoutToken');

    Test.setMock(HttpCalloutMock.class, new RazorpayHttpMock());
    Test.startTest();
    Map<String, Object> modalOrder = PublicRegistrationService.createCheckoutOrder(
      leadId,
      groupKey,
      token
    );
    Test.stopTest();

    System.assertEquals('OPEN_MODAL', modalOrder.get('status'));
    System.assertEquals('order_test_001', modalOrder.get('orderId'));
    System.assertEquals(49900, modalOrder.get('amountInPaise'));
    System.assertEquals(
      'order_test_001',
      [
        SELECT Razorpay_Order_Id__c
        FROM Payment__c
        WHERE Lead__c = :leadId
        LIMIT 1
      ]
      .Razorpay_Order_Id__c
    );
  }

  @IsTest
  static void testConfirmOrderPaymentAndWebhookIdempotency() {
    Product2 paidEvent = createPaidEvent('Modal Order Conf', 5, 499, false);
    Lead leadRec = new Lead(
      FirstName = 'Riya',
      LastName = 'Sharma',
      Email = 'modal.order@example.com',
      Company = 'Acme Events Pvt Ltd',
      Status = 'Pending Payment',
      LeadSource = 'Event Registration',
      Event_Product__c = paidEvent.Id,
      Group_Key__c = 'CM-MODAL-001',
      Group_Seat_Count__c = 1
    );
    insert as system leadRec;

    insert as system new Payment__c(
      Lead__c = leadRec.Id,
      Event_Product__c = paidEvent.Id,
      Amount__c = 499,
      Currency_Code__c = 'INR',
      Status__c = 'Pending',
      Razorpay_Order_Id__c = 'order_test_001',
      Expires_At__c = System.now().addHours(1)
    );

    String token = PublicRegistrationService.signCheckoutToken(
      leadRec.Id,
      'CM-MODAL-001'
    );

    Test.setMock(HttpCalloutMock.class, new RazorpayHttpMock());
    Test.startTest();
    Map<String, Object> confirmRes = PublicRegistrationService.confirmOrderPayment(
      leadRec.Id,
      'CM-MODAL-001',
      token,
      'order_test_001',
      'pay_order_001'
    );
    System.assertEquals('CONFIRMED', confirmRes.get('status'));

    // Webhook arriving slightly after synchronous confirmation must be idempotent
    String orderWebhook = JSON.serialize(
      new Map<String, Object>{
        'event' => 'order.paid',
        'payload' => new Map<String, Object>{
          'order' => new Map<String, Object>{
            'entity' => new Map<String, Object>{ 'id' => 'order_test_001' }
          },
          'payment' => new Map<String, Object>{
            'entity' => new Map<String, Object>{
              'id' => 'pay_order_001',
              'order_id' => 'order_test_001'
            }
          }
        }
      }
    );
    setupRestContext(orderWebhook, signBody(orderWebhook));
    RazorpayWebhookResource.WebhookResponse whRes = RazorpayWebhookResource.handleWebhook();
    System.assertEquals(true, whRes.success);
    System.assertEquals('Already Processed', whRes.status);
    Test.stopTest();

    System.assertEquals(
      4,
      [SELECT Remaining_Seats__c FROM Product2 WHERE Id = :paidEvent.Id]
      .Remaining_Seats__c
    );
    System.assertEquals(
      true,
      [SELECT IsConverted FROM Lead WHERE Id = :leadRec.Id].IsConverted
    );
  }

  @IsTest
  static void testVIPApprovalBuildsPortalCheckoutUrlAndConvertsViaOrderModal() {
    Product2 vipEvent = createPaidEvent('VIP Order Gala', 1, 499, true);
    vipEvent.Remaining_Seats__c = 0;
    update as system vipEvent;

    Lead vipLead = new Lead(
      FirstName = 'Vip',
      LastName = 'Modal',
      Email = 'vip.modal@example.com',
      Company = 'VIP Ventures',
      Status = 'Pending VIP Approval',
      LeadSource = 'Event Registration',
      Event_Product__c = vipEvent.Id,
      Is_VIP_Request__c = true
    );
    insert as system vipLead;

    vipLead.Status = 'VIP Approved - Awaiting Payment';
    update as system vipLead;

    Lead approved = [
      SELECT Group_Key__c, Payment_URL__c
      FROM Lead
      WHERE Id = :vipLead.Id
      WITH SYSTEM_MODE
    ];
    System.assertNotEquals(null, approved.Group_Key__c);
    System.assert(
      approved.Payment_URL__c.contains('checkoutLeadId=' + vipLead.Id),
      'VIP approval must generate signed portal checkout URL without hitting /v1/payment_links.'
    );

    String token = PublicRegistrationService.signCheckoutToken(
      vipLead.Id,
      approved.Group_Key__c
    );

    Test.setMock(HttpCalloutMock.class, new RazorpayHttpMock());
    Test.startTest();
    Map<String, Object> modalOrder = PublicRegistrationService.createCheckoutOrder(
      vipLead.Id,
      approved.Group_Key__c,
      token
    );
    Test.stopTest();

    System.assertEquals('OPEN_MODAL', modalOrder.get('status'));
    System.assertEquals('order_test_001', modalOrder.get('orderId'));

    Map<String, Object> confirmRes = PublicRegistrationService.confirmOrderPayment(
      vipLead.Id,
      approved.Group_Key__c,
      token,
      'order_test_001',
      'pay_vip_001'
    );

    System.assertEquals('CONFIRMED', confirmRes.get('status'));
    Opportunity convertedOpp = [
      SELECT StageName, Payment_Status__c
      FROM Opportunity
      WHERE Event_Product__c = :vipEvent.Id
      LIMIT 1
    ];
    System.assertEquals('Approved', convertedOpp.StageName);
    System.assertEquals('Paid', convertedOpp.Payment_Status__c);
  }
}
