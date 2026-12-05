@IsTest
private class EventReminderServiceTest {

    private static Contact createContact(String firstName, String email) {
        Database.DmlOptions opts = new Database.DmlOptions();
        opts.DuplicateRuleHeader.allowSave = true;
        opts.optAllOrNone = true;

        Account acc = new Account(Name = 'Reminder Test Account ' + firstName);
        Database.insert(acc, opts, AccessLevel.SYSTEM_MODE);

        Contact con = new Contact(
            FirstName = firstName,
            LastName = 'Attendee',
            Email = email,
            AccountId = acc.Id
        );
        Database.insert(con, opts, AccessLevel.SYSTEM_MODE);
        return con;
    }

    private static Product2 createEvent(
        String name,
        Integer capacity,
        Boolean published,
        Boolean allowSpecial,
        Datetime startDateTime
    ) {
        Product2 prod = new Product2(
            Name = name,
            RecordTypeId = PublicRegistrationService.getEventProductRecordTypeId(),
            Family = 'Event',
            IsActive = true,
            Max_Seats__c = capacity,
            Remaining_Seats__c = capacity,
            Published__c = published,
            Allow_Special_Requests__c = allowSpecial,
            Start_DateTime__c = startDateTime
        );
        insert as system prod;
        return prod;
    }

    private static Opportunity createBooking(
        Id productId,
        Id contactId,
        Boolean reminderSent
    ) {
        Opportunity opp = new Opportunity(
            Name = 'Event Booking',
            RecordTypeId = PublicRegistrationService.getEventRegistrationRecordTypeId(),
            Event_Product__c = productId,
            Attendee__c = contactId,
            StageName = 'Confirmed',
            CloseDate = Date.today(),
            Reminder_Sent__c = reminderSent
        );
        insert as system opp;
        return opp;
    }


    @IsTest
    static void testReminderEligibilityAndExclusions() {
        Datetime nowTime = System.now();

        Product2 soonEvent = createEvent('Soon Event', 10, true, true, nowTime.addHours(12));
        Product2 farEvent = createEvent('Far Event', 10, true, false, nowTime.addHours(48));
        Product2 pastEvent = createEvent('Past Event', 10, true, false, nowTime.addHours(-2));
        Product2 hiddenEvent = createEvent('Hidden Event', 10, false, false, nowTime.addHours(10));

        Contact cConfirmed = createContact('Conf', 'conf2@example.com');
        Contact cApproved = createContact('Appr', 'appr2@example.com');
        Contact cPending = createContact('Pend', 'pend2@example.com');
        Contact cRejected = createContact('Rej', 'rej2@example.com');
        Contact cAlready = createContact('Done', 'done2@example.com');
        Contact cNoEmail = createContact('NoMail', null);
        Contact cFar = createContact('Far', 'far2@example.com');
        Contact cPast = createContact('Past', 'past2@example.com');
        Contact cHidden = createContact('Hidden', 'hidden2@example.com');

        Opportunity oppConfirmed = createBooking(soonEvent.Id, cConfirmed.Id, false);
        Opportunity oppApproved = createBooking(soonEvent.Id, cApproved.Id, false);
        Opportunity oppPending = createBooking(soonEvent.Id, cPending.Id, false);
        Opportunity oppRejected = createBooking(soonEvent.Id, cRejected.Id, false);

        update as system new List<Opportunity>{
            new Opportunity(Id = oppApproved.Id, StageName = 'Approved'),
            new Opportunity(Id = oppPending.Id, StageName = 'Pending Approval'),
            new Opportunity(Id = oppRejected.Id, StageName = 'Rejected')
        };

        Opportunity oppAlreadySent = createBooking(soonEvent.Id, cAlready.Id, true);
        Opportunity oppNoEmail = createBooking(soonEvent.Id, cNoEmail.Id, false);
        Opportunity oppFar = createBooking(farEvent.Id, cFar.Id, false);
        Opportunity oppPast = createBooking(pastEvent.Id, cPast.Id, false);
        Opportunity oppHidden = createBooking(hiddenEvent.Id, cHidden.Id, false);

        Decimal seatsBefore = [
            SELECT Remaining_Seats__c FROM Product2 WHERE Id = :soonEvent.Id
        ].Remaining_Seats__c;

        Test.startTest();
        Database.executeBatch(new EventReminderScheduler(), EventReminderScheduler.BATCH_SIZE);
        Test.stopTest();

        Map<Id, Opportunity> results = new Map<Id, Opportunity>([
            SELECT Id, StageName, Reminder_Sent__c
            FROM Opportunity
            WHERE Id IN :new List<Id>{
                oppConfirmed.Id, oppApproved.Id, oppPending.Id, oppRejected.Id,
                oppAlreadySent.Id, oppNoEmail.Id, oppFar.Id, oppPast.Id, oppHidden.Id
            }
        ]);

        System.assertEquals('Approved', results.get(oppApproved.Id).StageName);
        System.assertEquals(true, results.get(oppConfirmed.Id).Reminder_Sent__c);
        System.assertEquals(true, results.get(oppApproved.Id).Reminder_Sent__c);
        System.assertEquals(false, results.get(oppPending.Id).Reminder_Sent__c);
        System.assertEquals(false, results.get(oppRejected.Id).Reminder_Sent__c);
        System.assertEquals(true, results.get(oppAlreadySent.Id).Reminder_Sent__c);
        System.assertEquals(false, results.get(oppNoEmail.Id).Reminder_Sent__c);
        System.assertEquals(false, results.get(oppFar.Id).Reminder_Sent__c);
        System.assertEquals(false, results.get(oppPast.Id).Reminder_Sent__c);
        System.assertEquals(false, results.get(oppHidden.Id).Reminder_Sent__c);

        Decimal seatsAfter = [
            SELECT Remaining_Seats__c FROM Product2 WHERE Id = :soonEvent.Id
        ].Remaining_Seats__c;
        System.assertEquals(seatsBefore, seatsAfter, 'Reminders must never change Remaining_Seats__c.');
    }


