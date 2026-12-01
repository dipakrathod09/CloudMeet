public without sharing class RegistrationHandler {

    // Prevent recursive seat-changing operations.
    private static Boolean running = false;

    // Prevent sending duplicate VIP emails in the same transaction.
    private static Set<Id> vipEmailsSent = new Set<Id>();

    public class SeatAllocationException extends Exception {}


    // ==========================================
    // 1. DETERMINE REGULAR SEAT CONSUMPTION
    // ==========================================

    public static Boolean consumesSeat(String status) {

        // Approved VIP registrations do not
        // consume regular seats.
        return status == 'Confirmed';
    }


    // ==========================================
    // 2. HANDLE REGISTRATION CHANGES
    // ==========================================

    public static void applyChanges(
        List<Registration__c> newRecords,
        List<Registration__c> oldRecords
    ) {

        // Event ID -> Net change in booked seats.
        Map<Id, Integer> seatDelta =
            new Map<Id, Integer>();

        // Registrations whose VIP outcome just changed.
        List<Registration__c> vipOutcomes =
            new List<Registration__c>();

        // Rejected VIP Contacts & Registrations for Campaign + Option 1 Lead capture.
        Set<Id> rejectedVipContactIds =
            new Set<Id>();
        List<Registration__c> rejectedVipRegs =
            new List<Registration__c>();

        // Contacts that just achieved a Confirmed or Approved booking.
        Set<Id> bookedContactIds =
            new Set<Id>();

        // Remove the previous seat consumption.
        if (oldRecords != null) {

            for (Registration__c reg : oldRecords) {

                if (consumesSeat(reg.Status__c)) {

                    addDelta(
                        seatDelta,
                        reg.Event__c,
                        -1
                    );
                }
            }
        }

        // Add the new seat consumption.
        if (newRecords != null) {

            Map<Id, Registration__c> oldMap =
                new Map<Id, Registration__c>();

            if (oldRecords != null) {
                for (Registration__c old : oldRecords) {
                    oldMap.put(old.Id, old);
                }
            }

            for (Registration__c reg : newRecords) {

                if (consumesSeat(reg.Status__c)) {

                    addDelta(
                        seatDelta,
                        reg.Event__c,
                        1
                    );
                }

                // Detect VIP approval / rejection transitions.
                Registration__c prior = oldMap.get(reg.Id);
                if (
                    prior != null &&
                    prior.Status__c == 'Pending Approval' &&
                    (reg.Status__c == 'Approved' || reg.Status__c == 'Rejected') &&
                    !vipEmailsSent.contains(reg.Id)
                ) {
                    vipOutcomes.add(reg);
                    vipEmailsSent.add(reg.Id);
                    if (reg.Status__c == 'Rejected') {
                        rejectedVipRegs.add(reg);
                        if (reg.Contact__c != null) {
                            rejectedVipContactIds.add(reg.Contact__c);
                        }
                    }
                }

                // Close open portal follow-up Leads once a booking is Confirmed or Approved.
                Boolean newlyBooked =
                    (reg.Status__c == 'Confirmed' || reg.Status__c == 'Approved') &&
                    (prior == null || (prior.Status__c != 'Confirmed' && prior.Status__c != 'Approved'));
                if (newlyBooked && reg.Contact__c != null) {
                    bookedContactIds.add(reg.Contact__c);
                }
            }
        }

        // Send VIP outcome emails, sync outreach Campaign + Leads, and close booked follow-up Leads.
        if (!vipOutcomes.isEmpty()) {
            sendVIPOutcomeEmails(vipOutcomes);
        }
        if (!rejectedVipContactIds.isEmpty()) {
            PublicRegistrationService.addContactsToOutreachCampaign(rejectedVipContactIds);
        }
        if (!rejectedVipRegs.isEmpty()) {
            PublicRegistrationService.createLeadsForRejectedVIPs(rejectedVipRegs);
        }
        if (!bookedContactIds.isEmpty()) {
            PublicRegistrationService.closePortalFollowUpLeads(bookedContactIds);
        }

        // No change in regular seat consumption.
        if (seatDelta.isEmpty()) {
            return;
        }

        // Reject unexpected recursive seat changes
        // instead of silently losing counter updates.
        if (running) {

            throw new SeatAllocationException(
                'Recursive seat allocation detected.'
            );
        }

        running = true;

        try {

            updateEventSeats(seatDelta);

        } finally {

            // Reset the guard even if an error occurs.
            running = false;
        }
    }


    // ==========================================
    // 2B. SUBMIT VIP APPROVAL REQUESTS (INVOCABLE)
    // ==========================================

    /**
     * Submits Pending Approval registrations into VIP_Registration_Approval
     * using an active internal submitter so guest/organizer changes never fail
     * when a previous Event Owner is deactivated.
     */
    @InvocableMethod(
        label='Submit VIP Approval Requests'
        description='Submits pending VIP registrations for approval using an active internal submitter.'
    )
    public static void submitVIPApprovalRequests(List<Id> registrationIds) {
        if (registrationIds == null || registrationIds.isEmpty()) {
            return;
        }

        List<Registration__c> regs = [
            SELECT Id,
                   Status__c,
                   Event__c,
                   Event__r.OwnerId,
                   Event__r.Owner.IsActive,
                   Event_Approver__c,
                   Event_Approver__r.IsActive
            FROM Registration__c
            WHERE Id IN :registrationIds
              AND Status__c = 'Pending Approval'
            WITH SYSTEM_MODE
        ];

        if (regs.isEmpty()) {
            return;
        }

        Id fallbackSubmitterId = resolveActiveSubmitterId();
        Id fallbackApproverId = resolveActiveApproverId();
        List<Approval.ProcessSubmitRequest> requests =
            new List<Approval.ProcessSubmitRequest>();

        for (Registration__c reg : regs) {
            Id approverId =
                (reg.Event_Approver__c != null && reg.Event_Approver__r.IsActive)
                    ? reg.Event_Approver__c
                    : fallbackApproverId;

            if (approverId == null) {
                continue;
            }

            // Use the active Event Owner when eligible; otherwise fall back to
            // an active Event Organizer or System Administrator.
            Id submitterId =
                (reg.Event__r != null &&
                 reg.Event__r.Owner != null &&
                 reg.Event__r.Owner.IsActive)
                    ? reg.Event__r.OwnerId
                    : fallbackSubmitterId;

            if (submitterId == null) {
                continue;
            }

            Approval.ProcessSubmitRequest req = new Approval.ProcessSubmitRequest();
            req.setObjectId(reg.Id);
            req.setProcessDefinitionNameOrId('VIP_Registration_Approval');
            req.setSubmitterId(submitterId);
            req.setComments('Special registration request. Event is full.');
            requests.add(req);
        }

        if (requests.isEmpty()) {
            return;
        }

        List<Approval.ProcessResult> results = Approval.process(requests, false);
        for (Approval.ProcessResult res : results) {
            if (!res.isSuccess()) {
                for (Database.Error err : res.getErrors()) {
                    System.debug(
                        LoggingLevel.ERROR,
                        'VIP approval submission error: ' + err.getMessage()
                    );
                }
            }
        }
    }


    private static Id resolveActiveSubmitterId() {
        List<User> organizers = [
            SELECT Id
            FROM User
            WHERE IsActive = TRUE
              AND UserType = 'Standard'
              AND Profile.Name = 'Event_Organizer'
              AND Profile.UserLicense.Name = 'Salesforce'
            WITH SYSTEM_MODE
            LIMIT 1
        ];
        if (!organizers.isEmpty()) {
            return organizers[0].Id;
        }

        List<User> admins = [
            SELECT Id
            FROM User
            WHERE IsActive = TRUE
              AND UserType = 'Standard'
              AND Profile.Name = 'System Administrator'
            WITH SYSTEM_MODE
            LIMIT 1
        ];
        return admins.isEmpty() ? null : admins[0].Id;
    }


    private static Id resolveActiveApproverId() {
        List<User> approvers = [
            SELECT Id
            FROM User
            WHERE IsActive = TRUE
              AND UserType = 'Standard'
              AND Profile.Name = 'Event_Approver'
            WITH SYSTEM_MODE
            LIMIT 1
        ];
        if (!approvers.isEmpty()) {
            return approvers[0].Id;
        }

        List<User> admins = [
            SELECT Id
            FROM User
            WHERE IsActive = TRUE
              AND UserType = 'Standard'
              AND Profile.Name = 'System Administrator'
            WITH SYSTEM_MODE
            LIMIT 1
        ];
        return admins.isEmpty() ? null : admins[0].Id;
    }


    // ==========================================
    // 3. UPDATE EVENT CAPACITY
    // ==========================================

    private static void updateEventSeats(
        Map<Id, Integer> seatDelta
    ) {

        Set<Id> eventIds = seatDelta.keySet();

        // Lock affected Event records.
        Map<Id, Event__c> lockedEvents =
            new Map<Id, Event__c>([

                SELECT Id,
                       Name,
                       Max_Seats__c,
                       Remaining_Seats__c
                FROM Event__c
                WHERE Id IN :eventIds
                WITH SYSTEM_MODE
                FOR UPDATE

            ]);

        List<Event__c> eventsToUpdate =
            new List<Event__c>();

        for (Id eventId : eventIds) {

            Event__c eventRecord =
                lockedEvents.get(eventId);

            if (eventRecord == null) {

                throw new SeatAllocationException(
                    'Related event was not found.'
                );
            }

            if (
                eventRecord.Remaining_Seats__c == null ||
                eventRecord.Max_Seats__c == null
            ) {

                throw new SeatAllocationException(
                    'Event capacity is not configured.'
                );
            }

            Integer change = seatDelta.get(eventId);

            Decimal newRemainingSeats =
                eventRecord.Remaining_Seats__c - change;

            // Prevent regular overbooking.
            if (newRemainingSeats < 0) {

                throw new SeatAllocationException(
                    'Not enough regular seats available for ' +
                    eventRecord.Name
                );
            }

            // Detect inconsistent seat restoration.
            if (
                newRemainingSeats >
                eventRecord.Max_Seats__c
            ) {

                throw new SeatAllocationException(
                    'Remaining seats cannot exceed maximum seats.'
                );
            }

            eventRecord.Remaining_Seats__c =
                newRemainingSeats;

            eventsToUpdate.add(eventRecord);
        }

        // One DML operation outside all loops.
        if (!eventsToUpdate.isEmpty()) {

            update as system eventsToUpdate;
        }
    }


    // ==========================================
    // 4. SEND VIP OUTCOME EMAILS (APEX)
    // ==========================================

    private static void sendVIPOutcomeEmails(
        List<Registration__c> outcomes
    ) {

        // Collect Contact and Event IDs to look up in one query each.
        Set<Id> contactIds = new Set<Id>();
        Set<Id> eventIds   = new Set<Id>();

        for (Registration__c reg : outcomes) {
            if (reg.Contact__c != null) contactIds.add(reg.Contact__c);
            if (reg.Event__c   != null) eventIds.add(reg.Event__c);
        }

        if (contactIds.isEmpty() || eventIds.isEmpty()) {
            return;
        }

        // Fetch Contacts.
        Map<Id, Contact> contacts =
            new Map<Id, Contact>([
                SELECT Id, FirstName, Email
                FROM Contact
                WHERE Id IN :contactIds
                WITH SYSTEM_MODE
            ]);

        // Fetch Events.
        Map<Id, Event__c> events =
            new Map<Id, Event__c>([
                SELECT Id, Name, Start_DateTime__c
                FROM Event__c
                WHERE Id IN :eventIds
                WITH SYSTEM_MODE
            ]);

        // Look up the verified Org-Wide Email Address once.
        List<OrgWideEmailAddress> owes = [
            SELECT Id
            FROM OrgWideEmailAddress
            WHERE Address = 'workevoqdipak@gmail.com'
            WITH SYSTEM_MODE
            LIMIT 1
        ];

        Id oweaId = owes.isEmpty() ? null : owes[0].Id;

        List<Messaging.SingleEmailMessage> mails =
            new List<Messaging.SingleEmailMessage>();

        for (Registration__c reg : outcomes) {

            Contact c   = contacts.get(reg.Contact__c);
            Event__c ev = events.get(reg.Event__c);

            if (c == null || String.isBlank(c.Email)) continue;
            if (ev == null) continue;

            String greeting = String.isBlank(c.FirstName) ? 'there' : c.FirstName;

            String eventDate = ev.Start_DateTime__c != null
                ? ev.Start_DateTime__c.format('MMMM dd, yyyy hh:mm a', 'Asia/Kolkata') + ' IST'
                : 'TBC';

            String subject;
            String body;

            if (reg.Status__c == 'Approved') {

                subject = 'You\'re in! VIP access approved \u2728';

                body =
                    'Hi ' + greeting + ',\n\n' +
                    'Even though ' + ev.Name + ' was fully booked, our Event Coordinator has personally approved your special request.\n\n' +
                    '\uD83D\uDCC5 Date and Time: ' + eventDate + '\n' +
                    '\uD83C\uDF9F\uFE0F VIP Reference: ' + reg.Name + '\n\n' +
                    'Please show this email at the VIP desk.\n\n' +
                    'See you there!\n\n' +
                    'Warm regards,\n' +
                    'The Events Team';

            } else {

                subject = 'An update on your event request';

                body =
                    'Hi ' + greeting + ',\n\n' +
                    'Thank you for your interest in ' + ev.Name + '.\n\n' +
                    'Unfortunately, we are unable to accommodate your special registration request at this time.\n\n' +
                    'Event: ' + ev.Name + '\n' +
                    'Registration Reference: ' + reg.Name + '\n' +
                    'Registration Status: Rejected\n\n' +
                    'New events open regularly, and we would love to welcome you to one of our upcoming events.\n\n' +
                    'Thank you for your understanding.\n\n' +
                    'With appreciation,\n' +
                    'The Events Team';
            }

            Messaging.SingleEmailMessage mail =
                new Messaging.SingleEmailMessage();

            mail.setToAddresses(new List<String>{ c.Email });
            mail.setSubject(subject);
            mail.setPlainTextBody(body);

            if (oweaId != null) {
                mail.setOrgWideEmailAddressId(oweaId);
            }

            mails.add(mail);
        }

        if (!mails.isEmpty()) {
            try {
                // allOrNothing=false: email failure must never roll back the registration.
                Messaging.SendEmailResult[] results = Messaging.sendEmail(mails, false);
                for (Messaging.SendEmailResult res : results) {
                    if (!res.isSuccess()) {
                        for (Messaging.SendEmailError err : res.getErrors()) {
                            System.debug(
                                LoggingLevel.ERROR,
                                'VIP outcome email error: ' + err.getMessage()
                            );
                        }
                    }
                }
            } catch (Exception ex) {
                System.debug(
                    LoggingLevel.ERROR,
                    'VIP outcome email failed: ' + ex.getMessage()
                );
            }
        }
    }


    // ==========================================
    // 5. ACCUMULATE SEAT CHANGES
    // ==========================================

    private static void addDelta(
        Map<Id, Integer> seatDelta,
        Id eventId,
        Integer change
    ) {

        if (eventId == null) {

            throw new SeatAllocationException(
                'Registration must have an Event.'
            );
        }

        Integer existingChange =
            seatDelta.containsKey(eventId)
                ? seatDelta.get(eventId)
                : 0;

        Integer netChange =
            existingChange + change;

        // Remove entries with no net seat change.
        if (netChange == 0) {

            seatDelta.remove(eventId);

        } else {

            seatDelta.put(eventId, netChange);
        }
    }
}