@IsTest
private class EventControllerTest {

    // ==========================================
    // TEST DATA HELPERS
    // ==========================================

    private static Product2 createEvent(
        String eventName,
        Integer capacity,
        Boolean published,
        Boolean specialRequests,
        Datetime startDate
    ) {
        Product2 eventProduct = new Product2(
            Name = eventName,
            RecordTypeId = PublicRegistrationService.getEventProductRecordTypeId(),
            Family = 'Event',
            IsActive = true,
            Max_Seats__c = capacity,
            Remaining_Seats__c = capacity,
            Published__c = published,
            Allow_Special_Requests__c = specialRequests,
            Start_DateTime__c = startDate
        );

        insert as system eventProduct;
        return eventProduct;
    }


    private static Map<String, Object> createPayload(
        Id productId,
        String email
    ) {
        return new Map<String, Object>{
            'firstName' => 'Test',
            'lastName' => 'Candidate',
            'email' => email,
            'phone' => '9876500000',
            'jobTitle' => 'Student',
            'qualification' => 'B.E. Computer Science',
            'company' => 'Test University',
            'yearsOfExperience' => '0',
            'eventId' => String.valueOf(productId)
        };
    }


    private static Contact createContact(String email) {
        Account accountRecord = new Account(
            Name = 'Test University'
        );
        insert as system accountRecord;

        Contact contactRecord = new Contact(
            FirstName = 'Test',
            LastName = 'Candidate',
            Email = email,
            AccountId = accountRecord.Id
        );
        insert as system contactRecord;
        return contactRecord;
    }


    private static Integer getRemainingSeats(Id productId) {
        Product2 productRecord = [
            SELECT Remaining_Seats__c
            FROM Product2
            WHERE Id = :productId
            WITH SYSTEM_MODE
        ];
        return productRecord.Remaining_Seats__c.intValue();
    }


    private static void fillEvent(Id productId) {
        Opportunity filler = new Opportunity(
            Name = 'Seat Filler Booking',
            RecordTypeId = PublicRegistrationService.getEventRegistrationRecordTypeId(),
            Event_Product__c = productId,
            StageName = 'Confirmed',
            CloseDate = Date.today()
        );
        insert as system filler;
    }


    // ==========================================
    // TEST 1: UPCOMING EVENT FILTER
    // ==========================================

    @IsTest
    static void testGetOpenEvents() {
        Product2 validEvent = createEvent(
            'Published Upcoming Event',
            10,
            true,
            false,
            System.now().addDays(10)
        );

        Product2 hiddenEvent = createEvent(
            'Unpublished Event',
            10,
            false,
            false,
            System.now().addDays(15)
        );

        Product2 distantEvent = createEvent(
            'Future Event',
            10,
            true,
            false,
            System.now().addMonths(5)
        );

        Test.startTest();
        List<Product2> events = EventController.getOpenEvents();
        List<Product2> publicEvents = PublicRegistrationService.getOpenEvents();
        Test.stopTest();

        Set<Id> returnedIds = new Set<Id>();
        for (Product2 prod : events) {
            returnedIds.add(prod.Id);
        }
        Set<Id> publicReturnedIds = new Set<Id>();
        for (Product2 prod : publicEvents) {
            publicReturnedIds.add(prod.Id);
        }

        System.assert(returnedIds.contains(validEvent.Id), 'Published upcoming event must be returned.');
        System.assert(!returnedIds.contains(hiddenEvent.Id), 'Unpublished event must not be returned.');
        System.assert(!returnedIds.contains(distantEvent.Id), 'Events outside four months must not be returned.');
        System.assert(publicReturnedIds.contains(validEvent.Id), 'Public events must include valid Event Product.');
        System.assert(!publicReturnedIds.contains(hiddenEvent.Id), 'Public events must exclude unpublished Product.');
    }


    // ==========================================
    // TEST 2: NEW CANDIDATE REGISTRATION + OLI
    // ==========================================

