public without sharing class PublicRegistrationService {

    private static final String OPEN_STAGE = 'Prospecting';
    private static final String WON_STAGE = 'Closed Won';
    private static final String LOST_STAGE = 'Closed Lost';
    @TestVisible
    private static final String WAITLIST_LEAD_SOURCE = 'Event Waitlist';
    @TestVisible
    private static final String VIP_REJECTED_LEAD_SOURCE = 'VIP Rejected';
    private static final Set<String> PORTAL_FOLLOWUP_LEAD_SOURCES = new Set<String>{
        WAITLIST_LEAD_SOURCE,
        VIP_REJECTED_LEAD_SOURCE
    };
    @TestVisible
    private static final String OUTREACH_CAMPAIGN_NAME = 'Future Event Outreach';
    private static final String OPEN_LEAD_STATUS = 'Open - Not Contacted';


    // ==========================================
    // 1. FETCH UPCOMING EVENTS (PUBLIC)
    // ==========================================

    @AuraEnabled(cacheable=true)
    public static List<Event__c> getOpenEvents() {

        Datetime startTime = System.now();
        Datetime endTime   = startTime.addMonths(4);

        return [
            SELECT Id,
                   Name,
                   Start_DateTime__c,
                   Remaining_Seats__c,
                   Allow_Special_Requests__c
            FROM Event__c
            WHERE Published__c = TRUE
              AND Start_DateTime__c >= :startTime
              AND Start_DateTime__c <= :endTime
            WITH SYSTEM_MODE
            ORDER BY Start_DateTime__c ASC
            LIMIT 200
        ];
    }


    // ==========================================
    // 2. CHECK EXISTING REGISTRATIONS BY EMAIL
    // ==========================================

    @AuraEnabled
    public static List<Id> getRegisteredEventIds(String email) {

        if (String.isBlank(email)) {
            return new List<Id>();
        }

        String normalizedEmail = email.trim().toLowerCase();

        // Find contacts matching this email (system mode — guest can't query)
        List<Contact> contacts = [
            SELECT Id
            FROM Contact
            WHERE Email = :normalizedEmail
            WITH SYSTEM_MODE
            LIMIT 2
        ];

        if (contacts.isEmpty()) {
            return new List<Id>();
        }

        // Return event IDs with active registrations for this contact
        List<Registration__c> regs = [
            SELECT Event__c
            FROM Registration__c
            WHERE Contact__c IN :contacts
              AND Status__c IN ('Confirmed', 'Pending Approval', 'Approved')
            WITH SYSTEM_MODE
        ];

        List<Id> eventIds = new List<Id>();
        for (Registration__c r : regs) {
            eventIds.add(r.Event__c);
        }
        return eventIds;
    }


    // ==========================================
    // 3. PROCESS PUBLIC REGISTRATION
    // ==========================================

    public static String register(Map<String, Object> data) {

        if (UserInfo.getUserType() != 'Guest') {
            throw new AuraHandledException(
                'Invalid registration request.'
            );
        }

        Savepoint sp = Database.setSavepoint();

        try {

            String email = getText(data, 'email').toLowerCase();

            Id eventId = Id.valueOf(
                getText(data, 'eventId')
            );

            Datetime nowTime = System.now();
            Datetime endTime = nowTime.addMonths(4);


            // Verify guest profile read access and published event availability.
            if (!Schema.sObjectType.Event__c.isAccessible()) {
                throw new AuraHandledException(
                    'This event is not available.'
                );
            }

            List<Event__c> visibleEvents = [
                SELECT Id
                FROM Event__c
                WHERE Id = :eventId
                  AND Published__c = TRUE
                  AND Start_DateTime__c >= :nowTime
                  AND Start_DateTime__c <= :endTime
                WITH SYSTEM_MODE
                LIMIT 1
            ];

            if (visibleEvents.isEmpty()) {
                throw new AuraHandledException(
                    'This event is not available.'
                );
            }


            // Lock the Event record.

            List<Event__c> events = [
                SELECT Id,
                       Name,
                       OwnerId,
                       Published__c,
                       Start_DateTime__c,
                       Remaining_Seats__c,
                       Allow_Special_Requests__c
                FROM Event__c
                WHERE Id = :eventId
                WITH SYSTEM_MODE
                FOR UPDATE
            ];

            if (events.isEmpty()) {
                throw new AuraHandledException(
                    'This event is not available.'
                );
            }

            Event__c selectedEvent = events[0];


            // Revalidate after obtaining the lock.

            if (
                !selectedEvent.Published__c ||
                selectedEvent.Start_DateTime__c == null ||
                selectedEvent.Start_DateTime__c < nowTime ||
                selectedEvent.Start_DateTime__c > endTime ||
                selectedEvent.Remaining_Seats__c == null
            ) {

                throw new AuraHandledException(
                    'This event is not available.'
                );
            }


            // Identify an active internal record owner capable of owning Leads/Opportunities.
            // Fall back to an active Event Organizer or System Administrator if the Event owner was deactivated.
            Id ownerId = resolveInternalOwnerId(selectedEvent.OwnerId);

            if (ownerId == null) {
                throw new AuraHandledException(
                    'Registration is currently unavailable.'
                );
            }


            // Check existing Contact and active Registration before converting any Lead.
            List<Contact> matchedContacts = [
                SELECT Id, AccountId
                FROM Contact
                WHERE Email = :email
                WITH SYSTEM_MODE
                LIMIT 2
            ];

            // Ambiguous identity requires internal review.
            if (matchedContacts.size() > 1) {
                return 'REQUEST_RECEIVED';
            }

            Contact existingContact = matchedContacts.isEmpty()
                ? null
                : matchedContacts[0];

            // Prevent duplicate active registrations.
            if (existingContact != null) {
                List<Registration__c> existing = [
                    SELECT Id
                    FROM Registration__c
                    WHERE Event__c = :eventId
                      AND Contact__c = :existingContact.Id
                      AND Status__c IN (
                          'Confirmed',
                          'Pending Approval',
                          'Approved'
                      )
                    WITH SYSTEM_MODE
                    LIMIT 1
                ];

                if (!existing.isEmpty()) {
                    return 'REQUEST_RECEIVED';
                }
            }

            // Full event without VIP option: capture new visitor as unconverted Lead,
            // or add existing Contact to the outreach Campaign + Closed Lost Opportunity.
            if (
                selectedEvent.Remaining_Seats__c <= 0 &&
                !selectedEvent.Allow_Special_Requests__c
            ) {
                return processFullEventWaitlist(
                    data,
                    existingContact,
                    selectedEvent,
                    ownerId,
                    true
                );
            }

            // Find or create the attendee.
            Contact attendee = existingContact != null
                ? existingContact
                : findOrCreateContact(data, email, ownerId);

            // Avoid revealing existing non-waitlist CRM records.
            if (attendee == null) {
                return 'REQUEST_RECEIVED';
            }

            // Determine registration outcome.
            String registrationStatus;
            String opportunityStage;

            if (selectedEvent.Remaining_Seats__c > 0) {
                registrationStatus = 'Confirmed';
                opportunityStage = WON_STAGE;
            } else {
                registrationStatus = 'Pending Approval';
                opportunityStage = OPEN_STAGE;
            }

            // Capture the event interest.
            Opportunity opportunity = buildOpportunity(
                data,
                selectedEvent,
                attendee,
                ownerId,
                opportunityStage
            );

            insert as system opportunity;

            // Create an eligible registration.
            Registration__c registration = new Registration__c(
                Event__c = selectedEvent.Id,
                Contact__c = attendee.Id,
                Opportunity__c = opportunity.Id,
                Status__c = registrationStatus
            );

            insert as system registration;

            // Send confirmation email directly from Apex for Confirmed registrations.
            if (registrationStatus == 'Confirmed') {
                sendConfirmationEmail(
                    registration.Id,
                    email,
                    getText(data, 'firstName'),
                    selectedEvent
                );
            }

            return 'REQUEST_RECEIVED';

        } catch (AuraHandledException ex) {

            Database.rollback(sp);
            throw ex;

        } catch (Exception ex) {

            Database.rollback(sp);

            System.debug(
                LoggingLevel.ERROR,
                ex.getTypeName()
            );

            throw new AuraHandledException(
                'Registration could not be processed. ' +
                'Please contact the event administrator.'
            );
        }
    }


    // ==========================================
    // 3. SHARED CONFIRMATION EMAIL & OWNER HELPERS
    // ==========================================

    /**
     * Sends a confirmation email for a newly Confirmed registration.
     * Shared by both PublicRegistrationService (Guest) and EventController (Internal).
     */
    public static void sendConfirmationEmail(
        Id registrationId,
        String recipientEmail,
        String firstName,
        Event__c ev
    ) {
        if (String.isBlank(recipientEmail) || ev == null) {
            return;
        }

        try {
            // Query AutoNumber Name after insert so Booking Reference is populated.
            String bookingRef = '';
            if (registrationId != null) {
                List<Registration__c> savedRegs = [
                    SELECT Name
                    FROM Registration__c
                    WHERE Id = :registrationId
                    WITH SYSTEM_MODE
                    LIMIT 1
                ];
                if (!savedRegs.isEmpty() && String.isNotBlank(savedRegs[0].Name)) {
                    bookingRef = savedRegs[0].Name;
                }
            }
            if (String.isBlank(bookingRef)) {
                bookingRef = String.valueOf(registrationId);
            }

            List<OrgWideEmailAddress> owes = [
                SELECT Id
                FROM OrgWideEmailAddress
                WHERE Address = 'workevoqdipak@gmail.com'
                WITH SYSTEM_MODE
                LIMIT 1
            ];

            String greeting = String.isBlank(firstName) ? 'there' : firstName;

            String eventDate = ev.Start_DateTime__c != null
                ? ev.Start_DateTime__c.format('MMMM dd, yyyy hh:mm a', 'Asia/Kolkata') + ' IST'
                : 'TBC';

            String body =
                'Hi ' + greeting + ',\n\n' +
                'Great news! Your seat for ' + ev.Name + ' is officially confirmed.\n\n' +
                'Date and Time: ' + eventDate + '\n' +
                'Booking Reference: ' + bookingRef + '\n\n' +
                'Please show this email at the entrance for a smooth check-in.\n\n' +
                'See you there!\n\n' +
                'Warm regards,\n' +
                'The Events Team';

            Messaging.SingleEmailMessage mail =
                new Messaging.SingleEmailMessage();

            mail.setToAddresses(new List<String>{ recipientEmail });
            mail.setSubject('You\'re confirmed for the event! \uD83C\uDF89');
            mail.setPlainTextBody(body);

            if (!owes.isEmpty()) {
                mail.setOrgWideEmailAddressId(owes[0].Id);
            }

            Messaging.SendEmailResult[] results = Messaging.sendEmail(
                new List<Messaging.SingleEmailMessage>{ mail },
                false   // allOrNothing = false: don't throw on delivery failure
            );

            for (Messaging.SendEmailResult res : results) {
                if (!res.isSuccess()) {
                    for (Messaging.SendEmailError err : res.getErrors()) {
                        System.debug(
                            LoggingLevel.ERROR,
                            'Confirmation email error: ' + err.getMessage()
                        );
                    }
                }
            }

        } catch (Exception ex) {
            // Email failure must never roll back the registration.
            System.debug(
                LoggingLevel.ERROR,
                'Confirmation email failed: ' + ex.getMessage()
            );
        }
    }


    @TestVisible
    private static Id resolveInternalOwnerId(Id preferredOwnerId) {
        if (preferredOwnerId != null) {
            List<User> preferred = [
                SELECT Id
                FROM User
                WHERE Id = :preferredOwnerId
                  AND IsActive = TRUE
                  AND UserType = 'Standard'
                  AND Profile.UserLicense.Name = 'Salesforce'
                WITH SYSTEM_MODE
                LIMIT 1
            ];
            if (!preferred.isEmpty()) {
                return preferred[0].Id;
            }
        }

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


    /**
     * Builds an Event Interest Opportunity consistently for both guest and internal registrations.
     */
    public static Opportunity buildOpportunity(
        Map<String, Object> data,
        Event__c selectedEvent,
        Contact attendee,
        Id ownerId,
        String stageName
    ) {
        String expStr = getText(data, 'yearsOfExperience');
        Opportunity opp = new Opportunity(
            Name = ('Event Interest - ' + selectedEvent.Name).left(120),
            AccountId = attendee.AccountId,
            Event__c = selectedEvent.Id,
            Attendee__c = attendee.Id,
            StageName = stageName,
            CloseDate = Date.today(),
            Submitted_Company__c = getText(data, 'company'),
            Submitted_Job_Title__c = getText(data, 'jobTitle'),
            Qualification__c = getText(data, 'qualification'),
            Years_of_Experience__c = String.isBlank(expStr) ? 0 : Decimal.valueOf(expStr)
        );
        if (ownerId != null) {
            opp.OwnerId = ownerId;
        }
        return opp;
    }


    /**
     * Hybrid waitlist handler when an event is full and VIP requests are disabled:
     * - New visitors become/update an unconverted Lead (LeadSource = 'Event Waitlist').
     * - Existing Contacts record a Closed Lost Opportunity (once per Event) and join the outreach Campaign.
     */
    public static String processFullEventWaitlist(
        Map<String, Object> data,
        Contact existingContact,
        Event__c selectedEvent,
        Id ownerId,
        Boolean isGuest
    ) {
        String email = getText(data, 'email').toLowerCase();

        if (existingContact != null) {
            List<Opportunity> existingClosedOpps = [
                SELECT Id
                FROM Opportunity
                WHERE Event__c = :selectedEvent.Id
                  AND Attendee__c = :existingContact.Id
                  AND StageName = :LOST_STAGE
                WITH SYSTEM_MODE
                LIMIT 1
            ];
            if (existingClosedOpps.isEmpty()) {
                Opportunity opp = buildOpportunity(
                    data,
                    selectedEvent,
                    existingContact,
                    ownerId,
                    LOST_STAGE
                );
                Database.insert(
                    opp,
                    isGuest ? AccessLevel.SYSTEM_MODE : AccessLevel.USER_MODE
                );
            }
            addContactsToOutreachCampaign(new Set<Id>{ existingContact.Id });
        } else {
            upsertWaitlistLead(data, email, selectedEvent, ownerId, isGuest);
        }

        return isGuest ? 'REQUEST_RECEIVED' : 'WAITLIST_ADDED';
    }


    private static String buildOutreachNote(
        String prefix,
        String eventName,
        String qualification,
        String yearsOfExperience
    ) {
        String note = prefix + ': ' + eventName;
        if (String.isNotBlank(qualification)) {
            note += ' | Qualification: ' + qualification;
        }
        if (String.isNotBlank(yearsOfExperience)) {
            note += ' | Experience: ' + yearsOfExperience + ' yrs';
        }
        return note;
    }


    private static void appendNoteIfMissing(
        Lead target,
        String eventName,
        String note
    ) {
        if (String.isBlank(target.Description)) {
            target.Description = note;
        } else if (String.isBlank(eventName) || !target.Description.contains(eventName)) {
            target.Description = (target.Description + '\n' + note).left(32000);
        }
    }


    private static void upsertWaitlistLead(
        Map<String, Object> data,
        String email,
        Event__c selectedEvent,
        Id ownerId,
        Boolean isGuest
    ) {
        String note = buildOutreachNote(
            'Waitlist event',
            selectedEvent.Name,
            getText(data, 'qualification'),
            getText(data, 'yearsOfExperience')
        );

        List<Lead> existingLeads = [
            SELECT Id, LeadSource, Description
            FROM Lead
            WHERE Email = :email
              AND IsConverted = FALSE
            WITH SYSTEM_MODE
            LIMIT 1
        ];

        if (!existingLeads.isEmpty()) {
            Lead existingLead = existingLeads[0];
            // Protect pre-existing external Leads from anonymous guest overwrites.
            if (isGuest && !PORTAL_FOLLOWUP_LEAD_SOURCES.contains(existingLead.LeadSource)) {
                return;
            }
            if (String.isBlank(existingLead.LeadSource)) {
                existingLead.LeadSource = WAITLIST_LEAD_SOURCE;
            }
            appendNoteIfMissing(existingLead, selectedEvent.Name, note);
            Database.update(
                existingLead,
                isGuest ? AccessLevel.SYSTEM_MODE : AccessLevel.USER_MODE
            );
            return;
        }

        String firstName = getText(data, 'firstName');
        String lastName = getText(data, 'lastName');
        String company = getText(data, 'company');

        Lead waitlistLead = new Lead(
            OwnerId = ownerId != null ? ownerId : UserInfo.getUserId(),
            FirstName = firstName,
            LastName = lastName,
            Email = email,
            Phone = getText(data, 'phone'),
            Company = String.isBlank(company) ? (firstName + ' ' + lastName) : company,
            Title = getText(data, 'jobTitle'),
            LeadSource = WAITLIST_LEAD_SOURCE,
            Status = OPEN_LEAD_STATUS,
            Description = note
        );
        Database.insert(
            waitlistLead,
            isGuest ? AccessLevel.SYSTEM_MODE : AccessLevel.USER_MODE
        );
    }


    /**
     * Option 1 (Hybrid): Creates or updates unconverted 'VIP Rejected' Leads for
     * first-time attendees whose VIP request was rejected (no prior Confirmed/Approved
     * history). Never rolls back VIP rejection on error.
     */
    public static void createLeadsForRejectedVIPs(List<Registration__c> rejectedRegs) {
        if (rejectedRegs == null || rejectedRegs.isEmpty()) {
            return;
        }

        try {
            Set<Id> regIds = new Set<Id>();
            Set<Id> contactIds = new Set<Id>();
            for (Registration__c reg : rejectedRegs) {
                if (reg.Id != null) {
                    regIds.add(reg.Id);
                }
                if (reg.Contact__c != null) {
                    contactIds.add(reg.Contact__c);
                }
            }
            if (regIds.isEmpty() || contactIds.isEmpty()) {
                return;
            }

            // Exclude established attendees who already have Confirmed/Approved registrations.
            Set<Id> establishedContactIds = new Set<Id>();
            for (Registration__c activeOrPast : [
                SELECT Contact__c
                FROM Registration__c
                WHERE Contact__c IN :contactIds
                  AND Status__c IN ('Confirmed', 'Approved')
                WITH SYSTEM_MODE
            ]) {
                establishedContactIds.add(activeOrPast.Contact__c);
            }

            List<Registration__c> detailedRegs = [
                SELECT Id,
                       Contact__c,
                       Contact__r.FirstName,
                       Contact__r.LastName,
                       Contact__r.Email,
                       Contact__r.Phone,
                       Contact__r.Title,
                       Contact__r.Account.Name,
                       Event__c,
                       Event__r.Name,
                       Event__r.OwnerId,
                       Opportunity__c,
                       Opportunity__r.Submitted_Company__c,
                       Opportunity__r.Submitted_Job_Title__c,
                       Opportunity__r.Qualification__c,
                       Opportunity__r.Years_of_Experience__c
                FROM Registration__c
                WHERE Id IN :regIds
                  AND Contact__c != NULL
                  AND Contact__c NOT IN :establishedContactIds
                WITH SYSTEM_MODE
            ];

            if (detailedRegs.isEmpty()) {
                return;
            }

            Set<String> emails = new Set<String>();
            Set<Id> eventOwnerIds = new Set<Id>();
            for (Registration__c reg : detailedRegs) {
                if (String.isNotBlank(reg.Contact__r.Email)) {
                    emails.add(reg.Contact__r.Email.trim().toLowerCase());
                }
                if (reg.Event__r != null && reg.Event__r.OwnerId != null) {
                    eventOwnerIds.add(reg.Event__r.OwnerId);
                }
            }
            if (emails.isEmpty()) {
                return;
            }

            Map<Id, User> activeEventOwners = eventOwnerIds.isEmpty()
                ? new Map<Id, User>()
                : new Map<Id, User>([
                      SELECT Id
                      FROM User
                      WHERE Id IN :eventOwnerIds
                        AND IsActive = TRUE
                        AND UserType = 'Standard'
                        AND Profile.UserLicense.Name = 'Salesforce'
                      WITH SYSTEM_MODE
                  ]);

            Id fallbackOwnerId = resolveInternalOwnerId(null);

            Map<String, Lead> openLeadsByEmail = new Map<String, Lead>();
            for (Lead l : [
                SELECT Id, Email, LeadSource, Description
                FROM Lead
                WHERE Email IN :emails
                  AND IsConverted = FALSE
                WITH SYSTEM_MODE
            ]) {
                if (String.isNotBlank(l.Email)) {
                    openLeadsByEmail.put(l.Email.trim().toLowerCase(), l);
                }
            }

            Map<String, Lead> leadsToInsertByEmail = new Map<String, Lead>();
            Map<Id, Lead> leadsToUpdateById = new Map<Id, Lead>();

            for (Registration__c reg : detailedRegs) {
                if (reg.Contact__r == null || String.isBlank(reg.Contact__r.Email)) {
                    continue;
                }
                String email = reg.Contact__r.Email.trim().toLowerCase();
                String eventName = reg.Event__r != null ? reg.Event__r.Name : 'Event';
                String qualification = reg.Opportunity__r != null ? reg.Opportunity__r.Qualification__c : '';
                String experience = (reg.Opportunity__r != null && reg.Opportunity__r.Years_of_Experience__c != null)
                    ? String.valueOf(reg.Opportunity__r.Years_of_Experience__c.stripTrailingZeros())
                    : '';
                String note = buildOutreachNote('VIP request rejected', eventName, qualification, experience);

                if (openLeadsByEmail.containsKey(email)) {
                    Lead existing = openLeadsByEmail.get(email);
                    if (PORTAL_FOLLOWUP_LEAD_SOURCES.contains(existing.LeadSource) || String.isBlank(existing.LeadSource)) {
                        if (String.isBlank(existing.LeadSource)) {
                            existing.LeadSource = VIP_REJECTED_LEAD_SOURCE;
                        }
                        appendNoteIfMissing(existing, eventName, note);
                        leadsToUpdateById.put(existing.Id, existing);
                    }
                    continue;
                }

                if (leadsToInsertByEmail.containsKey(email)) {
                    appendNoteIfMissing(leadsToInsertByEmail.get(email), eventName, note);
                    continue;
                }

                Id evOwnerId = reg.Event__r != null ? reg.Event__r.OwnerId : null;
                Id leadOwnerId = (evOwnerId != null && activeEventOwners.containsKey(evOwnerId))
                    ? evOwnerId
                    : (fallbackOwnerId != null ? fallbackOwnerId : UserInfo.getUserId());

                String firstName = reg.Contact__r.FirstName;
                String lastName = String.isBlank(reg.Contact__r.LastName) ? 'Attendee' : reg.Contact__r.LastName;
                String company = (reg.Opportunity__r != null && String.isNotBlank(reg.Opportunity__r.Submitted_Company__c))
                    ? reg.Opportunity__r.Submitted_Company__c
                    : (reg.Contact__r.Account != null && String.isNotBlank(reg.Contact__r.Account.Name))
                        ? reg.Contact__r.Account.Name
                        : ((String.isBlank(firstName) ? '' : firstName + ' ') + lastName).trim();
                String title = (reg.Opportunity__r != null && String.isNotBlank(reg.Opportunity__r.Submitted_Job_Title__c))
                    ? reg.Opportunity__r.Submitted_Job_Title__c
                    : reg.Contact__r.Title;

                leadsToInsertByEmail.put(email, new Lead(
                    OwnerId = leadOwnerId,
                    FirstName = firstName,
                    LastName = lastName,
                    Email = email,
                    Phone = reg.Contact__r.Phone,
                    Company = company.left(255),
                    Title = String.isBlank(title) ? null : title.left(128),
                    LeadSource = VIP_REJECTED_LEAD_SOURCE,
                    Status = OPEN_LEAD_STATUS,
                    Description = note
                ));
            }

            if (!leadsToInsertByEmail.isEmpty()) {
                logSaveErrors(
                    'Rejected VIP Lead insert',
                    Database.insert(leadsToInsertByEmail.values(), false, AccessLevel.SYSTEM_MODE)
                );
            }
            if (!leadsToUpdateById.isEmpty()) {
                logSaveErrors(
                    'Rejected VIP Lead update',
                    Database.update(leadsToUpdateById.values(), false, AccessLevel.SYSTEM_MODE)
                );
            }
        } catch (Exception ex) {
            System.debug(
                LoggingLevel.ERROR,
                'Rejected VIP Lead creation failed: ' + ex.getMessage()
            );
        }
    }


    /**
     * Automatically converts any open portal follow-up Leads ('Event Waitlist' or
     * 'VIP Rejected') into the attendee's Contact when a future registration is
     * Confirmed or Approved, preventing stale outreach.
     */
    public static void closePortalFollowUpLeads(Set<Id> contactIds) {
        if (contactIds == null || contactIds.isEmpty()) {
            return;
        }

        try {
            Map<String, Contact> contactsByEmail = new Map<String, Contact>();
            for (Contact c : [
                SELECT Id, AccountId, Email
                FROM Contact
                WHERE Id IN :contactIds
                  AND Email != NULL
                WITH SYSTEM_MODE
            ]) {
                contactsByEmail.put(c.Email.trim().toLowerCase(), c);
            }
            if (contactsByEmail.isEmpty()) {
                return;
            }

            List<Lead> openPortalLeads = [
                SELECT Id, Email
                FROM Lead
                WHERE Email IN :contactsByEmail.keySet()
                  AND IsConverted = FALSE
                  AND LeadSource IN :PORTAL_FOLLOWUP_LEAD_SOURCES
                WITH SYSTEM_MODE
            ];
            if (openPortalLeads.isEmpty()) {
                return;
            }

            LeadStatus convertedStatus = [
                SELECT MasterLabel
                FROM LeadStatus
                WHERE IsConverted = TRUE
                WITH SYSTEM_MODE
                LIMIT 1
            ];

            List<Database.LeadConvert> conversions = new List<Database.LeadConvert>();
            for (Lead openLead : openPortalLeads) {
                if (String.isBlank(openLead.Email)) {
                    continue;
                }
                Contact targetContact = contactsByEmail.get(openLead.Email.trim().toLowerCase());
                if (targetContact == null) {
                    continue;
                }

                Database.LeadConvert lc = new Database.LeadConvert();
                lc.setLeadId(openLead.Id);
                if (targetContact.AccountId != null) {
                    lc.setAccountId(targetContact.AccountId);
                    lc.setContactId(targetContact.Id);
                }
                lc.setConvertedStatus(convertedStatus.MasterLabel);
                lc.setDoNotCreateOpportunity(true);
                lc.setSendNotificationEmail(false);
                conversions.add(lc);
            }

            if (!conversions.isEmpty()) {
                List<Database.LeadConvertResult> results = Database.convertLead(
                    conversions,
                    false,
                    AccessLevel.SYSTEM_MODE
                );
                for (Database.LeadConvertResult lcr : results) {
                    if (!lcr.isSuccess()) {
                        for (Database.Error err : lcr.getErrors()) {
                            System.debug(
                                LoggingLevel.ERROR,
                                'Follow-up Lead auto-close error: ' + err.getMessage()
                            );
                        }
                    }
                }
            }
        } catch (Exception ex) {
            System.debug(
                LoggingLevel.ERROR,
                'Follow-up Lead auto-close failed: ' + ex.getMessage()
            );
        }
    }


    private static void logSaveErrors(String context, Database.SaveResult[] results) {
        for (Database.SaveResult sr : results) {
            if (!sr.isSuccess()) {
                for (Database.Error err : sr.getErrors()) {
                    System.debug(
                        LoggingLevel.ERROR,
                        context + ' error: ' + err.getMessage()
                    );
                }
            }
        }
    }


    /**
     * Adds Contact IDs idempotently to the active 'Future Event Outreach' Campaign.
     * Failures are logged and never roll back registrations or VIP rejections.
     */
    public static void addContactsToOutreachCampaign(Set<Id> contactIds) {
        if (contactIds == null || contactIds.isEmpty()) {
            return;
        }

        try {
            List<Campaign> campaigns = [
                SELECT Id
                FROM Campaign
                WHERE Name = :OUTREACH_CAMPAIGN_NAME
                  AND IsActive = TRUE
                WITH SYSTEM_MODE
                LIMIT 1
            ];

            Id campaignId;
            if (!campaigns.isEmpty()) {
                campaignId = campaigns[0].Id;
            } else {
                List<Campaign> inactiveMatches = [
                    SELECT Id, IsActive
                    FROM Campaign
                    WHERE Name = :OUTREACH_CAMPAIGN_NAME
                    WITH SYSTEM_MODE
                    LIMIT 1
                ];
                if (!inactiveMatches.isEmpty()) {
                    campaignId = inactiveMatches[0].Id;
                } else {
                    Campaign outreach = new Campaign(
                        Name = OUTREACH_CAMPAIGN_NAME,
                        IsActive = true,
                        Status = 'In Progress',
                        Type = 'Email',
                        OwnerId = resolveMarketingOwnerId()
                    );
                    Database.insert(outreach, AccessLevel.SYSTEM_MODE);
                    campaignId = outreach.Id;
                }
            }

            Set<Id> alreadyMembers = new Set<Id>();
            for (CampaignMember cm : [
                SELECT ContactId
                FROM CampaignMember
                WHERE CampaignId = :campaignId
                  AND ContactId IN :contactIds
                WITH SYSTEM_MODE
            ]) {
                alreadyMembers.add(cm.ContactId);
            }

            List<CampaignMember> toInsert = new List<CampaignMember>();
            for (Id cId : contactIds) {
                if (cId != null && !alreadyMembers.contains(cId)) {
                    toInsert.add(new CampaignMember(
                        CampaignId = campaignId,
                        ContactId = cId
                    ));
                }
            }

            if (!toInsert.isEmpty()) {
                Database.SaveResult[] results = Database.insert(
                    toInsert,
                    false,
                    AccessLevel.SYSTEM_MODE
                );
                for (Database.SaveResult sr : results) {
                    if (!sr.isSuccess()) {
                        for (Database.Error err : sr.getErrors()) {
                            System.debug(
                                LoggingLevel.ERROR,
                                'CampaignMember insert error: ' + err.getMessage()
                            );
                        }
                    }
                }
            }
        } catch (Exception ex) {
            System.debug(
                LoggingLevel.ERROR,
                'Outreach campaign sync failed: ' + ex.getMessage()
            );
        }
    }


    private static Id resolveMarketingOwnerId() {
        List<User> organizers = [
            SELECT Id
            FROM User
            WHERE IsActive = TRUE
              AND UserType = 'Standard'
              AND UserPermissionsMarketingUser = TRUE
              AND Profile.Name = 'Event_Organizer'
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
              AND UserPermissionsMarketingUser = TRUE
              AND Profile.Name = 'System Administrator'
            WITH SYSTEM_MODE
            LIMIT 1
        ];
        if (!admins.isEmpty()) {
            return admins[0].Id;
        }

        return resolveInternalOwnerId(null);
    }


    // ==========================================
    // 4. FIND OR CREATE CONTACT
    // ==========================================

    private static Contact findOrCreateContact(
        Map<String, Object> data,
        String email,
        Id ownerId
    ) {

        // Search for an existing Contact.

        List<Contact> contacts = [
            SELECT Id, AccountId
            FROM Contact
            WHERE Email = :email
            WITH SYSTEM_MODE
            LIMIT 2
        ];

        // Ambiguous identity requires internal review.
        if (contacts.size() > 1) {
            return null;
        }

        if (!contacts.isEmpty()) {

            // Never overwrite an existing Contact
            // using unverified public information.

            return contacts[0];
        }


        // Reuse portal waitlist Leads on future registrations, while preventing
        // anonymous visitors from converting external pre-existing Leads.

        List<Lead> existingLeads = [
            SELECT Id, LeadSource
            FROM Lead
            WHERE Email = :email
              AND IsConverted = FALSE
            WITH SYSTEM_MODE
            LIMIT 1
        ];

        Lead candidate;

        if (!existingLeads.isEmpty()) {
            if (!PORTAL_FOLLOWUP_LEAD_SOURCES.contains(existingLeads[0].LeadSource)) {
                return null;
            }
            candidate = existingLeads[0];
        } else {
            // Create a new Lead.
            candidate = new Lead(

                OwnerId = ownerId,

                FirstName = getText(data, 'firstName'),

                LastName = getText(data, 'lastName'),

                Email = email,

                Phone = getText(data, 'phone'),

                Company = String.isBlank(getText(data, 'company'))
                            ? getText(data, 'firstName') + ' ' + getText(data, 'lastName')
                            : getText(data, 'company'),

                Title = getText(data, 'jobTitle')
            );

            insert as system candidate;
        }


        // Find an available converted Lead status.

        LeadStatus convertedStatus = [
            SELECT MasterLabel
            FROM LeadStatus
            WHERE IsConverted = TRUE
            WITH SYSTEM_MODE
            LIMIT 1
        ];


        // Configure Lead conversion.

        Database.LeadConvert conversion =
            new Database.LeadConvert();

        conversion.setLeadId(candidate.Id);

        conversion.setConvertedStatus(
            convertedStatus.MasterLabel
        );

        conversion.setOwnerId(ownerId);

        conversion.setDoNotCreateOpportunity(true);

        conversion.setSendNotificationEmail(false);


        // Convert Lead to Account and Contact.

        Database.LeadConvertResult result =
            Database.convertLead(
                conversion,
                false,
                AccessLevel.SYSTEM_MODE
            );

        if (!result.isSuccess()) {

            throw new AuraHandledException(
                'Unable to process the attendee record.'
            );
        }


        return [
            SELECT Id, AccountId
            FROM Contact
            WHERE Id = :result.getContactId()
            WITH SYSTEM_MODE
            LIMIT 1
        ];
    }


    // ==========================================
    // 3. HELPER METHOD
    // ==========================================

    private static String getText(
        Map<String, Object> data,
        String key
    ) {

        Object value = data.get(key);

        return value == null
            ? ''
            : String.valueOf(value).trim();
    }
}