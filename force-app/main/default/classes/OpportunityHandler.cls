public without sharing class OpportunityHandler {

    // Prevent recursive seat-changing operations.
    private static Boolean running = false;

    // Prevent sending duplicate VIP outcome emails in the same transaction.
    private static Set<Id> vipEmailsSent = new Set<Id>();

    private static final Set<String> COUNTED_STAGES = new Set<String>{
        'Confirmed',
        'Pending Approval',
        'Approved',
        'Rejected'
    };

    public class SeatAllocationException extends Exception {}


    // ==========================================
    // 1. DETERMINE REGULAR SEAT CONSUMPTION
    // ==========================================

    public static Boolean consumesSeat(String stageName) {
        // Approved VIP registrations do not consume regular seats.
        return stageName == 'Confirmed';
    }


    // ==========================================
    // 2. HANDLE EVENT OPPORTUNITY CHANGES
    // ==========================================

    public static void applyChanges(
        List<Opportunity> newRecords,
        List<Opportunity> oldRecords
    ) {
        Set<Id> affectedProductIds = new Set<Id>();
        Map<Id, Integer> seatDelta = new Map<Id, Integer>();
        List<Opportunity> vipOutcomes = new List<Opportunity>();
        List<Opportunity> rejectedVipOpps = new List<Opportunity>();
        Set<Id> rejectedVipContactIds = new Set<Id>();
        Set<Id> bookedContactIds = new Set<Id>();

        if (oldRecords != null) {
            for (Opportunity opp : oldRecords) {
                if (opp.Event_Product__c == null) {
                    continue;
                }
                affectedProductIds.add(opp.Event_Product__c);
                if (consumesSeat(opp.StageName)) {
                    addDelta(seatDelta, opp.Event_Product__c, -1);
                }
            }
        }

        if (newRecords != null) {
            Map<Id, Opportunity> oldMap = new Map<Id, Opportunity>();
            if (oldRecords != null) {
                for (Opportunity oldOpp : oldRecords) {
                    oldMap.put(oldOpp.Id, oldOpp);
                }
            }

            for (Opportunity opp : newRecords) {
                if (opp.Event_Product__c == null) {
                    continue;
                }
                affectedProductIds.add(opp.Event_Product__c);

                if (consumesSeat(opp.StageName)) {
                    addDelta(seatDelta, opp.Event_Product__c, 1);
                }

                Opportunity prior = oldMap.get(opp.Id);

                // Detect VIP approval / rejection transitions.
                if (
                    prior != null &&
                    prior.StageName == 'Pending Approval' &&
                    (opp.StageName == 'Approved' || opp.StageName == 'Rejected') &&
                    !vipEmailsSent.contains(opp.Id)
                ) {
                    vipOutcomes.add(opp);
                    vipEmailsSent.add(opp.Id);
                    if (opp.StageName == 'Rejected') {
                        rejectedVipOpps.add(opp);
                        if (opp.Attendee__c != null) {
                            rejectedVipContactIds.add(opp.Attendee__c);
                        }
                    }
                }

                // Close open portal follow-up Leads once a booking is Confirmed or Approved.
                Boolean newlyBooked =
                    (opp.StageName == 'Confirmed' || opp.StageName == 'Approved') &&
                    (prior == null || (prior.StageName != 'Confirmed' && prior.StageName != 'Approved'));
                if (newlyBooked && opp.Attendee__c != null) {
                    bookedContactIds.add(opp.Attendee__c);
                }
            }
        }

        if (!vipOutcomes.isEmpty()) {
            sendVIPOutcomeEmails(vipOutcomes);
        }
        if (!rejectedVipContactIds.isEmpty()) {
            PublicRegistrationService.addContactsToOutreachCampaign(rejectedVipContactIds);
        }
        if (!rejectedVipOpps.isEmpty()) {
            PublicRegistrationService.createLeadsForRejectedVIPs(rejectedVipOpps);
        }
        if (!bookedContactIds.isEmpty()) {
            PublicRegistrationService.closePortalFollowUpLeads(bookedContactIds);
        }

        if (affectedProductIds.isEmpty()) {
            return;
        }

        if (!seatDelta.isEmpty() && running) {
            throw new SeatAllocationException('Recursive seat allocation detected.');
        }

        Boolean acquiredSeatLock = !seatDelta.isEmpty();
        if (acquiredSeatLock) {
            running = true;
        }

        try {
            updateProductSeatsAndRollups(affectedProductIds, seatDelta);
        } finally {
            if (acquiredSeatLock) {
                running = false;
            }
        }
    }


    // ==========================================
    // 2B. SUBMIT VIP APPROVAL REQUESTS (INVOCABLE)
    // ==========================================

    /**
     * Submits Pending Approval Event Opportunities into VIP_Opportunity_Approval
     * using an active Salesforce-licensed internal submitter.
     */
    @InvocableMethod(
        label='Submit Opportunity VIP Approval Requests'
        description='Submits pending Event Registration Opportunities for approval using an active internal submitter.'
    )
    public static void submitVIPApprovalRequests(List<Id> opportunityIds) {
        if (opportunityIds == null || opportunityIds.isEmpty()) {
            return;
        }

        List<Opportunity> opps = [
            SELECT Id,
                   StageName,
                   Event_Product__c,
                   Event_Product__r.CreatedById,
                   Event_Approver__c,
                   Event_Approver__r.IsActive
            FROM Opportunity
            WHERE Id IN :opportunityIds
              AND StageName = 'Pending Approval'
              AND Event_Product__c != NULL
            WITH SYSTEM_MODE
        ];

        if (opps.isEmpty()) {
            return;
        }

        Id fallbackSubmitterId = resolveActiveInternalUserId('Event_Organizer');
        Id fallbackApproverId = fallbackSubmitterId;
        List<Approval.ProcessSubmitRequest> requests =
            new List<Approval.ProcessSubmitRequest>();

        for (Opportunity opp : opps) {
            Id approverId =
                (opp.Event_Approver__c != null && opp.Event_Approver__r.IsActive)
                    ? opp.Event_Approver__c
                    : fallbackApproverId;

            if (approverId == null) {
                continue;
            }

            Id submitterId = fallbackSubmitterId;
            if (submitterId == null) {
                continue;
            }

            Approval.ProcessSubmitRequest req = new Approval.ProcessSubmitRequest();
            req.setObjectId(opp.Id);
            req.setProcessDefinitionNameOrId('VIP_Opportunity_Approval');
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
                        'VIP Opportunity approval submission error: ' + err.getMessage()
                    );
                }
            }
        }
    }


    private static Id resolveActiveInternalUserId(String preferredProfileName) {
        if (String.isNotBlank(preferredProfileName)) {
            List<User> preferred = [
                SELECT Id
                FROM User
                WHERE IsActive = TRUE
                  AND UserType = 'Standard'
                  AND Profile.Name = :preferredProfileName
                  AND Profile.UserLicense.Name = 'Salesforce'
                WITH SYSTEM_MODE
                LIMIT 1
            ];
            if (!preferred.isEmpty()) {
                return preferred[0].Id;
            }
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
    // 3. UPDATE PRODUCT CAPACITY & ROLLUPS
    // ==========================================

    private static void updateProductSeatsAndRollups(
        Set<Id> affectedProductIds,
        Map<Id, Integer> seatDelta
    ) {
        Map<Id, Product2> lockedProducts = new Map<Id, Product2>([
            SELECT Id,
                   Name,
                   Max_Seats__c,
                   Remaining_Seats__c,
                   Total_Registrations__c,
                   Total_VIP_Registrations__c
            FROM Product2
            WHERE Id IN :affectedProductIds
            WITH SYSTEM_MODE
            FOR UPDATE
        ]);

        Map<Id, Integer> totalCounts = new Map<Id, Integer>();
        Map<Id, Integer> vipCounts = new Map<Id, Integer>();
        for (AggregateResult ar : [
            SELECT Event_Product__c productId, StageName stageName, COUNT(Id) cnt
            FROM Opportunity
            WHERE Event_Product__c IN :affectedProductIds
              AND StageName IN :COUNTED_STAGES
            WITH SYSTEM_MODE
            GROUP BY Event_Product__c, StageName
        ]) {
            Id prodId = (Id) ar.get('productId');
            String stageName = (String) ar.get('stageName');
            Integer cnt = (Integer) ar.get('cnt');
            totalCounts.put(prodId, (totalCounts.containsKey(prodId) ? totalCounts.get(prodId) : 0) + cnt);
            if (stageName == 'Approved') {
                vipCounts.put(prodId, (vipCounts.containsKey(prodId) ? vipCounts.get(prodId) : 0) + cnt);
            }
        }

        List<Product2> productsToUpdate = new List<Product2>();

        for (Id productId : affectedProductIds) {
            Product2 productRecord = lockedProducts.get(productId);
            if (productRecord == null) {
                throw new SeatAllocationException('Related event product was not found.');
            }

            Boolean changed = false;

            if (seatDelta.containsKey(productId)) {
                if (productRecord.Remaining_Seats__c == null || productRecord.Max_Seats__c == null) {
                    throw new SeatAllocationException('Event capacity is not configured.');
                }

                Integer change = seatDelta.get(productId);
                Decimal newRemainingSeats = productRecord.Remaining_Seats__c - change;

                if (newRemainingSeats < 0) {
                    throw new SeatAllocationException(
                        'Not enough regular seats available for ' + productRecord.Name
                    );
                }
                if (newRemainingSeats > productRecord.Max_Seats__c) {
                    throw new SeatAllocationException(
                        'Remaining seats cannot exceed maximum seats.'
                    );
                }

                if (productRecord.Remaining_Seats__c != newRemainingSeats) {
                    productRecord.Remaining_Seats__c = newRemainingSeats;
                    changed = true;
                }
            }

            Decimal nextTotal = totalCounts.containsKey(productId) ? totalCounts.get(productId) : 0;
            Decimal nextVip = vipCounts.containsKey(productId) ? vipCounts.get(productId) : 0;

            if (productRecord.Total_Registrations__c != nextTotal) {
                productRecord.Total_Registrations__c = nextTotal;
                changed = true;
            }
            if (productRecord.Total_VIP_Registrations__c != nextVip) {
                productRecord.Total_VIP_Registrations__c = nextVip;
                changed = true;
            }

            if (changed) {
                productsToUpdate.add(productRecord);
            }
        }

        if (!productsToUpdate.isEmpty()) {
            update as system productsToUpdate;
        }
    }


    // ==========================================
    // 4. SEND VIP OUTCOME EMAILS (APEX)
    // ==========================================

    private static void sendVIPOutcomeEmails(List<Opportunity> outcomes) {
        Set<Id> contactIds = new Set<Id>();
        Set<Id> productIds = new Set<Id>();

        for (Opportunity opp : outcomes) {
            if (opp.Attendee__c != null) contactIds.add(opp.Attendee__c);
            if (opp.Event_Product__c != null) productIds.add(opp.Event_Product__c);
        }

        if (contactIds.isEmpty() || productIds.isEmpty()) {
            return;
        }

        Map<Id, Contact> contacts = new Map<Id, Contact>([
            SELECT Id, FirstName, Email
            FROM Contact
            WHERE Id IN :contactIds
            WITH SYSTEM_MODE
        ]);

        Map<Id, Product2> products = new Map<Id, Product2>([
            SELECT Id, Name, Start_DateTime__c
            FROM Product2
            WHERE Id IN :productIds
            WITH SYSTEM_MODE
        ]);

        List<OrgWideEmailAddress> owes = [
            SELECT Id
            FROM OrgWideEmailAddress
            WHERE Address = 'workevoqdipak@gmail.com'
            WITH SYSTEM_MODE
            LIMIT 1
        ];
        Id oweaId = owes.isEmpty() ? null : owes[0].Id;

        List<Messaging.SingleEmailMessage> mails = new List<Messaging.SingleEmailMessage>();

        for (Opportunity opp : outcomes) {
            Contact c = contacts.get(opp.Attendee__c);
            Product2 prod = products.get(opp.Event_Product__c);

            if (c == null || String.isBlank(c.Email) || prod == null) {
                continue;
            }

            String greeting = String.isBlank(c.FirstName) ? 'there' : c.FirstName;
            String eventDate = prod.Start_DateTime__c != null
                ? prod.Start_DateTime__c.format('MMMM dd, yyyy hh:mm a', 'Asia/Kolkata') + ' IST'
                : 'TBC';
            String ref = String.isNotBlank(opp.Booking_Reference__c)
                ? opp.Booking_Reference__c
                : String.valueOf(opp.Id);

            String subject;
            String body;

            if (opp.StageName == 'Approved') {
                subject = 'You\'re in! VIP access approved \u2728';
                body =
                    'Hi ' + greeting + ',\n\n' +
                    'Even though ' + prod.Name + ' was fully booked, our Event Coordinator has personally approved your special request.\n\n' +
                    '\uD83D\uDCC5 Date and Time: ' + eventDate + '\n' +
                    '\uD83C\uDF9F\uFE0F VIP Reference: ' + ref + '\n\n' +
                    'Please show this email at the VIP desk.\n\n' +
                    'See you there!\n\n' +
                    'Warm regards,\n' +
                    'The Events Team';
            } else {
                subject = 'An update on your event request';
                body =
                    'Hi ' + greeting + ',\n\n' +
                    'Thank you for your interest in ' + prod.Name + '.\n\n' +
                    'Unfortunately, we are unable to accommodate your special registration request at this time.\n\n' +
                    'Event: ' + prod.Name + '\n' +
                    'Registration Reference: ' + ref + '\n' +
                    'Registration Status: Rejected\n\n' +
                    'New events open regularly, and we would love to welcome you to one of our upcoming events.\n\n' +
                    'Thank you for your understanding.\n\n' +
                    'With appreciation,\n' +
                    'The Events Team';
            }

            Messaging.SingleEmailMessage mail = new Messaging.SingleEmailMessage();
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


    private static void addDelta(
        Map<Id, Integer> seatDelta,
        Id productId,
        Integer change
    ) {
        Integer existingChange = seatDelta.containsKey(productId)
            ? seatDelta.get(productId)
            : 0;
        Integer netChange = existingChange + change;
        if (netChange == 0) {
            seatDelta.remove(productId);
        } else {
            seatDelta.put(productId, netChange);
        }
    }
}
