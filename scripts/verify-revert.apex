// Verify all Razorpay components are gone
// 1. Apex classes
List<ApexClass> razorpayClasses = [
    SELECT Name FROM ApexClass
    WHERE Name IN ('RazorpayService', 'RazorpayWebhookResource', 'LeadHandler')
];
System.debug('Razorpay classes remaining: ' + razorpayClasses.size());

// 2. Check Ticket_Price__c field gone from Product2
Map<String, Schema.SObjectField> p2Fields = Schema.SObjectType.Product2.fields.getMap();
System.debug('Ticket_Price__c exists: ' + p2Fields.containsKey('Ticket_Price__c'));

// 3. Check Payment__c object gone
Map<String, Schema.SObjectType> globals = Schema.getGlobalDescribe();
System.debug('Payment__c exists: ' + globals.containsKey('Payment__c'));
System.debug('Payment_Link_Request__e exists: ' + globals.containsKey('Payment_Link_Request__e__x'));
System.debug('Razorpay_Settings__mdt exists: ' + globals.containsKey('Razorpay_Settings__mdt'));

// 4. Check Lead fields gone
Map<String, Schema.SObjectField> leadFields = Schema.SObjectType.Lead.fields.getMap();
System.debug('Lead.Is_VIP_Request__c exists: ' + leadFields.containsKey('Is_VIP_Request__c'));
System.debug('Lead.Payment_URL__c exists: ' + leadFields.containsKey('Payment_URL__c'));

// 5. Check remaining triggers
List<ApexTrigger> triggers = [SELECT Name FROM ApexTrigger];
String triggerNames = '';
for (ApexTrigger t : triggers) { triggerNames += t.Name + ' '; }
System.debug('Triggers in org: ' + triggerNames.trim());

// 6. Check remaining scheduled jobs (reminder should be back)
for (CronTrigger ct : [SELECT CronExpression, Status, NextFireTime FROM CronTrigger]) {
    System.debug('Scheduled: ' + ct.CronExpression + ' state=' + ct.Status + ' next=' + ct.NextFireTime);
}