    @IsTest
    static void testNewCandidateRegistration() {
        Product2 eventRecord = createEvent(
            'Normal Registration',
            10,
            true,
            false,
            System.now().addDays(10)
        );

        String email = 'newcandidate@example.com';

        Test.startTest();
        String result = EventController.registerCandidate(
            createPayload(eventRecord.Id, email)
        );
        Integer emailsSent = Limits.getEmailInvocations();
        Test.stopTest();

        System.assertEquals('Confirmed', result);
        System.assertEquals(1, emailsSent, 'Confirmed internal registration must send confirmation email.');

        Contact attendee = [
            SELECT Id, AccountId
            FROM Contact
            WHERE Email = :email
            WITH SYSTEM_MODE
            LIMIT 1
        ];
        System.assertNotEquals(null, attendee.AccountId);

        Lead convertedLead = [
            SELECT IsConverted, ConvertedContactId
            FROM Lead
            WHERE Email = :email
            WITH SYSTEM_MODE
            LIMIT 1
        ];
        System.assertEquals(true, convertedLead.IsConverted);
        System.assertEquals(attendee.Id, convertedLead.ConvertedContactId);

        Opportunity opp = [
            SELECT Id, StageName, Attendee__c, Event_Product__c, Booking_Reference__c, RecordType.DeveloperName
            FROM Opportunity
            WHERE Event_Product__c = :eventRecord.Id
              AND Attendee__c = :attendee.Id
            WITH SYSTEM_MODE
            LIMIT 1
        ];
        System.assertEquals('Confirmed', opp.StageName);
        System.assertEquals('Event_Registration', opp.RecordType.DeveloperName);
        System.assertNotEquals(null, opp.Booking_Reference__c);

        List<OpportunityLineItem> olis = [
            SELECT Id, Product2Id, Quantity
            FROM OpportunityLineItem
            WHERE OpportunityId = :opp.Id
            WITH SYSTEM_MODE
        ];
        System.assertEquals(1, olis.size(), 'Each booking Opportunity must have one OpportunityLineItem.');
        System.assertEquals(eventRecord.Id, olis[0].Product2Id);
        System.assertEquals(1, olis[0].Quantity);

        List<OpportunityContactRole> ocrs = [
            SELECT Id, ContactId, Role, IsPrimary
            FROM OpportunityContactRole
            WHERE OpportunityId = :opp.Id
            WITH SYSTEM_MODE
        ];
        System.assertEquals(1, ocrs.size(), 'Each booking Opportunity must link an OpportunityContactRole.');
        System.assertEquals(attendee.Id, ocrs[0].ContactId);
        System.assertEquals(true, ocrs[0].IsPrimary);

        System.assertEquals(9, getRemainingSeats(eventRecord.Id));
    }


    // ==========================================
    // TEST 3: EXISTING CONTACT REUSE
    // ==========================================

    @IsTest
    static void testExistingContactReuse() {
        String email = 'existing@example.com';
        Contact attendee = createContact(email);

        Product2 eventRecord = createEvent(
            'Existing Contact Event',
            5,
            true,
            false,
            System.now().addDays(10)
        );

        Test.startTest();
        String result = EventController.registerCandidate(
            createPayload(eventRecord.Id, email)
        );
        List<Id> registeredIds = PublicRegistrationService.getRegisteredEventIds(email);
        List<Id> blankRegisteredIds = PublicRegistrationService.getRegisteredEventIds('');
        List<Id> unknownRegisteredIds = PublicRegistrationService.getRegisteredEventIds('nobody@example.com');
        Test.stopTest();

        System.assertEquals('Confirmed', result);
        System.assertEquals(1, registeredIds.size());
        System.assertEquals(eventRecord.Id, registeredIds[0]);
        System.assertEquals(0, blankRegisteredIds.size());
        System.assertEquals(0, unknownRegisteredIds.size());

        Integer contactCount = [
            SELECT COUNT()
            FROM Contact
            WHERE Email = :email
            WITH SYSTEM_MODE
        ];
        System.assertEquals(1, contactCount, 'Existing Contact must be reused.');

        Opportunity opp = [
            SELECT Attendee__c
            FROM Opportunity
            WHERE Event_Product__c = :eventRecord.Id
            WITH SYSTEM_MODE
            LIMIT 1
        ];
        System.assertEquals(attendee.Id, opp.Attendee__c);
        System.assertEquals(4, getRemainingSeats(eventRecord.Id));
    }


