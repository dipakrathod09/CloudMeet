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
            } else if (req.getEndpoint().contains('/refund')) {
                res.setStatusCode(200);
                res.setBody(
                    '{"id":"rfnd_test_001","payment_id":"pay_test_001",' +
                    '"amount":49900,"currency":"INR","status":"processed"}'
                );
            } else {
                res.setStatusCode(200);
                res.setBody('{"items":[]}');
            }
            return res;
        }
    }

    private static Product2 createPaidEvent(String name, Integer maxSeats, Decimal price, Boolean allowVip) {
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
            WHERE UserType = 'Guest'
              AND IsActive = TRUE
            LIMIT 1
        ];
        if (guests.isEmpty()) {
            return;
        }

        Test.setMock(HttpCalloutMock.class, new RazorpayHttpMock());

        Test.startTest();
        String regResult;
        System.runAs(guests[0]) {
            regResult = EventController.registerCandidate(buildPayload(paidEvent.Id, email));
        }
        System.assertEquals('REQUEST_RECEIVED', regResult, 'Paid registration must return REQUEST_RECEIVED initially.');

        Lead pendingLead = [
            SELECT Id, Status, IsConverted
            FROM Lead
            WHERE Email = :email
              AND Event_Product__c = :paidEvent.Id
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
            String retryResult = EventController.registerCandidate(buildPayload(paidEvent.Id, email));
            Map<String, Object> parsed = (Map<String, Object>) JSON.deserializeUntyped(retryResult);
            System.assertEquals('PAYMENT_REQUIRED', parsed.get('status'));
            System.assertEquals(paymentUrl, parsed.get('paymentUrl'));
        }

        Map<String, Object> pendingStatus = EventController.getPaymentStatus(paymentLinkId);
        System.assertEquals('PENDING', pendingStatus.get('status'));

        String paidPayload = JSON.serialize(new Map<String, Object>{
            'event' => 'payment_link.paid',
            'payload' => new Map<String, Object>{
                'payment_link' => new Map<String, Object>{
                    'entity' => new Map<String, Object>{ 'id' => paymentLinkId }
                },
                'payment' => new Map<String, Object>{
                    'entity' => new Map<String, Object>{ 'id' => 'pay_test_open_001' }
                }
            }
        });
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
            WHERE Event_Product__c = :paidEvent.Id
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

        Map<String, Object> confirmedStatus = EventController.getPaymentStatus(paymentLinkId);
        System.assertEquals('CONFIRMED', confirmedStatus.get('status'));
    }

    @IsTest
    static void testWebhookSecurityAndUnhandledEvent() {
        String body = '{"event":"order.paid","payload":{}}';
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
        Product2 soldOutEvent = createPaidEvent('Sold Out Paid Event', 1, 499, false);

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
        String paidPayload = JSON.serialize(new Map<String, Object>{
            'event' => 'payment_link.paid',
            'payload' => new Map<String, Object>{
                'payment_link' => new Map<String, Object>{ 'id' => 'plink_race_001' },
                'payment' => new Map<String, Object>{ 'id' => 'pay_race_001' }
            }
        });
        setupRestContext(paidPayload, signBody(paidPayload));
        RazorpayWebhookResource.WebhookResponse res = RazorpayWebhookResource.handleWebhook();
        System.assertEquals(true, res.success, 'SoldOut webhook failed: ' + res.message);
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
        System.assertEquals('REFUNDED', EventController.getPaymentStatus('plink_race_001').get('status'));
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
        String expPayload = JSON.serialize(new Map<String, Object>{
            'event' => 'payment_link.expired',
            'payload' => new Map<String, Object>{
                'payment_link' => new Map<String, Object>{ 'id' => 'plink_exp_001' }
            }
        });
        setupRestContext(expPayload, signBody(expPayload));
        RazorpayWebhookResource.WebhookResponse expRes = RazorpayWebhookResource.handleWebhook();
        System.assertEquals(true, expRes.success, 'Expired webhook failed: ' + expRes.message);
        System.assertEquals('EXPIRED', EventController.getPaymentStatus('plink_exp_001').get('status'));

        String failPayload = JSON.serialize(new Map<String, Object>{
            'event' => 'payment.failed',
            'payload' => new Map<String, Object>{
                'payment' => new Map<String, Object>{
                    'id' => 'pay_fail_001',
                    'error_reason' => 'card_declined'
                }
            }
        });
        setupRestContext(failPayload, signBody(failPayload));
        RazorpayWebhookResource.WebhookResponse failRes = RazorpayWebhookResource.handleWebhook();
        System.assertEquals(true, failRes.success, 'Failed webhook failed: ' + failRes.message);
        System.assertEquals('FAILED', EventController.getPaymentStatus('plink_exp_001').get('status'));
        System.assertEquals('NOT_FOUND', EventController.getPaymentStatus('plink_unknown_999').get('status'));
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
        System.enqueueJob(new RazorpayService.CreatePaymentLinkQueueable(approvedLead.Id, 2880));
        Test.stopTest();

        Lead refreshedApproved = [
            SELECT Payment_URL__c
            FROM Lead
            WHERE Id = :approvedLead.Id
            WITH SYSTEM_MODE
        ];
        System.assertEquals('https://rzp.io/i/test001', refreshedApproved.Payment_URL__c);

        Integer payCount = [
            SELECT COUNT()
            FROM Payment__c
            WHERE Lead__c = :approvedLead.Id
              AND Status__c = 'Pending'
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
            WHERE UserType = 'Guest'
              AND IsActive = TRUE
            LIMIT 1
        ];
        if (guests.isEmpty()) {
            return;
        }

        String vipEmail = 'guest.paid.vip@example.com';
        Test.startTest();
        String result;
        System.runAs(guests[0]) {
            result = EventController.registerCandidate(buildPayload(vipEvent.Id, vipEmail));
        }
        Test.stopTest();

        System.assertEquals('REQUEST_RECEIVED', result);
        Lead vipLead = [
            SELECT Id, Status, Is_VIP_Request__c
            FROM Lead
            WHERE Email = :vipEmail
              AND Event_Product__c = :vipEvent.Id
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
        System.assert(workitems.size() >= 1, 'Paid VIP Lead must be submitted to VIP_Lead_Approval.');

        // Approve the Lead via Approval Process (just like ORGWALA / DIPAK RATHOD)
        Approval.ProcessWorkitemRequest approveReq = new Approval.ProcessWorkitemRequest();
        approveReq.setWorkitemId(workitems[0].Id);
        approveReq.setAction('Approve');
        approveReq.setComments('Approved in test');
        Approval.ProcessResult approveRes = Approval.process(approveReq);
        System.assertEquals(true, approveRes.isSuccess(), 'VIP Lead approval must succeed.');

        Payment__c vipPayment = new Payment__c(
            Lead__c = vipLead.Id,
            Event_Product__c = vipEvent.Id,
            Amount__c = 999,
            Currency_Code__c = 'INR',
            Status__c = 'Pending',
            Razorpay_Payment_Link_Id__c = 'plink_vip_paid_001'
        );
        insert as system vipPayment;

        String paidPayload = JSON.serialize(new Map<String, Object>{
            'event' => 'payment_link.paid',
            'payload' => new Map<String, Object>{
                'payment_link' => new Map<String, Object>{
                    'entity' => new Map<String, Object>{ 'id' => 'plink_vip_paid_001' }
                },
                'payment' => new Map<String, Object>{
                    'entity' => new Map<String, Object>{ 'id' => 'pay_vip_paid_001' }
                }
            }
        });
        setupRestContext(paidPayload, signBody(paidPayload));
        RazorpayWebhookResource.WebhookResponse vipRes = RazorpayWebhookResource.handleWebhook();
        System.assertEquals(true, vipRes.success, vipRes.message);

        Opportunity vipOpp = [
            SELECT StageName, Payment_Status__c
            FROM Opportunity
            WHERE Event_Product__c = :vipEvent.Id
              AND Razorpay_Payment_Id__c = 'pay_vip_paid_001'
            WITH SYSTEM_MODE
            LIMIT 1
        ];
        System.assertEquals('Approved', vipOpp.StageName, 'Paid VIP Opportunity must stay Approved, not Pending Approval.');
        System.assertEquals('Paid', vipOpp.Payment_Status__c);
    }

    @IsTest
    static void testManualRefundAndCancelOpportunity() {
        Product2 ev = createPaidEvent('Refundable Event', 5, 499, false);
        Account acc = new Account(Name = 'Refund Test Account');
        insert as system acc;
        Contact con = new Contact(FirstName = 'Refund', LastName = 'User', Email = 'refund.user@example.com', AccountId = acc.Id);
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

        System.assertEquals(4, [SELECT Remaining_Seats__c FROM Product2 WHERE Id = :ev.Id].Remaining_Seats__c);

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
        System.assertEquals(5, [SELECT Remaining_Seats__c FROM Product2 WHERE Id = :ev.Id].Remaining_Seats__c);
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

        System.assertEquals(false, RazorpayService.verifyWebhookSignature('', 'abc'));
        System.assertEquals(false, RazorpayService.verifyWebhookSignature('body', ''));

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
}
