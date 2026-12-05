// 1. Reschedule reminder job
EventReminderScheduler.scheduleHourly();
System.debug('Reminder job rescheduled');

// 2. Re-assign Razorpay_Event_Publish to the guest user
List<User> guestUsers = [SELECT Id FROM User WHERE UserType = 'Guest' AND IsActive = true];
List<PermissionSet> psList = [SELECT Id FROM PermissionSet WHERE Name = 'Razorpay_Event_Publish' LIMIT 1];
if (!guestUsers.isEmpty() && !psList.isEmpty()) {
    for (User u : guestUsers) {
        // avoid duplicate assignment
        List<PermissionSetAssignment> existing = [
            SELECT Id FROM PermissionSetAssignment
            WHERE AssigneeId = :u.Id AND PermissionSetId = :psList[0].Id
        ];
        if (existing.isEmpty()) {
            insert new PermissionSetAssignment(AssigneeId = u.Id, PermissionSetId = psList[0].Id);
        }
    }
    System.debug('Guest permset assigned to ' + guestUsers.size() + ' user(s)');
}

// 3. Create a fresh paid test event
Id rtId = Schema.SObjectType.Product2.getRecordTypeInfosByDeveloperName().get('Event').getRecordTypeId();
Product2 paidEvent = new Product2(
    Name = 'TEST: Paid Conference Rs.499 (Seats Available)',
    RecordTypeId = rtId,
    Family = 'Event',
    IsActive = true,
    Published__c = true,
    Max_Seats__c = 10,
    Remaining_Seats__c = 10,
    Ticket_Price__c = 499,
    Allow_Special_Requests__c = false,
    Start_DateTime__c = System.now().addDays(14)
);
insert paidEvent;
System.debug('Created test event: ' + paidEvent.Id);

// 4. Verify custom metadata record deployed
List<Razorpay_Settings__mdt> mdt = [SELECT DeveloperName, Callback_Base_URL__c, Default_Currency__c FROM Razorpay_Settings__mdt];
for (Razorpay_Settings__mdt m : mdt) {
    System.debug('MDT: ' + m.DeveloperName + ' | currency=' + m.Default_Currency__c + ' | callback=' + m.Callback_Base_URL__c);
}
