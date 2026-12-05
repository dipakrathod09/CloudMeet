// Find the Experience Cloud guest user and assign Razorpay_Event_Publish
List<User> guestUsers = [
    SELECT Id, Name, ProfileId, Profile.Name, IsActive
    FROM User
    WHERE UserType = 'Guest'
    AND IsActive = true
];

System.debug('Guest users found: ' + guestUsers.size());

for (User u : guestUsers) {
    System.debug('Guest: ' + u.Name + ' | Profile: ' + u.Profile.Name + ' | Id: ' + u.Id);
}

List<PermissionSet> psList = [
    SELECT Id, Name
    FROM PermissionSet
    WHERE Name = 'Razorpay_Event_Publish'
    LIMIT 1
];

if (psList.isEmpty()) {
    System.debug('Permission set Razorpay_Event_Publish not found.');
} else if (guestUsers.isEmpty()) {
    System.debug('No guest users found.');
} else {
    // Assign to all active guest users (only one site)
    List<PermissionSetAssignment> assignments = new List<PermissionSetAssignment>();
    for (User u : guestUsers) {
        assignments.add(new PermissionSetAssignment(
            AssigneeId = u.Id,
            PermissionSetId = psList[0].Id
        ));
    }
    insert assignments;
    System.debug('Assigned Razorpay_Event_Publish to ' + assignments.size() + ' guest user(s).');
}
