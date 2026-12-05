// Data operation: create the paid test event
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

List<Razorpay_Settings__mdt> mdt = [SELECT DeveloperName, Callback_Base_URL__c, Default_Currency__c FROM Razorpay_Settings__mdt];
for (Razorpay_Settings__mdt m : mdt) {
    System.debug('MDT: ' + m.DeveloperName + ' | currency=' + m.Default_Currency__c + ' | callback=' + m.Callback_Base_URL__c);
}
