@IsTest
private class RegistrationHandlerTest {

    // ==========================================
    // TEST DATA HELPERS
    // ==========================================

    private static Event__c createEvent(
        String eventName,
        Integer capacity
    ) {

        Event__c eventRecord = new Event__c(
            Name = eventName,
            Start_DateTime__c = System.now().addDays(10),
            Max_Seats__c = capacity,
            Remaining_Seats__c = capacity,
            Allow_Special_Requests__c = false,
            Published__c = true
        );

        insert as system eventRecord;

        return eventRecord;
    }


    private static Registration__c createRegistration(
        Id eventId
    ) {

        return new Registration__c(
            Event__c = eventId,
            Status__c = 'Confirmed'
        );
    }


    private static Integer getRemainingSeats(
        Id eventId
    ) {

        Event__c eventRecord = [
            SELECT Remaining_Seats__c
            FROM Event__c
            WHERE Id = :eventId
            WITH SYSTEM_MODE
        ];

        return eventRecord.Remaining_Seats__c.intValue();
    }


    // ==========================================
    // TEST 1: NORMAL REGISTRATION
    // ==========================================

    @IsTest
    static void testNormalRegistration() {

        Event__c eventRecord =
            createEvent('Normal Test', 10);

        Registration__c reg =
            createRegistration(eventRecord.Id);

        Test.startTest();

        insert as system reg;

        Test.stopTest();

        System.assertEquals(
            9,
            getRemainingSeats(eventRecord.Id),
            'One confirmed registration must consume one seat.'
        );
    }


    // ==========================================
    // TEST 2: BULK REGISTRATIONS
    // ==========================================

    @IsTest
    static void testBulkRegistration() {

        Event__c eventRecord =
            createEvent('Bulk Test', 200);

        List<Registration__c> registrations =
            new List<Registration__c>();

        for (Integer i = 0; i < 200; i++) {

            registrations.add(
                createRegistration(eventRecord.Id)
            );
        }

        Test.startTest();

        insert as system registrations;

        Test.stopTest();

        System.assertEquals(
            0,
            getRemainingSeats(eventRecord.Id),
            'All 200 regular seats must be allocated.'
        );

        Integer registrationCount = [
            SELECT COUNT()
            FROM Registration__c
            WHERE Event__c = :eventRecord.Id
            WITH SYSTEM_MODE
        ];

        System.assertEquals(
            200,
            registrationCount,
            'All 200 registrations must be created.'
        );
    }


    // ==========================================
    // TEST 3: MULTIPLE EVENTS
    // ==========================================

    @IsTest
    static void testMultipleEvents() {

        Event__c eventA =
            createEvent('Event A', 10);

        Event__c eventB =
            createEvent('Event B', 20);

        List<Registration__c> registrations =
            new List<Registration__c>{

                createRegistration(eventA.Id),
                createRegistration(eventA.Id),
                createRegistration(eventB.Id)
            };

        Test.startTest();

        insert as system registrations;

        Test.stopTest();

        System.assertEquals(
            8,
            getRemainingSeats(eventA.Id),
            'Event A must consume two seats.'
        );

        System.assertEquals(
            19,
            getRemainingSeats(eventB.Id),
            'Event B must consume one seat.'
        );
    }


    // ==========================================
    // TEST 4: PREVENT DOUBLE DEDUCTION
    // ==========================================

    @IsTest
    static void testNoDoubleDeduction() {

        Event__c eventRecord =
            createEvent('Update Test', 5);

        Registration__c reg =
            createRegistration(eventRecord.Id);

        insert as system reg;

        System.assertEquals(
            4,
            getRemainingSeats(eventRecord.Id),
            'Initial registration must consume one seat.'
        );

        Test.startTest();

        // Update only the required field.
        Registration__c updatedReg =
            new Registration__c(
                Id = reg.Id,
                Reminder_Sent__c = true
            );

        update as system updatedReg;

        Test.stopTest();

        System.assertEquals(
            4,
            getRemainingSeats(eventRecord.Id),
            'Updating an unrelated field must not consume a seat.'
        );

        Registration__c savedReg = [
            SELECT Reminder_Sent__c
            FROM Registration__c
            WHERE Id = :reg.Id
            WITH SYSTEM_MODE
        ];

        System.assertEquals(
            true,
            savedReg.Reminder_Sent__c,
            'Reminder Sent must be updated successfully.'
        );
    }


    // ==========================================
    // TEST 5: DELETE AND UNDELETE
    // ==========================================

