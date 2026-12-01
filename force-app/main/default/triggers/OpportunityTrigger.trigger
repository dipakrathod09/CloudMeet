trigger OpportunityTrigger on Opportunity (
    after insert,
    after update,
    after delete,
    after undelete
) {
    if (Trigger.isInsert || Trigger.isUndelete) {
        OpportunityHandler.applyChanges(Trigger.new, null);
    } else if (Trigger.isUpdate) {
        OpportunityHandler.applyChanges(Trigger.new, Trigger.old);
    } else if (Trigger.isDelete) {
        OpportunityHandler.applyChanges(null, Trigger.old);
    }
}