    // ==========================================
    // TEST 4: DUPLICATE REGISTRATION
    // ==========================================

    @IsTest
    static void testDuplicateRegistration() {
        Product2 eventRecord = createEvent(
            'Duplicate Test',
            5,
            true,
            false,
            System.now().addDays(10)
        );

        String email = 'duplicate@example.com';
        Contact attendee = createContact(email);
        Map<String, Object> data = createPayload(eventRecord.Id, email);

        String firstResult = EventController.registerCandidate(data);
        System.assertEquals('Confirmed', firstResult);

        Test.startTest();
        String secondResult = EventController.registerCandidate(data);
        Test.stopTest();

        System.assertEquals('ALREADY_REGISTERED', secondResult);

        Integer opportunityCount = [
            SELECT COUNT()
            FROM Opportunity
            WHERE Event_Product__c = :eventRecord.Id
              AND Attendee__c = :attendee.Id
            WITH SYSTEM_MODE
        ];
        System.assertEquals(1, opportunityCount);
        System.assertEquals(4, getRemainingSeats(eventRecord.Id));
    }


    // ==========================================
    // TEST 5: FULL EVENT WITHOUT SPECIAL REQUEST
    // ==========================================

    @IsTest
    static void testFullEventRejected() {
        Product2 eventRecord = createEvent(
            'Fully Booked Event',
            1,
            true,
            false,
            System.now().addDays(10)
        );
        fillEvent(eventRecord.Id);

        String email = 'rejected@example.com';
        Contact attendee = createContact(email);

        Test.startTest();
        String result = EventController.registerCandidate(
            createPayload(eventRecord.Id, email)
        );
        Test.stopTest();

        System.assertEquals(
            'WAITLIST_ADDED',
            result,
            'Full non-VIP event must return WAITLIST_ADDED for existing Contacts.'
        );

        Opportunity opportunity = [
            SELECT StageName
            FROM Opportunity
            WHERE Event_Product__c = :eventRecord.Id
              AND Attendee__c = :attendee.Id
            WITH SYSTEM_MODE
            LIMIT 1
        ];
        System.assertEquals('Closed Lost', opportunity.StageName);

        System.assertEquals(
            0,
            [SELECT COUNT() FROM Lead WHERE Email = :email WITH SYSTEM_MODE],
            'Existing Contact on full event must not create a duplicate Lead.'
        );

        System.assertEquals(
            1,
            [
                SELECT COUNT()
                FROM CampaignMember
                WHERE ContactId = :attendee.Id
                  AND Campaign.Name = :PublicRegistrationService.OUTREACH_CAMPAIGN_NAME
                WITH SYSTEM_MODE
            ],
            'Existing Contact on full event must join Future Event Outreach Campaign.'
        );
        System.assertEquals(0, getRemainingSeats(eventRecord.Id));
    }


    // ==========================================
    // TEST 6: VIP REGISTRATION
    // ==========================================

