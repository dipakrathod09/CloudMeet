@IsTest
private class EventReminderServiceTest {

    // ==========================================
    // TEST DATA HELPERS
    // ==========================================

    private static Contact createContact(String firstName, String email) {
        Account acc = new Account(Name = 'Reminder Test Account ' + firstName);
        insert as system acc;

        Contact con = new Contact(
            FirstName = firstName,
            LastName = 'Attendee',
            Email = email,
            AccountId = acc.Id
        );
        insert as system con;
        return con;
    }

    private static Event__c createEvent(
        String name,
        Integer capacity,
        Boolean published,
        Boolean allowSpecial,
        Datetime startDateTime
    ) {
        Event__c ev = new Event__c(
            Name = name,
            Max_Seats__c = capacity,
            Remaining_Seats__c = capacity,
            Published__c = published,
            Allow_Special_Requests__c = allowSpecial,
            Start_DateTime__c = startDateTime
        );
        insert as system ev;
        return ev;
    }

    private static Registration__c createRegistration(
        Id eventId,
        Id contactId,
        Boolean reminderSent
    ) {
        Registration__c reg = new Registration__c(
            Event__c = eventId,
            Contact__c = contactId,
            Status__c = 'Confirmed',
            Reminder_Sent__c = reminderSent
        );
        insert as system reg;
        return reg;
    }


    // ==========================================
    // TEST 1: ELIGIBILITY & EXCLUSION RULES
    // ==========================================

    @IsTest
    static void testReminderEligibilityAndExclusions() {
        Datetime nowTime = System.now();

        Event__c soonEvent = createEvent('Soon Event', 10, true, true, nowTime.addHours(12));
        Event__c farEvent = createEvent('Far Event', 10, true, false, nowTime.addHours(48));
        Event__c pastEvent = createEvent('Past Event', 10, true, false, nowTime.addHours(-2));
        Event__c hiddenEvent = createEvent('Hidden Event', 10, false, false, nowTime.addHours(10));

        Contact cConfirmed = createContact('Conf', 'conf@example.com');
        Contact cApproved = createContact('Appr', 'appr@example.com');
        Contact cPending = createContact('Pend', 'pend@example.com');
        Contact cRejected = createContact('Rej', 'rej@example.com');
        Contact cAlready = createContact('Done', 'done@example.com');
        Contact cNoEmail = createContact('NoMail', null);
        Contact cFar = createContact('Far', 'far@example.com');
        Contact cPast = createContact('Past', 'past@example.com');
        Contact cHidden = createContact('Hidden', 'hidden@example.com');

        // Insert as Confirmed first (Before-Save Assign_Registration_Status sets Confirmed when seats > 0),
        // then set Approved / Pending Approval / Rejected explicitly so each status path is truly tested.
        Registration__c regConfirmed = createRegistration(soonEvent.Id, cConfirmed.Id, false);
        Registration__c regApproved = createRegistration(soonEvent.Id, cApproved.Id, false);
        Registration__c regPending = createRegistration(soonEvent.Id, cPending.Id, false);
        Registration__c regRejected = createRegistration(soonEvent.Id, cRejected.Id, false);

        update as system new List<Registration__c>{
            new Registration__c(Id = regApproved.Id, Status__c = 'Approved'),
            new Registration__c(Id = regPending.Id, Status__c = 'Pending Approval'),
            new Registration__c(Id = regRejected.Id, Status__c = 'Rejected')
        };

        Registration__c regAlreadySent = createRegistration(soonEvent.Id, cAlready.Id, true);
        Registration__c regNoEmail = createRegistration(soonEvent.Id, cNoEmail.Id, false);

        // Ineligible events
        Registration__c regFar = createRegistration(farEvent.Id, cFar.Id, false);
        Registration__c regPast = createRegistration(pastEvent.Id, cPast.Id, false);
        Registration__c regHidden = createRegistration(hiddenEvent.Id, cHidden.Id, false);

        Decimal seatsBefore = [
            SELECT Remaining_Seats__c FROM Event__c WHERE Id = :soonEvent.Id
        ].Remaining_Seats__c;

        Test.startTest();
        Database.executeBatch(new EventReminderScheduler(), EventReminderScheduler.BATCH_SIZE);
        Test.stopTest();

        Map<Id, Registration__c> results = new Map<Id, Registration__c>([
            SELECT Id, Status__c, Reminder_Sent__c
            FROM Registration__c
            WHERE Id IN :new List<Id>{
                regConfirmed.Id, regApproved.Id, regPending.Id, regRejected.Id,
                regAlreadySent.Id, regNoEmail.Id, regFar.Id, regPast.Id, regHidden.Id
            }
        ]);

        System.assertEquals('Approved', results.get(regApproved.Id).Status__c, 'Test setup must preserve Approved.');
        System.assertEquals(true, results.get(regConfirmed.Id).Reminder_Sent__c, 'Confirmed attendee must be reminded.');
        System.assertEquals(true, results.get(regApproved.Id).Reminder_Sent__c, 'Approved VIP attendee must be reminded.');
        System.assertEquals(false, results.get(regPending.Id).Reminder_Sent__c, 'Pending Approval must not be reminded.');
        System.assertEquals(false, results.get(regRejected.Id).Reminder_Sent__c, 'Rejected must not be reminded.');
        System.assertEquals(true, results.get(regAlreadySent.Id).Reminder_Sent__c, 'Already sent stays true.');
        System.assertEquals(false, results.get(regNoEmail.Id).Reminder_Sent__c, 'Missing email must not be marked sent.');
        System.assertEquals(false, results.get(regFar.Id).Reminder_Sent__c, 'Event > 24h away must not be reminded.');
        System.assertEquals(false, results.get(regPast.Id).Reminder_Sent__c, 'Past event must not be reminded.');
        System.assertEquals(false, results.get(regHidden.Id).Reminder_Sent__c, 'Unpublished event must not be reminded.');

        // Verify updating Reminder_Sent__c did NOT double-deduct seats
        Decimal seatsAfter = [
            SELECT Remaining_Seats__c FROM Event__c WHERE Id = :soonEvent.Id
        ].Remaining_Seats__c;
        System.assertEquals(seatsBefore, seatsAfter, 'Sending reminders must never change Remaining_Seats__c.');
    }