    @IsTest
    static void testDeleteAndUndelete() {

        Event__c eventRecord =
            createEvent('Delete Test', 5);

        Registration__c reg =
            createRegistration(eventRecord.Id);

        insert as system reg;

        System.assertEquals(
            4,
            getRemainingSeats(eventRecord.Id),
            'Initial registration must consume one seat.'
        );

        Test.startTest();

        // Delete the registration.
        delete as system reg;

        System.assertEquals(
            5,
            getRemainingSeats(eventRecord.Id),
            'Deleting a confirmed registration must restore one seat.'
        );

        // Restore the registration.
        undelete as system reg;

        Test.stopTest();

        System.assertEquals(
            4,
            getRemainingSeats(eventRecord.Id),
            'Restoring a confirmed registration must consume one seat.'
        );
    }


    // ==========================================
    // TEST 6: REGISTRATION STATUS CHANGE
    // ==========================================

    @IsTest
    static void testStatusChange() {

        Event__c eventRecord =
            createEvent('Status Test', 5);

        Registration__c reg =
            createRegistration(eventRecord.Id);

        insert as system reg;

        System.assertEquals(
            4,
            getRemainingSeats(eventRecord.Id),
            'Initial confirmed registration must consume one seat.'
        );

        Test.startTest();

        // Confirmed -> Rejected
        Registration__c rejectedReg =
            new Registration__c(
                Id = reg.Id,
                Status__c = 'Rejected'
            );

        update as system rejectedReg;

        System.assertEquals(
            5,
            getRemainingSeats(eventRecord.Id),
            'Changing Confirmed to Rejected must restore one seat.'
        );

        // Rejected -> Confirmed
        Registration__c confirmedReg =
            new Registration__c(
                Id = reg.Id,
                Status__c = 'Confirmed'
            );

        update as system confirmedReg;

        Test.stopTest();

        System.assertEquals(
            4,
            getRemainingSeats(eventRecord.Id),
            'Changing Rejected to Confirmed must allocate one seat.'
        );
    }


    // ==========================================
    // TEST 7: PREVENT BULK OVERBOOKING
    // ==========================================

    @IsTest
    static void testPreventOverbooking() {

        Event__c eventRecord =
            createEvent('Overbooking Test', 1);

        List<Registration__c> registrations =
            new List<Registration__c>{

                createRegistration(eventRecord.Id),
                createRegistration(eventRecord.Id)
            };

        Boolean failed = false;

        Test.startTest();

        try {

            // Attempt to book two seats when
            // only one regular seat is available.
            insert as system registrations;

        } catch (DmlException ex) {

            failed = true;

            System.assert(
                ex.getMessage().contains(
                    'Not enough regular seats available'
                ),
                'The failure must be caused by the seat allocation guard.'
            );
        }

        Test.stopTest();

        System.assertEquals(
            true,
            failed,
            'Overbooking must be prevented.'
        );

        System.assertEquals(
            1,
            getRemainingSeats(eventRecord.Id),
            'Failed transaction must not consume any seats.'
        );

        Integer registrationCount = [
            SELECT COUNT()
            FROM Registration__c
            WHERE Event__c = :eventRecord.Id
            WITH SYSTEM_MODE
        ];

        System.assertEquals(
            0,
            registrationCount,
            'Failed transaction must not create registrations.'
        );
    }


    // ==========================================
    // TEST 8: VIP SEAT CONSUMPTION POLICY
    // ==========================================

    @IsTest
    static void testVIPPolicy() {

        System.assertEquals(
            true,
            RegistrationHandler.consumesSeat('Confirmed'),
            'Confirmed registration must consume a regular seat.'
        );

        System.assertEquals(
            false,
            RegistrationHandler.consumesSeat('Approved'),
            'Approved VIP must not consume a regular seat.'
        );

        System.assertEquals(
            false,
            RegistrationHandler.consumesSeat('Pending Approval'),
            'Pending VIP must not consume a regular seat.'
        );

        System.assertEquals(
            false,
            RegistrationHandler.consumesSeat('Rejected'),
            'Rejected registration must not consume a regular seat.'
        );

        System.assertEquals(
            false,
            RegistrationHandler.consumesSeat(null),
            'Null status must not consume a regular seat.'
        );

        RegistrationHandler.submitVIPApprovalRequests(null);
        RegistrationHandler.submitVIPApprovalRequests(new List<Id>());
    }
}