    @IsTest
    static void testVIPRegistration() {
        Product2 eventRecord = createEvent(
            'VIP Event',
            1,
            true,
            true,
            System.now().addDays(10)
        );
        fillEvent(eventRecord.Id);

        String email = 'vip@example.com';
        Contact attendee = createContact(email);

        Test.startTest();
        String result = EventController.registerCandidate(
            createPayload(eventRecord.Id, email)
        );
        Test.stopTest();

        System.assertEquals('Pending Approval', result);

        Opportunity opp = [
            SELECT Id, StageName, Event_Approver__c
            FROM Opportunity
            WHERE Event_Product__c = :eventRecord.Id
              AND Attendee__c = :attendee.Id
            WITH SYSTEM_MODE
            LIMIT 1
        ];
        System.assertEquals('Pending Approval', opp.StageName);
        System.assertNotEquals(null, opp.Event_Approver__c);

        List<ProcessInstanceWorkitem> workitems = [
            SELECT Id, ActorId
            FROM ProcessInstanceWorkitem
            WHERE ProcessInstance.TargetObjectId = :opp.Id
            WITH SYSTEM_MODE
        ];
        System.assertEquals(1, workitems.size(), 'VIP Opportunity must enter VIP_Opportunity_Approval.');
        System.assertEquals(0, getRemainingSeats(eventRecord.Id));
    }


    // ==========================================
    // TEST 6B: VIP APPROVE, REJECT EMAILS & LEAD
    // ==========================================

    @IsTest
    static void testVIPApprovalAndRejectionSendEmails() {
        Product2 eventRecord = createEvent(
            'VIP Outcome Event',
            1,
            true,
            true,
            System.now().addDays(10)
        );
        fillEvent(eventRecord.Id);

        Contact approvedContact = createContact('vipapprove@example.com');
        Contact rejectedContact = createContact('vipreject@example.com');

        EventController.registerCandidate(createPayload(eventRecord.Id, approvedContact.Email));
        EventController.registerCandidate(createPayload(eventRecord.Id, rejectedContact.Email));

        Opportunity oppApprove = [
            SELECT Id, Event_Approver__c
            FROM Opportunity
            WHERE Event_Product__c = :eventRecord.Id
              AND Attendee__c = :approvedContact.Id
            WITH SYSTEM_MODE
            LIMIT 1
        ];

        Opportunity oppReject = [
            SELECT Id, Event_Approver__c
            FROM Opportunity
            WHERE Event_Product__c = :eventRecord.Id
              AND Attendee__c = :rejectedContact.Id
            WITH SYSTEM_MODE
            LIMIT 1
        ];

        List<ProcessInstanceWorkitem> items = [
            SELECT Id, ProcessInstance.TargetObjectId
            FROM ProcessInstanceWorkitem
            WHERE ProcessInstance.TargetObjectId IN :new List<Id>{ oppApprove.Id, oppReject.Id }
            WITH SYSTEM_MODE
        ];
        System.assertEquals(2, items.size(), 'Both VIP requests must have pending workitems.');

        Map<Id, Id> targetToWorkitem = new Map<Id, Id>();
        for (ProcessInstanceWorkitem wi : items) {
            targetToWorkitem.put(wi.ProcessInstance.TargetObjectId, wi.Id);
        }

        User approver = [
            SELECT Id
            FROM User
            WHERE Id = :oppApprove.Event_Approver__c
            WITH SYSTEM_MODE
            LIMIT 1
        ];

        Test.startTest();
        Integer emailCount;
        System.runAs(approver) {
            Approval.ProcessWorkitemRequest approveReq = new Approval.ProcessWorkitemRequest();
            approveReq.setWorkitemId(targetToWorkitem.get(oppApprove.Id));
            approveReq.setAction('Approve');
            approveReq.setComments('Approved for VIP seat.');
            Approval.ProcessResult approveRes = Approval.process(approveReq);
            System.assert(approveRes.isSuccess(), 'Organizer/Approver must be able to approve VIP Opportunity.');

            Approval.ProcessWorkitemRequest rejectReq = new Approval.ProcessWorkitemRequest();
            rejectReq.setWorkitemId(targetToWorkitem.get(oppReject.Id));
            rejectReq.setAction('Reject');
            rejectReq.setComments('Declined due to capacity.');
            Approval.ProcessResult rejectRes = Approval.process(rejectReq);
            System.assert(rejectRes.isSuccess(), 'Organizer/Approver must be able to reject VIP Opportunity.');

            emailCount = Limits.getEmailInvocations();
        }
        Test.stopTest();

        System.assertEquals(2, emailCount, 'Both VIP approval and rejection must send emails.');

        Opportunity afterApprove = [
            SELECT StageName
            FROM Opportunity
            WHERE Id = :oppApprove.Id
            WITH SYSTEM_MODE
        ];
        Opportunity afterReject = [
            SELECT StageName
            FROM Opportunity
            WHERE Id = :oppReject.Id
            WITH SYSTEM_MODE
        ];
        System.assertEquals('Approved', afterApprove.StageName);
        System.assertEquals('Rejected', afterReject.StageName);

        Product2 refreshedProd = [
            SELECT Remaining_Seats__c, Total_Registrations__c, Total_VIP_Registrations__c
            FROM Product2
            WHERE Id = :eventRecord.Id
            WITH SYSTEM_MODE
        ];
        System.assertEquals(0, refreshedProd.Remaining_Seats__c, 'VIP approvals must not deduct regular seats.');
        System.assertEquals(1, refreshedProd.Total_VIP_Registrations__c);
        System.assertEquals(3, refreshedProd.Total_Registrations__c);

        System.assertEquals(
            1,
            [
                SELECT COUNT()
                FROM CampaignMember
                WHERE ContactId = :rejectedContact.Id
                  AND Campaign.Name = :PublicRegistrationService.OUTREACH_CAMPAIGN_NAME
                WITH SYSTEM_MODE
            ]
        );
        System.assertEquals(
            0,
            [
                SELECT COUNT()
                FROM CampaignMember
                WHERE ContactId = :approvedContact.Id
                  AND Campaign.Name = :PublicRegistrationService.OUTREACH_CAMPAIGN_NAME
                WITH SYSTEM_MODE
            ]
        );

        List<Lead> rejectedLeads = [
            SELECT Id, IsConverted, LeadSource, Status, Description, OwnerId
            FROM Lead
            WHERE Email = :rejectedContact.Email
            WITH SYSTEM_MODE
        ];
        System.assertEquals(1, rejectedLeads.size());
        System.assertEquals(false, rejectedLeads[0].IsConverted);
        System.assertEquals(PublicRegistrationService.VIP_REJECTED_LEAD_SOURCE, rejectedLeads[0].LeadSource);
        System.assertEquals('Open - Not Contacted', rejectedLeads[0].Status);
        System.assert(rejectedLeads[0].Description.contains('VIP Outcome Event'));
        System.assertEquals(
            0,
            [SELECT COUNT() FROM Lead WHERE Email = :approvedContact.Email WITH SYSTEM_MODE]
        );
    }


