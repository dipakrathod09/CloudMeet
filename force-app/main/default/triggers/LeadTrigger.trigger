trigger LeadTrigger on Lead (after insert, after update) {
    if (Trigger.isInsert) {
        LeadHandler.applyChanges(Trigger.new, null);
    } else if (Trigger.isUpdate) {
        LeadHandler.applyChanges(Trigger.new, Trigger.old);
    }
}
