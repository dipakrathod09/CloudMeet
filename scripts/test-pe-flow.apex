// Publish a Payment_Link_Request__e for the most recent Pending Payment Lead
List<Lead> pendingLeads = [
    SELECT Id, Name, Status, Payment_URL__c
    FROM Lead
    WHERE Status = 'Pending Payment'
    AND Event_Product__c != null
    ORDER BY CreatedDate DESC
    LIMIT 1
];

if (pendingLeads.isEmpty()) {
    System.debug('No pending payment leads found.');
} else {
    Database.SaveResult result = EventBus.publish(
        new Payment_Link_Request__e(
            LeadId__c = String.valueOf(pendingLeads[0].Id),
            ExpiryMinutes__c = 60
        )
    );
    System.debug('Publish success: ' + result.isSuccess());
    System.debug('Published request for Lead: ' + pendingLeads[0].Name + ' (' + pendingLeads[0].Id + ')');
}