    // ==========================================
    // TEST 6C: OPTION 1 DEDUP, ESTABLISHED USER & AUTO-CLOSE
    // ==========================================

    @IsTest
    static void testRejectedVIPLeadDedupAndAutoClose() {
        Product2 vipEventOne = createEvent('VIP Rejected Event 1', 1, true, true, System.now().addDays(5));
        fillEvent(vipEventOne.Id);

        Product2 vipEventTwo = createEvent('VIP Rejected Event 2', 1, true, true, System.now().addDays(6));
        fillEvent(vipEventTwo.Id);

        Product2 futureOpenEvent = createEvent('Future Confirmed Event', 5, true, false, System.now().addDays(12));

        Contact newVipContact = createContact('newvipopt2@example.com');
        Contact establishedContact = createContact('establishedopt2@example.com');

        Lead salesLead = new Lead(
            FirstName = 'Existing',
            LastName = 'SalesLead',
            Company = 'Acme Sales',
            Email = 'salesvipopt2@example.com',
            LeadSource = 'Web',
            Status = 'Open - Not Contacted'
        );
        insert as system salesLead;
        Contact salesContact = createContact('salesvipopt2@example.com');

        insert as system new Opportunity(
            Name = 'Prior Booking',
            RecordTypeId = PublicRegistrationService.getEventRegistrationRecordTypeId(),
            Event_Product__c = futureOpenEvent.Id,
            Attendee__c = establishedContact.Id,
            StageName = 'Confirmed',
            CloseDate = Date.today()
        );

        Opportunity oppNewOne = new Opportunity(
            Name = 'VIP Req 1',
            RecordTypeId = PublicRegistrationService.getEventRegistrationRecordTypeId(),
            Event_Product__c = vipEventOne.Id,
            Attendee__c = newVipContact.Id,
            StageName = 'Pending Approval',
            CloseDate = Date.today()
        );
        Opportunity oppNewTwo = new Opportunity(
            Name = 'VIP Req 2',
            RecordTypeId = PublicRegistrationService.getEventRegistrationRecordTypeId(),
            Event_Product__c = vipEventTwo.Id,
            Attendee__c = newVipContact.Id,
            StageName = 'Pending Approval',
            CloseDate = Date.today()
        );
        Opportunity oppEstablished = new Opportunity(
            Name = 'VIP Req Est',
            RecordTypeId = PublicRegistrationService.getEventRegistrationRecordTypeId(),
            Event_Product__c = vipEventOne.Id,
            Attendee__c = establishedContact.Id,
            StageName = 'Pending Approval',
            CloseDate = Date.today()
        );
        Opportunity oppSalesContact = new Opportunity(
            Name = 'VIP Req Sales',
            RecordTypeId = PublicRegistrationService.getEventRegistrationRecordTypeId(),
            Event_Product__c = vipEventOne.Id,
            Attendee__c = salesContact.Id,
            StageName = 'Pending Approval',
            CloseDate = Date.today()
        );
        insert as system new List<Opportunity>{
            oppNewOne, oppNewTwo, oppEstablished, oppSalesContact
        };

        Test.startTest();
        PublicRegistrationService.createLeadsForRejectedVIPs(
            new List<Opportunity>{ oppNewOne, oppNewTwo, oppEstablished, oppSalesContact }
        );

        List<Lead> newVipLeads = [
            SELECT Id, IsConverted, LeadSource, Description
            FROM Lead
            WHERE Email = :newVipContact.Email
            WITH SYSTEM_MODE
        ];
        System.assertEquals(1, newVipLeads.size());
        System.assertEquals(false, newVipLeads[0].IsConverted);
        System.assertEquals(PublicRegistrationService.VIP_REJECTED_LEAD_SOURCE, newVipLeads[0].LeadSource);
        System.assert(
            newVipLeads[0].Description.contains('VIP Rejected Event 1') &&
            newVipLeads[0].Description.contains('VIP Rejected Event 2')
        );
        System.assertEquals(
            0,
            [SELECT COUNT() FROM Lead WHERE Email = :establishedContact.Email WITH SYSTEM_MODE]
        );
        System.assertEquals(
            'Web',
            [SELECT LeadSource FROM Lead WHERE Id = :salesLead.Id WITH SYSTEM_MODE].LeadSource
        );

        insert as system new Opportunity(
            Name = 'Future Confirmed Booking',
            RecordTypeId = PublicRegistrationService.getEventRegistrationRecordTypeId(),
            Event_Product__c = futureOpenEvent.Id,
            Attendee__c = newVipContact.Id,
            StageName = 'Confirmed',
            CloseDate = Date.today()
        );
        Test.stopTest();

        Lead closedFollowUp = [
            SELECT IsConverted, ConvertedContactId
            FROM Lead
            WHERE Id = :newVipLeads[0].Id
            WITH SYSTEM_MODE
        ];
        System.assertEquals(true, closedFollowUp.IsConverted);
        System.assertEquals(newVipContact.Id, closedFollowUp.ConvertedContactId);
        System.assertEquals(
            false,
            [SELECT IsConverted FROM Lead WHERE Id = :salesLead.Id WITH SYSTEM_MODE].IsConverted
        );
    }


