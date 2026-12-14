trigger CaseTrigger on Case(before insert, before update) {
  if (Trigger.isBefore && Trigger.isInsert) {
    CaseHandler.beforeInsert(Trigger.new);
  } else if (Trigger.isBefore && Trigger.isUpdate) {
    CaseHandler.beforeUpdate(Trigger.new, Trigger.oldMap);
  }
}