    @IsTest
    static void testSendRemindersDirectlyAndPreventDuplicates() {
        Product2 ev = createEvent('Direct Reminder Event', 5, true, false, System.now().addHours(6));
        Contact con = createContact('Direct', 'direct2@example.com');
        Opportunity opp = createBooking(ev.Id, con.Id, false);

        List<Opportunity> queried = [
            SELECT Id, Booking_Reference__c, StageName, Reminder_Sent__c,
                   Attendee__c, Attendee__r.FirstName, Attendee__r.Email,
                   Event_Product__c, Event_Product__r.Name, Event_Product__r.Start_DateTime__c
            FROM Opportunity
            WHERE Id = :opp.Id
        ];

        Test.startTest();
        EventReminderService.sendReminders(null);
        EventReminderService.sendReminders(new List<Opportunity>());
        EventReminderService.sendReminders(queried);
        Integer invocationsFirst = Limits.getEmailInvocations();

        queried = [
            SELECT Id, Booking_Reference__c, StageName, Reminder_Sent__c,
                   Attendee__c, Attendee__r.FirstName, Attendee__r.Email,
                   Event_Product__c, Event_Product__r.Name, Event_Product__r.Start_DateTime__c
            FROM Opportunity
            WHERE Id = :opp.Id
        ];
        EventReminderService.sendReminders(queried);
        Integer invocationsSecond = Limits.getEmailInvocations();
        Test.stopTest();

        System.assertEquals(1, invocationsFirst);
        System.assertEquals(1, invocationsSecond);
        System.assertEquals(
            true,
            [SELECT Reminder_Sent__c FROM Opportunity WHERE Id = :opp.Id].Reminder_Sent__c
        );
    }


    @IsTest
    static void testSchedulableRegistration() {
        String testJobName = 'Test Event Reminder Hourly ' + String.valueOf(System.currentTimeMillis());

        Test.startTest();
        Id firstId = EventReminderScheduler.scheduleJob(testJobName);
        Id secondId = EventReminderScheduler.scheduleJob(testJobName);
        Test.stopTest();

        System.assertNotEquals(null, firstId);
        System.assertNotEquals(null, secondId);
        System.assertNotEquals(firstId, secondId);
    }


    @IsTest
    static void testInvocableTrigger() {
        Product2 ev = createEvent('Invocable Event', 5, true, false, System.now().addHours(18));
        Contact con = createContact('Invocable', 'invocable2@example.com');
        Opportunity opp = createBooking(ev.Id, con.Id, false);

        Test.startTest();
        EventReminderService.triggerRemindersFromFlow();
        Test.stopTest();

        System.assertEquals(
            true,
            [SELECT Reminder_Sent__c FROM Opportunity WHERE Id = :opp.Id].Reminder_Sent__c
        );
    }
}