    // ==========================================
    // TEST 6D: HYBRID WAITLIST LEAD & LATER CONVERSION
    // ==========================================

    @IsTest
    static void testFullEventWaitlistLeadAndLaterConversion() {
        Product2 fullEventOne = createEvent('Full Non-VIP Event 1', 1, true, false, System.now().addDays(5));
        fillEvent(fullEventOne.Id);

        Product2 fullEventTwo = createEvent('Full Non-VIP Event 2', 1, true, false, System.now().addDays(6));
        fillEvent(fullEventTwo.Id);

        Product2 futureOpenEvent = createEvent('New Upcoming Open Event', 5, true, false, System.now().addDays(12));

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

        Lead salesLead = new Lead(
            FirstName = 'Sales',
            LastName = 'Prospect',
            Company = 'Acme Sales',
            Email = 'saleslead2@example.com',
            LeadSource = 'Web',
            Status = 'Open - Not Contacted'
        );
        insert as system salesLead;

        String waitlistEmail = 'waitlistlead2@example.com';

        Test.startTest();
        System.runAs(guests[0]) {
            System.assertEquals(
                'REQUEST_RECEIVED',
                EventController.registerCandidate(createPayload(fullEventOne.Id, waitlistEmail))
            );
            System.assertEquals(
                'REQUEST_RECEIVED',
                EventController.registerCandidate(createPayload(fullEventTwo.Id, waitlistEmail))
            );
            System.assertEquals(
                'REQUEST_RECEIVED',
                EventController.registerCandidate(createPayload(futureOpenEvent.Id, 'saleslead2@example.com'))
            );
        }

        List<Lead> beforeConversion = [
            SELECT Id, IsConverted, LeadSource, Description, OwnerId
            FROM Lead
            WHERE Email = :waitlistEmail
            WITH SYSTEM_MODE
        ];
        System.assertEquals(1, beforeConversion.size());
        System.assertEquals(false, beforeConversion[0].IsConverted);
        System.assertEquals(PublicRegistrationService.WAITLIST_LEAD_SOURCE, beforeConversion[0].LeadSource);
        User leadOwner = [
            SELECT IsActive
            FROM User
            WHERE Id = :beforeConversion[0].OwnerId
            WITH SYSTEM_MODE
            LIMIT 1
        ];
        System.assertEquals(true, leadOwner.IsActive);
        System.assert(
            beforeConversion[0].Description.contains('Full Non-VIP Event 1') &&
            beforeConversion[0].Description.contains('Full Non-VIP Event 2')
        );
        System.assertEquals(
            0,
            [SELECT COUNT() FROM Contact WHERE Email = :waitlistEmail WITH SYSTEM_MODE]
        );

        Integer openEventEmails = 0;
        System.runAs(guests[0]) {
            System.assertEquals(
                'REQUEST_RECEIVED',
                EventController.registerCandidate(createPayload(futureOpenEvent.Id, waitlistEmail))
            );
            openEventEmails = Limits.getEmailInvocations();
        }
        Test.stopTest();

        System.assertEquals(1, openEventEmails);

        Lead afterConversion = [
            SELECT IsConverted, ConvertedContactId
            FROM Lead
            WHERE Id = :beforeConversion[0].Id
            WITH SYSTEM_MODE
        ];
        System.assertEquals(true, afterConversion.IsConverted);
        System.assertNotEquals(null, afterConversion.ConvertedContactId);
        System.assertEquals(
            false,
            [SELECT IsConverted FROM Lead WHERE Id = :salesLead.Id WITH SYSTEM_MODE].IsConverted
        );

        Opportunity bookedOpp = [
            SELECT Id, StageName
            FROM Opportunity
            WHERE Event_Product__c = :futureOpenEvent.Id
              AND Attendee__c = :afterConversion.ConvertedContactId
            WITH SYSTEM_MODE
            LIMIT 1
        ];
        System.assertEquals('Confirmed', bookedOpp.StageName);
        System.assertEquals(
            1,
            [SELECT COUNT() FROM OpportunityLineItem WHERE OpportunityId = :bookedOpp.Id WITH SYSTEM_MODE]
        );
    }


