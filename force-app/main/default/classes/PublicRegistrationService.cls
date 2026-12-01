public without sharing class PublicRegistrationService {

    private static final String CONFIRMED_STAGE = 'Confirmed';
    private static final String PENDING_STAGE = 'Pending Approval';
    private static final String APPROVED_STAGE = 'Approved';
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
    private static final Set<String> ACTIVE_BOOKING_STAGES = new Set<String>{
        CONFIRMED_STAGE,
        PENDING_STAGE,
        APPROVED_STAGE
    };


    // ==========================================
    // 0. RECORD TYPE & PRICEBOOK HELPERS
    // ==========================================

    public static Id getEventProductRecordTypeId() {
        Map<String, Schema.RecordTypeInfo> infos =
            Schema.SObjectType.Product2.getRecordTypeInfosByDeveloperName();
        return infos.containsKey('Event') ? infos.get('Event').getRecordTypeId() : null;
    }

    public static Id getEventRegistrationRecordTypeId() {
        Map<String, Schema.RecordTypeInfo> infos =
            Schema.SObjectType.Opportunity.getRecordTypeInfosByDeveloperName();
        return infos.containsKey('Event_Registration')
            ? infos.get('Event_Registration').getRecordTypeId()
            : null;
    }

    public static PricebookEntry ensureStandardPricebookEntry(Id productId) {
        Id stdPbId = getStandardPricebookIdSafe();
        if (stdPbId == null) {
            return null;
        }

        List<PricebookEntry> entries = [
            SELECT Id, Pricebook2Id, UnitPrice
            FROM PricebookEntry
            WHERE Product2Id = :productId
              AND Pricebook2Id = :stdPbId
              AND IsActive = TRUE
            WITH SYSTEM_MODE
            LIMIT 1
        ];
        if (!entries.isEmpty()) {
            return entries[0];
        }

        PricebookEntry pbe = new PricebookEntry(
            Pricebook2Id = stdPbId,
            Product2Id = productId,
            UnitPrice = 0,
            IsActive = true
        );
        insert as system pbe;
        return pbe;
    }

    private static Id getStandardPricebookIdSafe() {
        if (Test.isRunningTest()) {
            return Test.getStandardPricebookId();
        }
        List<Pricebook2> stdPbs = [
            SELECT Id, IsActive
            FROM Pricebook2
            WHERE IsStandard = TRUE
            WITH SYSTEM_MODE
            LIMIT 1
        ];
        if (stdPbs.isEmpty()) {
            return null;
        }
        if (!stdPbs[0].IsActive) {
            stdPbs[0].IsActive = true;
            update as system stdPbs[0];
        }
        return stdPbs[0].Id;
    }


    // ==========================================
    // 1. FETCH UPCOMING EVENTS (PUBLIC)
    // ==========================================

    @AuraEnabled(cacheable=true)
    public static List<Product2> getOpenEvents() {
        Datetime startTime = System.now();
        Datetime endTime = startTime.addMonths(4);
        Id eventRtId = getEventProductRecordTypeId();

        return [
            SELECT Id,
                   Name,
                   Start_DateTime__c,
                   Remaining_Seats__c,
                   Allow_Special_Requests__c
            FROM Product2
            WHERE RecordTypeId = :eventRtId
              AND Published__c = TRUE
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

        List<Opportunity> bookedOpps = [
            SELECT Event_Product__c
            FROM Opportunity
            WHERE Attendee__c IN :contacts
              AND Event_Product__c != NULL
              AND StageName IN :ACTIVE_BOOKING_STAGES
            WITH SYSTEM_MODE
        ];

        List<Id> productIds = new List<Id>();
        for (Opportunity opp : bookedOpps) {
            productIds.add(opp.Event_Product__c);
        }
        return productIds;
    }


    // ==========================================
    // 3. PROCESS PUBLIC REGISTRATION
    // ==========================================

    public static String register(Map<String, Object> data) {
        if (UserInfo.getUserType() != 'Guest') {
            throw new AuraHandledException('Invalid registration request.');
        }

        Savepoint sp = Database.setSavepoint();

        try {
            String email = getText(data, 'email').toLowerCase();
            Id productId = Id.valueOf(getText(data, 'eventId'));
            Id eventRtId = getEventProductRecordTypeId();

            Datetime nowTime = System.now();
            Datetime endTime = nowTime.addMonths(4);

            if (!Schema.sObjectType.Product2.isAccessible()) {
                throw new AuraHandledException('This event is not available.');
            }

            List<Product2> visibleProducts = [
                SELECT Id
                FROM Product2
                WHERE Id = :productId
                  AND RecordTypeId = :eventRtId
                  AND Published__c = TRUE
                  AND Start_DateTime__c >= :nowTime
                  AND Start_DateTime__c <= :endTime
                WITH SYSTEM_MODE
                LIMIT 1
            ];

            if (visibleProducts.isEmpty()) {
                throw new AuraHandledException('This event is not available.');
            }

            List<Product2> products = [
                SELECT Id,
                       Name,
                       CreatedById,
                       RecordTypeId,
                       Published__c,
                       Start_DateTime__c,
                       Remaining_Seats__c,
                       Allow_Special_Requests__c
                FROM Product2
                WHERE Id = :productId
                WITH SYSTEM_MODE
                FOR UPDATE
            ];

            if (products.isEmpty()) {
                throw new AuraHandledException('This event is not available.');
            }

            Product2 selectedProduct = products[0];

            if (
                selectedProduct.RecordTypeId != eventRtId ||
                !selectedProduct.Published__c ||
                selectedProduct.Start_DateTime__c == null ||
                selectedProduct.Start_DateTime__c < nowTime ||
                selectedProduct.Start_DateTime__c > endTime ||
                selectedProduct.Remaining_Seats__c == null
            ) {
                throw new AuraHandledException('This event is not available.');
            }

            Id ownerId = resolveInternalOwnerId(selectedProduct.CreatedById);
            if (ownerId == null) {
                throw new AuraHandledException('Registration is currently unavailable.');
            }

            List<Contact> matchedContacts = [
                SELECT Id, AccountId
                FROM Contact
                WHERE Email = :email
                WITH SYSTEM_MODE
                LIMIT 2
            ];

            if (matchedContacts.size() > 1) {
                return 'REQUEST_RECEIVED';
            }

            Contact existingContact = matchedContacts.isEmpty() ? null : matchedContacts[0];

            if (existingContact != null) {
                List<Opportunity> existing = [
                    SELECT Id
                    FROM Opportunity
                    WHERE Event_Product__c = :productId
                      AND Attendee__c = :existingContact.Id
                      AND StageName IN :ACTIVE_BOOKING_STAGES
                    WITH SYSTEM_MODE
                    LIMIT 1
                ];
                if (!existing.isEmpty()) {
                    return 'REQUEST_RECEIVED';
                }
            }

            if (
                selectedProduct.Remaining_Seats__c <= 0 &&
                !selectedProduct.Allow_Special_Requests__c
            ) {
                return processFullEventWaitlist(
                    data,
                    existingContact,
                    selectedProduct,
                    ownerId,
                    true
                );
            }

            Contact attendee = existingContact != null
                ? existingContact
                : findOrCreateContact(data, email, ownerId);

            if (attendee == null) {
                return 'REQUEST_RECEIVED';
            }

            String bookingStage = selectedProduct.Remaining_Seats__c > 0
                ? CONFIRMED_STAGE
                : PENDING_STAGE;

            Opportunity opp = createEventBooking(
                data,
                selectedProduct,
                attendee,
                ownerId,
                bookingStage,
                true
            );

            if (bookingStage == CONFIRMED_STAGE) {
                sendConfirmationEmail(
                    opp.Id,
                    email,
                    getText(data, 'firstName'),
                    selectedProduct
                );
            }

            return 'REQUEST_RECEIVED';

        } catch (AuraHandledException ex) {
            Database.rollback(sp);
            throw ex;
        } catch (Exception ex) {
            Database.rollback(sp);
            System.debug(LoggingLevel.ERROR, ex.getTypeName() + ': ' + ex.getMessage());
            throw new AuraHandledException(
                'Registration could not be processed. Please contact the event administrator.'
            );
        }
    }


    // ==========================================
    // 4. SHARED BOOKING, EMAIL & WAITLIST HELPERS
    // ==========================================

    /**
     * Inserts the Event Registration Opportunity along with its standard
     * OpportunityLineItem (from Standard Pricebook) and OpportunityContactRole.
     */
    public static Opportunity createEventBooking(
        Map<String, Object> data,
        Product2 selectedProduct,
        Contact attendee,
        Id ownerId,
        String stageName,
        Boolean isGuest
    ) {
        PricebookEntry pbe = ensureStandardPricebookEntry(selectedProduct.Id);
        Id eventRegRtId = getEventRegistrationRecordTypeId();

        String expStr = getText(data, 'yearsOfExperience');
        Opportunity opp = new Opportunity(
            Name = ('Event Interest - ' + selectedProduct.Name).left(120),
            AccountId = attendee.AccountId,
            Attendee__c = attendee.Id,
            Event_Product__c = selectedProduct.Id,
            StageName = stageName,
            CloseDate = Date.today(),
            Submitted_Company__c = getText(data, 'company'),
            Submitted_Job_Title__c = getText(data, 'jobTitle'),
            Qualification__c = getText(data, 'qualification'),
            Years_of_Experience__c = String.isBlank(expStr) ? 0 : Decimal.valueOf(expStr)
        );
        if (eventRegRtId != null) {
            opp.RecordTypeId = eventRegRtId;
        }
        if (pbe != null) {
            opp.Pricebook2Id = pbe.Pricebook2Id;
        }
        if (ownerId != null) {
            opp.OwnerId = ownerId;
        }

        Database.insert(opp, isGuest ? AccessLevel.SYSTEM_MODE : AccessLevel.USER_MODE);

        if (pbe != null) {
            OpportunityLineItem oli = new OpportunityLineItem(
                OpportunityId = opp.Id,
                PricebookEntryId = pbe.Id,
                Quantity = 1,
                UnitPrice = pbe.UnitPrice
            );
            Database.insert(oli, AccessLevel.SYSTEM_MODE);
        }

        OpportunityContactRole ocr = new OpportunityContactRole(
            OpportunityId = opp.Id,
            ContactId = attendee.Id,
            Role = 'Attendee',
            IsPrimary = true
        );
        Database.insert(ocr, AccessLevel.SYSTEM_MODE);

        return opp;
    }


    public static void sendConfirmationEmail(
        Id opportunityId,
        String recipientEmail,
        String firstName,
        Product2 eventProduct
    ) {
        if (String.isBlank(recipientEmail) || eventProduct == null) {
            return;
        }

        try {
            String bookingRef = '';
            if (opportunityId != null) {
                List<Opportunity> savedOpps = [
                    SELECT Booking_Reference__c
                    FROM Opportunity
                    WHERE Id = :opportunityId
                    WITH SYSTEM_MODE
                    LIMIT 1
                ];
                if (!savedOpps.isEmpty() && String.isNotBlank(savedOpps[0].Booking_Reference__c)) {
                    bookingRef = savedOpps[0].Booking_Reference__c;
                }
            }
            if (String.isBlank(bookingRef)) {
                bookingRef = String.valueOf(opportunityId);
            }

            List<OrgWideEmailAddress> owes = [
                SELECT Id
                FROM OrgWideEmailAddress
                WHERE Address = 'workevoqdipak@gmail.com'
                WITH SYSTEM_MODE
                LIMIT 1
            ];

            String greeting = String.isBlank(firstName) ? 'there' : firstName;
            String eventDate = eventProduct.Start_DateTime__c != null
                ? eventProduct.Start_DateTime__c.format('MMMM dd, yyyy hh:mm a', 'Asia/Kolkata') + ' IST'
                : 'TBC';

            String body =
                'Hi ' + greeting + ',\n\n' +
                'Great news! Your seat for ' + eventProduct.Name + ' is officially confirmed.\n\n' +
                'Date and Time: ' + eventDate + '\n' +
                'Booking Reference: ' + bookingRef + '\n\n' +
                'Please show this email at the entrance for a smooth check-in.\n\n' +
                'See you there!\n\n' +
                'Warm regards,\n' +
                'The Events Team';

            Messaging.SingleEmailMessage mail = new Messaging.SingleEmailMessage();
            mail.setToAddresses(new List<String>{ recipientEmail });
            mail.setSubject('You\'re confirmed for the event! \uD83C\uDF89');
            mail.setPlainTextBody(body);

            if (!owes.isEmpty()) {
                mail.setOrgWideEmailAddressId(owes[0].Id);
            }

            Messaging.SendEmailResult[] results = Messaging.sendEmail(
                new List<Messaging.SingleEmailMessage>{ mail },
                false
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


    public static String processFullEventWaitlist(
        Map<String, Object> data,
        Contact existingContact,
        Product2 selectedProduct,
        Id ownerId,
        Boolean isGuest
    ) {
        String email = getText(data, 'email').toLowerCase();

        if (existingContact != null) {
            List<Opportunity> existingClosedOpps = [
                SELECT Id
                FROM Opportunity
                WHERE Event_Product__c = :selectedProduct.Id
                  AND Attendee__c = :existingContact.Id
                  AND StageName = :LOST_STAGE
                WITH SYSTEM_MODE
                LIMIT 1
            ];
            if (existingClosedOpps.isEmpty()) {
                createEventBooking(
                    data,
                    selectedProduct,
                    existingContact,
                    ownerId,
                    LOST_STAGE,
                    isGuest
                );
            }
            addContactsToOutreachCampaign(new Set<Id>{ existingContact.Id });
        } else {
            upsertWaitlistLead(data, email, selectedProduct, ownerId, isGuest);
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
        Product2 selectedProduct,
        Id ownerId,
        Boolean isGuest
    ) {
        String note = buildOutreachNote(
            'Waitlist event',
            selectedProduct.Name,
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
            if (isGuest && !PORTAL_FOLLOWUP_LEAD_SOURCES.contains(existingLead.LeadSource)) {
                return;
            }
            if (String.isBlank(existingLead.LeadSource)) {
                existingLead.LeadSource = WAITLIST_LEAD_SOURCE;
            }
            appendNoteIfMissing(existingLead, selectedProduct.Name, note);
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
     * first-time attendees whose VIP Opportunity was rejected (no prior Confirmed/Approved
     * history). Never rolls back VIP rejection on error.
     */
    public static void createLeadsForRejectedVIPs(List<Opportunity> rejectedOpps) {
        if (rejectedOpps == null || rejectedOpps.isEmpty()) {
            return;
        }

        try {
            Set<Id> oppIds = new Set<Id>();
            Set<Id> contactIds = new Set<Id>();
            for (Opportunity opp : rejectedOpps) {
                if (opp.Id != null) oppIds.add(opp.Id);
                if (opp.Attendee__c != null) contactIds.add(opp.Attendee__c);
            }
            if (oppIds.isEmpty() || contactIds.isEmpty()) {
                return;
            }

            Set<Id> establishedContactIds = new Set<Id>();
            for (Opportunity pastBooked : [
                SELECT Attendee__c
                FROM Opportunity
                WHERE Attendee__c IN :contactIds
                  AND Event_Product__c != NULL
                  AND StageName IN ('Confirmed', 'Approved')
                WITH SYSTEM_MODE
            ]) {
                establishedContactIds.add(pastBooked.Attendee__c);
            }

            List<Opportunity> detailedOpps = [
                SELECT Id,
                       Attendee__c,
                       Attendee__r.FirstName,
                       Attendee__r.LastName,
                       Attendee__r.Email,
                       Attendee__r.Phone,
                       Attendee__r.Title,
                       Attendee__r.Account.Name,
                       Event_Product__c,
                       Event_Product__r.Name,
                       Event_Product__r.CreatedById,
                       Submitted_Company__c,
                       Submitted_Job_Title__c,
                       Qualification__c,
                       Years_of_Experience__c
                FROM Opportunity
                WHERE Id IN :oppIds
                  AND Attendee__c != NULL
                  AND Attendee__c NOT IN :establishedContactIds
                WITH SYSTEM_MODE
            ];

            if (detailedOpps.isEmpty()) {
                return;
            }

            Set<String> emails = new Set<String>();
            Set<Id> creatorIds = new Set<Id>();
            for (Opportunity opp : detailedOpps) {
                if (String.isNotBlank(opp.Attendee__r.Email)) {
                    emails.add(opp.Attendee__r.Email.trim().toLowerCase());
                }
                if (opp.Event_Product__r != null && opp.Event_Product__r.CreatedById != null) {
                    creatorIds.add(opp.Event_Product__r.CreatedById);
                }
            }
            if (emails.isEmpty()) {
                return;
            }

            Map<Id, User> activeCreators = creatorIds.isEmpty()
                ? new Map<Id, User>()
                : new Map<Id, User>([
                      SELECT Id
                      FROM User
                      WHERE Id IN :creatorIds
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

            for (Opportunity opp : detailedOpps) {
                if (opp.Attendee__r == null || String.isBlank(opp.Attendee__r.Email)) {
                    continue;
                }
                String email = opp.Attendee__r.Email.trim().toLowerCase();
                String eventName = opp.Event_Product__r != null ? opp.Event_Product__r.Name : 'Event';
                String qualification = opp.Qualification__c;
                String experience = opp.Years_of_Experience__c != null
                    ? String.valueOf(opp.Years_of_Experience__c.stripTrailingZeros())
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

                Id creatorId = opp.Event_Product__r != null ? opp.Event_Product__r.CreatedById : null;
                Id leadOwnerId = (creatorId != null && activeCreators.containsKey(creatorId))
                    ? creatorId
                    : (fallbackOwnerId != null ? fallbackOwnerId : UserInfo.getUserId());

                String firstName = opp.Attendee__r.FirstName;
                String lastName = String.isBlank(opp.Attendee__r.LastName) ? 'Attendee' : opp.Attendee__r.LastName;
                String company = String.isNotBlank(opp.Submitted_Company__c)
                    ? opp.Submitted_Company__c
                    : (opp.Attendee__r.Account != null && String.isNotBlank(opp.Attendee__r.Account.Name))
                        ? opp.Attendee__r.Account.Name
                        : ((String.isBlank(firstName) ? '' : firstName + ' ') + lastName).trim();
                String title = String.isNotBlank(opp.Submitted_Job_Title__c)
                    ? opp.Submitted_Job_Title__c
                    : opp.Attendee__r.Title;

                leadsToInsertByEmail.put(email, new Lead(
                    OwnerId = leadOwnerId,
                    FirstName = firstName,
                    LastName = lastName,
                    Email = email,
                    Phone = opp.Attendee__r.Phone,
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
                logSaveErrors(
                    'CampaignMember insert',
                    Database.insert(toInsert, false, AccessLevel.SYSTEM_MODE)
                );
            }
        } catch (Exception ex) {
            System.debug(
                LoggingLevel.ERROR,
                'Outreach campaign sync failed: ' + ex.getMessage()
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
    // 5. FIND OR CREATE CONTACT
    // ==========================================

    private static Contact findOrCreateContact(
        Map<String, Object> data,
        String email,
        Id ownerId
    ) {
        List<Contact> contacts = [
            SELECT Id, AccountId
            FROM Contact
            WHERE Email = :email
            WITH SYSTEM_MODE
            LIMIT 2
        ];

        if (contacts.size() > 1) {
            return null;
        }

        if (!contacts.isEmpty()) {
            return contacts[0];
        }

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

        LeadStatus convertedStatus = [
            SELECT MasterLabel
            FROM LeadStatus
            WHERE IsConverted = TRUE
            WITH SYSTEM_MODE
            LIMIT 1
        ];

        Database.LeadConvert conversion = new Database.LeadConvert();
        conversion.setLeadId(candidate.Id);
        conversion.setConvertedStatus(convertedStatus.MasterLabel);
        conversion.setOwnerId(ownerId);
        conversion.setDoNotCreateOpportunity(true);
        conversion.setSendNotificationEmail(false);

        Database.LeadConvertResult result = Database.convertLead(
            conversion,
            false,
            AccessLevel.SYSTEM_MODE
        );

        if (!result.isSuccess()) {
            throw new AuraHandledException('Unable to process the attendee record.');
        }

        return [
            SELECT Id, AccountId
            FROM Contact
            WHERE Id = :result.getContactId()
            WITH SYSTEM_MODE
            LIMIT 1
        ];
    }


    private static String getText(Map<String, Object> data, String key) {
        Object value = data.get(key);
        return value == null ? '' : String.valueOf(value).trim();
    }
}
