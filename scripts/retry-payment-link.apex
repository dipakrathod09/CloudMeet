// Re-enqueue payment link creation for the latest pending Lead
List<Lead> pendingLeads = [
    SELECT Id
    FROM Lead
    WHERE Status = 'Pending Payment'
    AND Event_Product__c != null
    ORDER BY CreatedDate DESC
    LIMIT 1
];

if (pendingLeads.isEmpty()) {
    System.debug('No pending payment leads found.');
} else {
    System.enqueueJob(new RazorpayService.CreatePaymentLinkQueueable(pendingLeads[0].Id, 60));
    System.debug('Enqueued payment link creation for Lead: ' + pendingLeads[0].Id);
}
