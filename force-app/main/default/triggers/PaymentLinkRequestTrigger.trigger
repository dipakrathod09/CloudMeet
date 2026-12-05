/**
 * Fires when a payment link is requested for a Lead.
 * Runs as the Automated Process entity, so the enqueued queueable
 * can access the Razorpay named credential (guest users cannot).
 */
trigger PaymentLinkRequestTrigger on Payment_Link_Request__e (after insert) {

    for (Payment_Link_Request__e evt : Trigger.new) {
        if (String.isBlank(evt.LeadId__c)) {
            continue;
        }

        Integer expiryMinutes = 60;
        if (evt.ExpiryMinutes__c != null && evt.ExpiryMinutes__c > 0) {
            expiryMinutes = evt.ExpiryMinutes__c.intValue();
        }

        System.enqueueJob(
            new RazorpayService.CreatePaymentLinkQueueable(
                Id.valueOf(evt.LeadId__c),
                expiryMinutes
            )
        );
    }
}