    // ==========================================
    // TEST 2: SYNC INVOCATION & EMAIL COUNT + NO DUPLICATES
    // ==========================================

    @IsTest
    static void testSendRemindersDirectlyAndPreventDuplicates() {
        Event__c ev = createEvent('Direct Reminder Event', 5, true, false, System.now().addHours(6));
        Contact con = createContact('Direct', 'direct@example.com');
        Registration__c reg = createRegistration(ev.Id, con.Id, false);

        List<Registration__c> queried = [
            SELECT Id, Name, Status__c, Reminder_Sent__c,
                   Contact__c, Contact__r.FirstName, Contact__r.Email,
                   Event__c, Event__r.Name, Event__r.Start_DateTime__c
            FROM Registration__c
            WHERE Id = :reg.Id
        ];

        Test.startTest();
        EventReminderService.sendReminders(null);
        EventReminderService.sendReminders(new List<Registration__c>());
        EventReminderService.sendReminders(queried);
        Integer invocationsFirst = Limits.getEmailInvocations();

        // Re-query and run again: must not send a second email
        queried = [
            SELECT Id, Name, Status__c, Reminder_Sent__c,
                   Contact__c, Contact__r.FirstName, Contact__r.Email,
                   Event__c, Event__r.Name, Event__r.Start_DateTime__c
            FROM Registration__c
            WHERE Id = :reg.Id
        ];
        EventReminderService.sendReminders(queried);
        Integer invocationsSecond = Limits.getEmailInvocations();
        Test.stopTest();

        System.assertEquals(1, invocationsFirst, 'Exactly one email batch call should be sent.');
        System.assertEquals(1, invocationsSecond, 'Already-reminded registration must not send a second email.');
        System.assertEquals(
            true,
            [SELECT Reminder_Sent__c FROM Registration__c WHERE Id = :reg.Id].Reminder_Sent__c
        );
    }


    // ==========================================
    // TEST 3: SCHEDULABLE CONTEXT & RE-SCHEDULING
    // ==========================================

    @IsTest
    static void testSchedulableRegistration() {
        String testJobName = 'Test Event Reminder Hourly ' + String.valueOf(System.currentTimeMillis());

        Test.startTest();
        Id firstId = EventReminderScheduler.scheduleJob(testJobName);
        Id secondId = EventReminderScheduler.scheduleJob(testJobName);
        Test.stopTest();

        System.assertNotEquals(null, firstId, 'First scheduled job ID must be returned.');
        System.assertNotEquals(null, secondId, 'Replacement scheduled job ID must be returned.');
        System.assertNotEquals(firstId, secondId, 'Prior job must be aborted and replaced.');
    }


    // ==========================================
    // TEST 4: INVOCABLE ENTRY POINT
    // ==========================================

    @IsTest
    static void testInvocableTrigger() {
        Event__c ev = createEvent('Invocable Event', 5, true, false, System.now().addHours(18));
        Contact con = createContact('Invocable', 'invocable@example.com');
        Registration__c reg = createRegistration(ev.Id, con.Id, false);

        Test.startTest();
        EventReminderService.triggerRemindersFromFlow();
        Test.stopTest();

        System.assertEquals(
            true,
            [SELECT Reminder_Sent__c FROM Registration__c WHERE Id = :reg.Id].Reminder_Sent__c,
            'Invocable trigger must queue batch and set Reminder_Sent__c = true.'
        );
    }
}