    // ==========================================
    // TEST 6E: GUEST PORTAL REGISTRATION & FALLBACK
    // ==========================================

    @IsTest
    static void testGuestPortalRegistrationAndFallback() {
        List<User> inactiveUsers = [
            SELECT Id
            FROM User
            WHERE IsActive = FALSE
              AND UserType = 'Standard'
            LIMIT 1
        ];
        Id fallbackCheckId = PublicRegistrationService.resolveInternalOwnerId(
            inactiveUsers.isEmpty() ? null : inactiveUsers[0].Id
        );
        System.assertNotEquals(null, fallbackCheckId);

        Product2 openEvent = createEvent('Guest Open Event', 2, true, false, System.now().addDays(7));
        Product2 vipEvent = createEvent('Guest VIP Event', 1, true, true, System.now().addDays(8));
        fillEvent(vipEvent.Id);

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

        Test.startTest();
        Integer guestEmails = 0;
        System.runAs(guests[0]) {
            System.assertEquals(
                'REQUEST_RECEIVED',
                EventController.registerCandidate(createPayload(openEvent.Id, 'guestopen2@example.com'))
            );
            guestEmails = Limits.getEmailInvocations();
            System.assertEquals(
                'REQUEST_RECEIVED',
                EventController.registerCandidate(createPayload(vipEvent.Id, 'guestvip2@example.com'))
            );
        }
        Test.stopTest();

        System.assertEquals(1, guestEmails);

        Opportunity guestVipOpp = [
            SELECT Id, StageName, Event_Approver__c
            FROM Opportunity
            WHERE Event_Product__c = :vipEvent.Id
              AND Attendee__r.Email = 'guestvip2@example.com'
            WITH SYSTEM_MODE
            LIMIT 1
        ];
        System.assertEquals('Pending Approval', guestVipOpp.StageName);
        System.assertNotEquals(null, guestVipOpp.Event_Approver__c);
        System.assertEquals(
            1,
            [
                SELECT COUNT()
                FROM ProcessInstanceWorkitem
                WHERE ProcessInstance.TargetObjectId = :guestVipOpp.Id
                WITH SYSTEM_MODE
            ]
        );
    }


