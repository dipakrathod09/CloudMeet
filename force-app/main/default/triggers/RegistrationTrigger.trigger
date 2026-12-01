trigger RegistrationTrigger on Registration__c (
    after insert,
    after update,
    after delete,
    after undelete
) {

    if (Trigger.isInsert || Trigger.isUndelete) {

        RegistrationHandler.applyChanges(
            Trigger.new,
            null
        );

    } else if (Trigger.isUpdate) {

        RegistrationHandler.applyChanges(
            Trigger.new,
            Trigger.old
        );

    } else if (Trigger.isDelete) {

        RegistrationHandler.applyChanges(
            null,
            Trigger.old
        );
    }
}