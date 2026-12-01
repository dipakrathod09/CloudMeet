@IsTest
private class OpportunityHandlerTest {

    private static Product2 createEventProduct(String name, Integer capacity) {
        Product2 prod = new Product2(
            Name = name,
            RecordTypeId = PublicRegistrationService.getEventProductRecordTypeId(),
            Family = 'Event',
            IsActive = true,
            Start_DateTime__c = System.now().addDays(10),
            Max_Seats__c = capacity,
            Remaining_Seats__c = capacity,
            Allow_Special_Requests__c = false,
            Published__c = true
        );
        insert as system prod;
        return prod;
    }

    private static Opportunity createBooking(Id productId, String stageName) {
        return new Opportunity(
            Name = 'Seat Booking',
            RecordTypeId = PublicRegistrationService.getEventRegistrationRecordTypeId(),
            Event_Product__c = productId,
            StageName = stageName,
            CloseDate = Date.today()
        );
    }

    private static Product2 getProduct(Id productId) {
        return [
            SELECT Remaining_Seats__c, Total_Registrations__c, Total_VIP_Registrations__c
            FROM Product2
            WHERE Id = :productId
            WITH SYSTEM_MODE
        ];
    }

    @IsTest
    static void testNormalAndBulkBookings() {
        Product2 prod = createEventProduct('Bulk Product Event', 200);
        List<Opportunity> opps = new List<Opportunity>();
        for (Integer i = 0; i < 200; i++) {
            opps.add(createBooking(prod.Id, 'Confirmed'));
        }

        Test.startTest();
        insert as system opps;
        Test.stopTest();

        Product2 refreshed = getProduct(prod.Id);
        System.assertEquals(0, refreshed.Remaining_Seats__c);
        System.assertEquals(200, refreshed.Total_Registrations__c);
    }

    @IsTest
    static void testStageChangeDeleteUndeleteAndNoDoubleDeduction() {
        Product2 prod = createEventProduct('Lifecycle Product Event', 5);
        Opportunity opp = createBooking(prod.Id, 'Confirmed');
        insert as system opp;
        System.assertEquals(4, getProduct(prod.Id).Remaining_Seats__c);

        Test.startTest();
        update as system new Opportunity(Id = opp.Id, Reminder_Sent__c = true);
        System.assertEquals(4, getProduct(prod.Id).Remaining_Seats__c);

        update as system new Opportunity(Id = opp.Id, StageName = 'Rejected');
        System.assertEquals(5, getProduct(prod.Id).Remaining_Seats__c);

        update as system new Opportunity(Id = opp.Id, StageName = 'Confirmed');
        System.assertEquals(4, getProduct(prod.Id).Remaining_Seats__c);

        delete as system opp;
        System.assertEquals(5, getProduct(prod.Id).Remaining_Seats__c);
        System.assertEquals(0, getProduct(prod.Id).Total_Registrations__c);

        undelete as system opp;
        System.assertEquals(4, getProduct(prod.Id).Remaining_Seats__c);
        System.assertEquals(1, getProduct(prod.Id).Total_Registrations__c);
        Test.stopTest();
    }

    @IsTest
    static void testPreventOverbookingAndVIPPolicy() {
        Product2 prod = createEventProduct('Overbook Product Event', 1);
        List<Opportunity> opps = new List<Opportunity>{
            createBooking(prod.Id, 'Confirmed'),
            createBooking(prod.Id, 'Confirmed')
        };

        Boolean failed = false;
        Test.startTest();
        try {
            insert as system opps;
        } catch (DmlException ex) {
            failed = ex.getMessage().contains('Not enough regular seats available');
        }
        Test.stopTest();

        System.assertEquals(true, failed);
        System.assertEquals(1, getProduct(prod.Id).Remaining_Seats__c);
        System.assertEquals(true, OpportunityHandler.consumesSeat('Confirmed'));
        System.assertEquals(false, OpportunityHandler.consumesSeat('Approved'));
        System.assertEquals(false, OpportunityHandler.consumesSeat('Pending Approval'));
        System.assertEquals(false, OpportunityHandler.consumesSeat('Rejected'));
        System.assertEquals(false, OpportunityHandler.consumesSeat(null));

        OpportunityHandler.submitVIPApprovalRequests(null);
        OpportunityHandler.submitVIPApprovalRequests(new List<Id>());

        Product2 otherEvent = createEventProduct('Multi Event Check', 3);
        Opportunity pending = createBooking(otherEvent.Id, 'Confirmed');
        insert as system pending;
        System.assertEquals(1, getProduct(otherEvent.Id).Total_Registrations__c);
    }
}