    // ==========================================
    // TEST 7: INVALID INPUT
    // ==========================================

    @IsTest
    static void testInvalidInput() {
        Product2 eventRecord = createEvent('Validation Test', 5, true, false, System.now().addDays(10));
        Map<String, Object> data = createPayload(eventRecord.Id, 'invalid@example.com');
        data.put('firstName', '');

        Boolean rejected = false;
        Test.startTest();
        try {
            EventController.registerCandidate(data);
        } catch (AuraHandledException ex) {
            rejected = true;
        }
        Test.stopTest();

        System.assertEquals(true, rejected);
        System.assertEquals(5, getRemainingSeats(eventRecord.Id));
    }


    // ==========================================
    // TEST 8: UNPUBLISHED EVENT
    // ==========================================

    @IsTest
    static void testUnpublishedEvent() {
        Product2 eventRecord = createEvent('Hidden Event', 5, false, false, System.now().addDays(10));

        Boolean rejected = false;
        Test.startTest();
        try {
            EventController.registerCandidate(createPayload(eventRecord.Id, 'hidden@example.com'));
        } catch (AuraHandledException ex) {
            rejected = true;
        }
        Test.stopTest();

        System.assertEquals(true, rejected);
        System.assertEquals(
            0,
            [SELECT COUNT() FROM Opportunity WHERE Event_Product__c = :eventRecord.Id WITH SYSTEM_MODE]
        );
        System.assertEquals(5, getRemainingSeats(eventRecord.Id));
    }
}
