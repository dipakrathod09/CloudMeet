// Find the Experience Cloud guest user and assign Razorpay_Event_Publish & Razorpay_API_Access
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
    WHERE Name IN ('Razorpay_Event_Publish', 'Razorpay_API_Access')
];

if (psList.isEmpty()) {
    System.debug('Target permission sets not found.');
} else if (guestUsers.isEmpty()) {
    System.debug('No guest users found.');
} else {
    Set<String> existingPairs = new Set<String>();
    for (PermissionSetAssignment existing : [
        SELECT AssigneeId, PermissionSetId
        FROM PermissionSetAssignment
        WHERE AssigneeId IN :guestUsers
        AND PermissionSetId IN :psList
    ]) {
        existingPairs.add(existing.AssigneeId + ':' + existing.PermissionSetId);
    }

    List<PermissionSetAssignment> assignments = new List<PermissionSetAssignment>();
    for (User u : guestUsers) {
        for (PermissionSet ps : psList) {
            if (!existingPairs.contains(u.Id + ':' + ps.Id)) {
                assignments.add(new PermissionSetAssignment(
                    AssigneeId = u.Id,
                    PermissionSetId = ps.Id
                ));
            }
        }
    }
    if (!assignments.isEmpty()) {
        insert assignments;
    }
    System.debug('Added ' + assignments.size() + ' guest permission set assignment(s).');
}
