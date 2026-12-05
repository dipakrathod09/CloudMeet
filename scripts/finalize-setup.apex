// Setup operations only: reschedule job + guest permset assignment
EventReminderScheduler.scheduleHourly();
System.debug('Reminder job rescheduled');

List<User> guestUsers = [SELECT Id FROM User WHERE UserType = 'Guest' AND IsActive = true];
List<PermissionSet> psList = [SELECT Id FROM PermissionSet WHERE Name = 'Razorpay_Event_Publish' LIMIT 1];
if (!guestUsers.isEmpty() && !psList.isEmpty()) {
    for (User u : guestUsers) {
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
