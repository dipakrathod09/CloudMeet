
@IsTest
private class EventControllerTest {

    // ==========================================
    // TEST DATA HELPERS
    // ==========================================

    private static Event__c createEvent(
        String eventName,
        Integer capacity,
        Boolean published,
        Boolean specialRequests,
        Datetime startDate
    ) {

        Event__c eventRecord = new Event__c(
            Name = eventName,
            Max_Seats__c = capacity,
            Remaining_Seats__c = capacity,
            Published__c = published,
            Allow_Special_Requests__c = specialRequests,
            Start_DateTime__c = startDate
        );

        insert as system eventRecord;

        return eventRecord;
    }


    private static Map<String, Object> createPayload(
        Id eventId,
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
            'eventId' => String.valueOf(eventId)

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


    private static Integer getRemainingSeats(Id eventId) {

        Event__c eventRecord = [
            SELECT Remaining_Seats__c
            FROM Event__c
            WHERE Id = :eventId
            WITH SYSTEM_MODE
        ];

        return eventRecord.Remaining_Seats__c.intValue();
    }


    // Fill an event through the real seat engine.

    private static void fillEvent(Id eventId) {

        Registration__c registration =
            new Registration__c(
                Event__c = eventId,
                Status__c = 'Confirmed'
            );

        insert as system registration;
    }


    // ==========================================
    // TEST 1: UPCOMING EVENT FILTER
    // ==========================================

    @IsTest
    static void testGetOpenEvents() {

        Event__c validEvent = createEvent(
            'Published Upcoming Event',
            10,
            true,
            false,
            System.now().addDays(10)
        );

        Event__c hiddenEvent = createEvent(
            'Unpublished Event',
            10,
            false,
            false,
            System.now().addDays(15)
        );

        Event__c distantEvent = createEvent(
            'Future Event',
            10,
            true,
            false,
            System.now().addMonths(5)
        );

        Test.startTest();

        List<Event__c> events =
            EventController.getOpenEvents();

        Test.stopTest();

        Set<Id> returnedIds = new Set<Id>();

        for (Event__c eventRecord : events) {
            returnedIds.add(eventRecord.Id);
        }

        System.assert(
            returnedIds.contains(validEvent.Id),
            'Published upcoming event must be returned.'
        );

        System.assert(
            !returnedIds.contains(hiddenEvent.Id),
            'Unpublished event must not be returned.'
        );

        System.assert(
            !returnedIds.contains(distantEvent.Id),
            'Events outside four months must not be returned.'
        );
    }


    // ==========================================
    // TEST 2: NEW CANDIDATE REGISTRATION
    // ==========================================

    @IsTest
    static void testNewCandidateRegistration() {

        Event__c eventRecord = createEvent(
            'Normal Registration',
            10,
            true,
            false,
            System.now().addDays(10)
        );

        String email = 'newcandidate@example.com';

        Test.startTest();

        String result =
            EventController.registerCandidate(
                createPayload(eventRecord.Id, email)
            );

        Integer emailsSent = Limits.getEmailInvocations();

        Test.stopTest();

        System.assertEquals(
            'Confirmed',
            result
        );

        System.assertEquals(
            1,
            emailsSent,
            'Confirmed internal registration must send confirmation email.'
        );

        Contact attendee = [
            SELECT Id, AccountId
            FROM Contact
            WHERE Email = :email
            WITH SYSTEM_MODE
            LIMIT 1
        ];

        System.assertNotEquals(
            null,
            attendee.AccountId
        );

        Lead convertedLead = [
            SELECT IsConverted, ConvertedContactId
            FROM Lead
            WHERE Email = :email
            WITH SYSTEM_MODE
            LIMIT 1
        ];

        System.assertEquals(
            true,
            convertedLead.IsConverted
        );

        System.assertEquals(
            attendee.Id,
            convertedLead.ConvertedContactId
        );

        Registration__c registration = [
            SELECT Status__c,
                   Contact__c,
                   Opportunity__c
            FROM Registration__c
            WHERE Event__c = :eventRecord.Id
              AND Contact__c = :attendee.Id
            WITH SYSTEM_MODE
            LIMIT 1
        ];

        System.assertEquals(
            'Confirmed',
            registration.Status__c
        );

        Opportunity opportunity = [
            SELECT StageName
            FROM Opportunity
            WHERE Id = :registration.Opportunity__c
            WITH SYSTEM_MODE
        ];

        System.assertEquals(
            'Closed Won',
            opportunity.StageName
        );

        System.assertEquals(
            9,
            getRemainingSeats(eventRecord.Id)
        );
    }


    // ==========================================
    // TEST 3: EXISTING CONTACT
    // ==========================================

    @IsTest
    static void testExistingContactReuse() {

        String email = 'existing@example.com';

        Contact attendee = createContact(email);

        Event__c eventRecord = createEvent(
            'Existing Contact Event',
            5,
            true,
            false,
            System.now().addDays(10)
        );

        Test.startTest();

        String result =
            EventController.registerCandidate(
                createPayload(eventRecord.Id, email)
            );

        Test.stopTest();

        System.assertEquals('Confirmed', result);

        Integer contactCount = [
            SELECT COUNT()
            FROM Contact
            WHERE Email = :email
            WITH SYSTEM_MODE
        ];

        System.assertEquals(
            1,
            contactCount,
            'Existing Contact must be reused.'
        );

        Registration__c registration = [
            SELECT Contact__c
            FROM Registration__c
            WHERE Event__c = :eventRecord.Id
            WITH SYSTEM_MODE
            LIMIT 1
        ];

        System.assertEquals(
            attendee.Id,
            registration.Contact__c
        );

        System.assertEquals(
            4,
            getRemainingSeats(eventRecord.Id)
        );
    }


    // ==========================================
    // TEST 4: DUPLICATE REGISTRATION
    // ==========================================

    @IsTest
    static void testDuplicateRegistration() {

        Event__c eventRecord = createEvent(
            'Duplicate Test',
            5,
            true,
            false,
            System.now().addDays(10)
        );

        String email = 'duplicate@example.com';

        Contact attendee = createContact(email);

        Map<String, Object> data =
            createPayload(eventRecord.Id, email);

        String firstResult =
            EventController.registerCandidate(data);

        System.assertEquals(
            'Confirmed',
            firstResult
        );

        Test.startTest();

        String secondResult =
            EventController.registerCandidate(data);

        Test.stopTest();

        System.assertEquals(
            'ALREADY_REGISTERED',
            secondResult
        );

        Integer registrationCount = [
            SELECT COUNT()
            FROM Registration__c
            WHERE Event__c = :eventRecord.Id
              AND Contact__c = :attendee.Id
            WITH SYSTEM_MODE
        ];

        Integer opportunityCount = [
            SELECT COUNT()
            FROM Opportunity
            WHERE Event__c = :eventRecord.Id
              AND Attendee__c = :attendee.Id
            WITH SYSTEM_MODE
        ];

        System.assertEquals(1, registrationCount);
        System.assertEquals(1, opportunityCount);

        System.assertEquals(
            4,
            getRemainingSeats(eventRecord.Id)
        );
    }


    // ==========================================
    // TEST 5: FULL EVENT WITHOUT SPECIAL REQUEST
    // ==========================================

    @IsTest
    static void testFullEventRejected() {

        Event__c eventRecord = createEvent(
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

        String result =
            EventController.registerCandidate(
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
            WHERE Event__c = :eventRecord.Id
              AND Attendee__c = :attendee.Id
            WITH SYSTEM_MODE
            LIMIT 1
        ];

        System.assertEquals(
            'Closed Lost',
            opportunity.StageName
        );

        Integer leadCount = [
            SELECT COUNT()
            FROM Lead
            WHERE Email = :email
            WITH SYSTEM_MODE
        ];
        System.assertEquals(
            0,
            leadCount,
            'Existing Contact on full event must not create a duplicate Lead.'
        );

        Integer campaignMemberCount = [
            SELECT COUNT()
            FROM CampaignMember
            WHERE ContactId = :attendee.Id
              AND Campaign.Name = :PublicRegistrationService.OUTREACH_CAMPAIGN_NAME
            WITH SYSTEM_MODE
        ];
        System.assertEquals(
            1,
            campaignMemberCount,
            'Existing Contact on full event must join the Future Event Outreach Campaign.'
        );

        Integer registrationCount = [
            SELECT COUNT()
            FROM Registration__c
            WHERE Event__c = :eventRecord.Id
              AND Contact__c = :attendee.Id
            WITH SYSTEM_MODE
        ];

        System.assertEquals(
            0,
            registrationCount
        );

        System.assertEquals(
            0,
            getRemainingSeats(eventRecord.Id)
        );
    }


    // ==========================================
    // TEST 6: VIP REGISTRATION
    // ==========================================

    @IsTest
    static void testVIPRegistration() {

        Event__c eventRecord = createEvent(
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

        String result =
            EventController.registerCandidate(
                createPayload(eventRecord.Id, email)
            );

        Test.stopTest();

        System.assertEquals(
            'Pending Approval',
            result
        );

        Registration__c registration = [
            SELECT Status__c,
                   Opportunity__c,
                   Event_Approver__c
            FROM Registration__c
            WHERE Event__c = :eventRecord.Id
              AND Contact__c = :attendee.Id
            WITH SYSTEM_MODE
            LIMIT 1
        ];

        System.assertEquals(
            'Pending Approval',
            registration.Status__c
        );

        System.assertNotEquals(
            null,
            registration.Event_Approver__c
        );

        List<ProcessInstanceWorkitem> workitems = [
            SELECT Id, ActorId
            FROM ProcessInstanceWorkitem
            WHERE ProcessInstance.TargetObjectId = :registration.Id
            WITH SYSTEM_MODE
        ];

        System.assertEquals(
            1,
            workitems.size(),
            'VIP registration must be submitted into the Approval Process.'
        );

        Opportunity opportunity = [
            SELECT StageName
            FROM Opportunity
            WHERE Id = :registration.Opportunity__c
            WITH SYSTEM_MODE
        ];

        System.assertEquals(
            'Prospecting',
            opportunity.StageName
        );

        System.assertEquals(
            0,
            getRemainingSeats(eventRecord.Id)
        );
    }


    // ==========================================
    // TEST 6B: VIP APPROVE & REJECT OUTCOME EMAILS
    // ==========================================

    @IsTest
    static void testVIPApprovalAndRejectionSendEmails() {

        Event__c eventRecord = createEvent(
            'VIP Outcome Event',
            1,
            true,
            true,
            System.now().addDays(10)
        );

        fillEvent(eventRecord.Id);

        Contact approvedContact = createContact('vipapprove@example.com');
        Contact rejectedContact = createContact('vipreject@example.com');

        EventController.registerCandidate(
            createPayload(eventRecord.Id, approvedContact.Email)
        );
        EventController.registerCandidate(
            createPayload(eventRecord.Id, rejectedContact.Email)
        );

        Registration__c regApprove = [
            SELECT Id, Event_Approver__c, Opportunity__c
            FROM Registration__c
            WHERE Event__c = :eventRecord.Id
              AND Contact__c = :approvedContact.Id
            WITH SYSTEM_MODE
            LIMIT 1
        ];

        Registration__c regReject = [
            SELECT Id, Event_Approver__c, Opportunity__c
            FROM Registration__c
            WHERE Event__c = :eventRecord.Id
              AND Contact__c = :rejectedContact.Id
            WITH SYSTEM_MODE
            LIMIT 1
        ];

        List<ProcessInstanceWorkitem> items = [
            SELECT Id, ProcessInstance.TargetObjectId
            FROM ProcessInstanceWorkitem
            WHERE ProcessInstance.TargetObjectId IN :new List<Id>{ regApprove.Id, regReject.Id }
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
            WHERE Id = :regApprove.Event_Approver__c
            WITH SYSTEM_MODE
            LIMIT 1
        ];

        Test.startTest();

        Integer emailCount;
        System.runAs(approver) {
            Approval.ProcessWorkitemRequest approveReq = new Approval.ProcessWorkitemRequest();
            approveReq.setWorkitemId(targetToWorkitem.get(regApprove.Id));
            approveReq.setAction('Approve');
            approveReq.setComments('Approved for VIP seat.');
            Approval.ProcessResult approveRes = Approval.process(approveReq);
            System.assert(approveRes.isSuccess(), 'Approver must be able to approve VIP request.');

            Approval.ProcessWorkitemRequest rejectReq = new Approval.ProcessWorkitemRequest();
            rejectReq.setWorkitemId(targetToWorkitem.get(regReject.Id));
            rejectReq.setAction('Reject');
            rejectReq.setComments('Declined due to capacity.');
            Approval.ProcessResult rejectRes = Approval.process(rejectReq);
            System.assert(rejectRes.isSuccess(), 'Approver must be able to reject VIP request.');

            emailCount = Limits.getEmailInvocations();
        }

        Test.stopTest();

        System.assertEquals(
            2,
            emailCount,
            'Both VIP approval and VIP rejection must send outcome emails.'
        );

        Registration__c afterApprove = [
            SELECT Status__c, Opportunity__r.StageName
            FROM Registration__c
            WHERE Id = :regApprove.Id
            WITH SYSTEM_MODE
        ];
        Registration__c afterReject = [
            SELECT Status__c, Opportunity__r.StageName
            FROM Registration__c
            WHERE Id = :regReject.Id
            WITH SYSTEM_MODE
        ];

        System.assertEquals('Approved', afterApprove.Status__c);
        System.assertEquals('Closed Won', afterApprove.Opportunity__r.StageName);
        System.assertEquals('Rejected', afterReject.Status__c);
        System.assertEquals('Closed Lost', afterReject.Opportunity__r.StageName);

        Integer rejectedOutreachMembers = [
            SELECT COUNT()
            FROM CampaignMember
            WHERE ContactId = :rejectedContact.Id
              AND Campaign.Name = :PublicRegistrationService.OUTREACH_CAMPAIGN_NAME
            WITH SYSTEM_MODE
        ];
        Integer approvedOutreachMembers = [
            SELECT COUNT()
            FROM CampaignMember
            WHERE ContactId = :approvedContact.Id
              AND Campaign.Name = :PublicRegistrationService.OUTREACH_CAMPAIGN_NAME
            WITH SYSTEM_MODE
        ];
        System.assertEquals(
            1,
            rejectedOutreachMembers,
            'Rejected VIP Contact must be added to Future Event Outreach Campaign.'
        );
        System.assertEquals(
            0,
            approvedOutreachMembers,
            'Approved VIP Contact must not be added to Future Event Outreach Campaign.'
        );

        // Option 1: first-time rejected VIP Contact also gets an open 'VIP Rejected' Lead.
        List<Lead> rejectedLeads = [
            SELECT Id, IsConverted, LeadSource, Status, Description, OwnerId
            FROM Lead
            WHERE Email = :rejectedContact.Email
            WITH SYSTEM_MODE
        ];
        System.assertEquals(
            1,
            rejectedLeads.size(),
            'First-time rejected VIP Contact must create one unconverted Lead.'
        );
        System.assertEquals(false, rejectedLeads[0].IsConverted);
        System.assertEquals(PublicRegistrationService.VIP_REJECTED_LEAD_SOURCE, rejectedLeads[0].LeadSource);
        System.assertEquals('Open - Not Contacted', rejectedLeads[0].Status);
        System.assert(
            rejectedLeads[0].Description.contains('VIP Outcome Event'),
            'Rejected VIP Lead Description must note the event.'
        );

        User rejectedLeadOwner = [
            SELECT IsActive
            FROM User
            WHERE Id = :rejectedLeads[0].OwnerId
            WITH SYSTEM_MODE
            LIMIT 1
        ];
        System.assertEquals(true, rejectedLeadOwner.IsActive, 'Rejected VIP Lead owner must be active.');

        System.assertEquals(
            0,
            [SELECT COUNT() FROM Lead WHERE Email = :approvedContact.Email WITH SYSTEM_MODE],
            'Approved VIP Contact must not create a follow-up Lead.'
        );
    }


    // ==========================================
    // TEST 6E: OPTION 1 DEDUP, ESTABLISHED USER GUARD & AUTO-CLOSE
    // ==========================================

    @IsTest
    static void testRejectedVIPLeadDedupAndAutoClose() {

        Event__c vipEventOne = createEvent(
            'VIP Rejected Event 1',
            1,
            true,
            true,
            System.now().addDays(5)
        );
        fillEvent(vipEventOne.Id);

        Event__c vipEventTwo = createEvent(
            'VIP Rejected Event 2',
            1,
            true,
            true,
            System.now().addDays(6)
        );
        fillEvent(vipEventTwo.Id);

        Event__c futureOpenEvent = createEvent(
            'Future Confirmed Event',
            5,
            true,
            false,
            System.now().addDays(12)
        );

        Contact newVipContact = createContact('newvipopt1@example.com');
        Contact establishedContact = createContact('establishedopt1@example.com');

        // Pre-existing external Lead must not have its LeadSource overwritten by VIP rejection.
        Lead salesLead = new Lead(
            FirstName = 'Existing',
            LastName = 'SalesLead',
            Company = 'Acme Sales',
            Email = 'salesvipopt1@example.com',
            LeadSource = 'Web',
            Status = 'Open - Not Contacted'
        );
        insert as system salesLead;
        Contact salesContact = createContact('salesvipopt1@example.com');

        // Give establishedContact an existing Confirmed registration so they are not treated as a new user.
        insert as system new Registration__c(
            Event__c = futureOpenEvent.Id,
            Contact__c = establishedContact.Id,
            Status__c = 'Confirmed'
        );

        Registration__c regNewOne = new Registration__c(
            Event__c = vipEventOne.Id,
            Contact__c = newVipContact.Id,
            Status__c = 'Pending Approval'
        );
        Registration__c regNewTwo = new Registration__c(
            Event__c = vipEventTwo.Id,
            Contact__c = newVipContact.Id,
            Status__c = 'Pending Approval'
        );
        Registration__c regEstablished = new Registration__c(
            Event__c = vipEventOne.Id,
            Contact__c = establishedContact.Id,
            Status__c = 'Pending Approval'
        );
        Registration__c regSalesContact = new Registration__c(
            Event__c = vipEventOne.Id,
            Contact__c = salesContact.Id,
            Status__c = 'Pending Approval'
        );
        insert as system new List<Registration__c>{
            regNewOne, regNewTwo, regEstablished, regSalesContact
        };

        Test.startTest();

        PublicRegistrationService.createLeadsForRejectedVIPs(
            new List<Registration__c>{ regNewOne, regNewTwo, regEstablished, regSalesContact }
        );

        List<Lead> newVipLeads = [
            SELECT Id, IsConverted, LeadSource, Description
            FROM Lead
            WHERE Email = :newVipContact.Email
            WITH SYSTEM_MODE
        ];
        System.assertEquals(1, newVipLeads.size(), 'Multiple VIP rejections must share one Lead.');
        System.assertEquals(false, newVipLeads[0].IsConverted);
        System.assertEquals(PublicRegistrationService.VIP_REJECTED_LEAD_SOURCE, newVipLeads[0].LeadSource);
        System.assert(
            newVipLeads[0].Description.contains('VIP Rejected Event 1') &&
            newVipLeads[0].Description.contains('VIP Rejected Event 2'),
            'Lead Description must track both rejected VIP events.'
        );

        System.assertEquals(
            0,
            [SELECT COUNT() FROM Lead WHERE Email = :establishedContact.Email WITH SYSTEM_MODE],
            'Established attendees with Confirmed history must not create a new Lead on VIP rejection.'
        );

        Lead salesLeadAfterReject = [
            SELECT LeadSource, Description
            FROM Lead
            WHERE Id = :salesLead.Id
            WITH SYSTEM_MODE
        ];
        System.assertEquals('Web', salesLeadAfterReject.LeadSource, 'External LeadSource must stay intact.');

        // Future Confirmed booking for newVipContact must auto-convert/close their VIP Rejected Lead.
        insert as system new Registration__c(
            Event__c = futureOpenEvent.Id,
            Contact__c = newVipContact.Id,
            Status__c = 'Confirmed'
        );

        Test.stopTest();

        Lead closedFollowUp = [
            SELECT IsConverted, ConvertedContactId
            FROM Lead
            WHERE Id = :newVipLeads[0].Id
            WITH SYSTEM_MODE
        ];
        System.assertEquals(
            true,
            closedFollowUp.IsConverted,
            'Future Confirmed booking must auto-convert the open VIP Rejected Lead.'
        );
        System.assertEquals(newVipContact.Id, closedFollowUp.ConvertedContactId);

        Lead salesLeadAfterConfirm = [
            SELECT IsConverted
            FROM Lead
            WHERE Id = :salesLead.Id
            WITH SYSTEM_MODE
        ];
        System.assertEquals(
            false,
            salesLeadAfterConfirm.IsConverted,
            'Non-portal sales Lead must not be auto-closed by portal follow-up cleanup.'
        );
    }


    // ==========================================
    // TEST 6D: HYBRID WAITLIST LEAD & LATER CONVERSION
    // ==========================================

    @IsTest
    static void testFullEventWaitlistLeadAndLaterConversion() {

        Event__c fullEventOne = createEvent(
            'Full Non-VIP Event 1',
            1,
            true,
            false,
            System.now().addDays(5)
        );
        fillEvent(fullEventOne.Id);

        Event__c fullEventTwo = createEvent(
            'Full Non-VIP Event 2',
            1,
            true,
            false,
            System.now().addDays(6)
        );
        fillEvent(fullEventTwo.Id);

        Event__c futureOpenEvent = createEvent(
            'New Upcoming Open Event',
            5,
            true,
            false,
            System.now().addDays(12)
        );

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

        // Pre-existing external sales Lead must stay protected from guest conversion.
        Lead salesLead = new Lead(
            FirstName = 'Sales',
            LastName = 'Prospect',
            Company = 'Acme Sales',
            Email = 'saleslead@example.com',
            LeadSource = 'Web',
            Status = 'Open - Not Contacted'
        );
        insert as system salesLead;

        String waitlistEmail = 'waitlistlead@example.com';

        Test.startTest();

        System.runAs(guests[0]) {
            String firstFull = EventController.registerCandidate(
                createPayload(fullEventOne.Id, waitlistEmail)
            );
            System.assertEquals('REQUEST_RECEIVED', firstFull);

            String secondFull = EventController.registerCandidate(
                createPayload(fullEventTwo.Id, waitlistEmail)
            );
            System.assertEquals('REQUEST_RECEIVED', secondFull);

            // External Lead remains untouched even when guest tries open event.
            String blockedSalesRes = EventController.registerCandidate(
                createPayload(futureOpenEvent.Id, 'saleslead@example.com')
            );
            System.assertEquals('REQUEST_RECEIVED', blockedSalesRes);
        }

        List<Lead> beforeConversion = [
            SELECT Id, IsConverted, LeadSource, Description, OwnerId
            FROM Lead
            WHERE Email = :waitlistEmail
            WITH SYSTEM_MODE
        ];
        System.assertEquals(1, beforeConversion.size(), 'Duplicate waitlist Leads must not be created.');
        System.assertEquals(false, beforeConversion[0].IsConverted, 'Waitlist Lead must remain unconverted.');
        System.assertEquals(
            PublicRegistrationService.WAITLIST_LEAD_SOURCE,
            beforeConversion[0].LeadSource
        );
        User leadOwner = [
            SELECT Id, Name, IsActive
            FROM User
            WHERE Id = :beforeConversion[0].OwnerId
            WITH SYSTEM_MODE
            LIMIT 1
        ];
        System.assertEquals(
            true,
            leadOwner.IsActive,
            'Waitlist Lead owner must be active: ' + leadOwner.Name + ' (' + leadOwner.Id + ')'
        );
        System.assert(
            beforeConversion[0].Description.contains('Full Non-VIP Event 1') &&
            beforeConversion[0].Description.contains('Full Non-VIP Event 2'),
            'Waitlist Lead Description must track both missed events.'
        );
        System.assertEquals(
            0,
            [SELECT COUNT() FROM Contact WHERE Email = :waitlistEmail WITH SYSTEM_MODE],
            'No Contact should exist until they register for an available event.'
        );

        Integer openEventEmails = 0;
        System.runAs(guests[0]) {
            String openRes = EventController.registerCandidate(
                createPayload(futureOpenEvent.Id, waitlistEmail)
            );
            System.assertEquals('REQUEST_RECEIVED', openRes);
            openEventEmails = Limits.getEmailInvocations();
        }

        Test.stopTest();

        System.assertEquals(1, openEventEmails, 'Returning waitlist Lead must get confirmation email.');

        Lead afterConversion = [
            SELECT IsConverted, ConvertedContactId
            FROM Lead
            WHERE Id = :beforeConversion[0].Id
            WITH SYSTEM_MODE
        ];
        System.assertEquals(true, afterConversion.IsConverted, 'Waitlist Lead must convert when seat is available.');
        System.assertNotEquals(null, afterConversion.ConvertedContactId);

        Lead salesLeadAfter = [
            SELECT IsConverted
            FROM Lead
            WHERE Id = :salesLead.Id
            WITH SYSTEM_MODE
        ];
        System.assertEquals(false, salesLeadAfter.IsConverted, 'External sales Lead must remain unconverted.');

        Registration__c bookedReg = [
            SELECT Status__c
            FROM Registration__c
            WHERE Event__c = :futureOpenEvent.Id
              AND Contact__c = :afterConversion.ConvertedContactId
            WITH SYSTEM_MODE
            LIMIT 1
        ];
        System.assertEquals('Confirmed', bookedReg.Status__c);
    }


    // ==========================================
    // TEST 6C: GUEST PORTAL REGISTRATION & FALLBACK
    // ==========================================

    @IsTest
    static void testGuestPortalRegistrationAndFallback() {

        // Verify fallback resolves an active internal owner even when given an inactive/null ownerId.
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
        System.assertNotEquals(
            null,
            fallbackCheckId,
            'Owner resolver must fall back to an active internal organizer or admin.'
        );

        Event__c openEvent = createEvent(
            'Guest Open Event',
            2,
            true,
            false,
            System.now().addDays(7)
        );
        Event__c vipEvent = createEvent(
            'Guest VIP Event',
            1,
            true,
            true,
            System.now().addDays(8)
        );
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
            String openRes = EventController.registerCandidate(
                createPayload(openEvent.Id, 'guestopen@example.com')
            );
            System.assertEquals('REQUEST_RECEIVED', openRes);

            guestEmails = Limits.getEmailInvocations();

            String vipRes = EventController.registerCandidate(
                createPayload(vipEvent.Id, 'guestvip@example.com')
            );
            System.assertEquals('REQUEST_RECEIVED', vipRes);
        }

        Test.stopTest();

        System.assertEquals(
            1,
            guestEmails,
            'Confirmed guest registration must send confirmation email.'
        );

        Registration__c guestVipReg = [
            SELECT Status__c, Event_Approver__c
            FROM Registration__c
            WHERE Event__c = :vipEvent.Id
              AND Contact__r.Email = 'guestvip@example.com'
            WITH SYSTEM_MODE
            LIMIT 1
        ];
        System.assertEquals('Pending Approval', guestVipReg.Status__c);
        System.assertNotEquals(null, guestVipReg.Event_Approver__c);

        Integer guestWorkitems = [
            SELECT COUNT()
            FROM ProcessInstanceWorkitem
            WHERE ProcessInstance.TargetObjectId = :guestVipReg.Id
            WITH SYSTEM_MODE
        ];
        System.assertEquals(
            1,
            guestWorkitems,
            'Guest VIP registration must enter VIP_Registration_Approval without inactive submitter error.'
        );
    }


    // ==========================================
    // TEST 7: INVALID INPUT
    // ==========================================

    @IsTest
    static void testInvalidInput() {

        Event__c eventRecord = createEvent(
            'Validation Test',
            5,
            true,
            false,
            System.now().addDays(10)
        );

        Map<String, Object> data =
            createPayload(
                eventRecord.Id,
                'invalid@example.com'
            );

        data.put('firstName', '');

        Boolean rejected = false;

        Test.startTest();

        try {

            EventController.registerCandidate(data);

        } catch (AuraHandledException ex) {

            rejected = true;
        }

        Test.stopTest();

        System.assertEquals(
            true,
            rejected,
            'Missing required fields must be rejected.'
        );

        System.assertEquals(
            5,
            getRemainingSeats(eventRecord.Id)
        );
    }


    // ==========================================
    // TEST 8: UNPUBLISHED EVENT
    // ==========================================

    @IsTest
    static void testUnpublishedEvent() {

        Event__c eventRecord = createEvent(
            'Hidden Event',
            5,
            false,
            false,
            System.now().addDays(10)
        );

        Boolean rejected = false;

        Test.startTest();

        try {

            EventController.registerCandidate(
                createPayload(
                    eventRecord.Id,
                    'hidden@example.com'
                )
            );

        } catch (AuraHandledException ex) {

            rejected = true;
        }

        Test.stopTest();

        System.assertEquals(
            true,
            rejected,
            'Registration for unpublished events must fail.'
        );

        Integer opportunityCount = [
            SELECT COUNT()
            FROM Opportunity
            WHERE Event__c = :eventRecord.Id
            WITH SYSTEM_MODE
        ];

        System.assertEquals(0, opportunityCount);

        System.assertEquals(
            5,
            getRemainingSeats(eventRecord.Id)
        );
    }
}
