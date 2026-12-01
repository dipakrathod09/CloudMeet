public with sharing class EventController {

    private static final String OPEN_STAGE = 'Prospecting';
    private static final String WON_STAGE = 'Closed Won';
    private static final String LOST_STAGE = 'Closed Lost';

    // ==========================================
    // 1. FETCH UPCOMING EVENTS
    // ==========================================

    @AuraEnabled(cacheable=true)
    public static List<Event__c> getOpenEvents() {

        Datetime startTime = System.now();
        Datetime endTime = startTime.addMonths(4);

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
            WITH USER_MODE
            ORDER BY Start_DateTime__c DESC
            LIMIT 200
        ];
    }


    // ==========================================
    // 2. PROCESS REGISTRATION
    // ==========================================

    @AuraEnabled
    public static String registerCandidate(
        Map<String, Object> data
    ) {

        // Internal testing only.
        // Public submissions will be secured later.
        validateInput(data);

        if (UserInfo.getUserType() == 'Guest') {
            return PublicRegistrationService.register(data);
        }

        Savepoint sp = Database.setSavepoint();

        try {

            String email = getText(data, 'email')
                .toLowerCase();

            Id eventId = Id.valueOf(
                getText(data, 'eventId')
            );

            Datetime nowTime = System.now();
            Datetime endTime = nowTime.addMonths(4);

            // Lock the selected Event during processing.
            List<Event__c> events = [
                SELECT Id,
                       Name,
                       Start_DateTime__c,
                       Remaining_Seats__c,
                       Allow_Special_Requests__c
                FROM Event__c
                WHERE Id = :eventId
                  AND Published__c = TRUE
                  AND Start_DateTime__c >= :nowTime
                  AND Start_DateTime__c <= :endTime
                WITH USER_MODE
                FOR UPDATE
            ];

            if (events.isEmpty()) {
                throw new AuraHandledException(
                    'This event is no longer available.'
                );
            }

            Event__c selectedEvent = events[0];

            // Look up an existing Contact before converting any Lead.
            List<Contact> existingContacts = [
                SELECT Id, AccountId, Email
                FROM Contact
                WHERE Email = :email
                WITH USER_MODE
                LIMIT 1
            ];
            Contact existingContact = existingContacts.isEmpty()
                ? null
                : existingContacts[0];

            // Prevent repeated active bookings
            // for the same Contact and Event.
            if (existingContact != null) {
                List<Registration__c> existing = [
                    SELECT Id
                    FROM Registration__c
                    WHERE Contact__c = :existingContact.Id
                      AND Event__c = :eventId
                      AND Status__c IN (
                          'Confirmed',
                          'Pending Approval',
                          'Approved'
                      )
                    WITH USER_MODE
                    LIMIT 1
                ];

                if (!existing.isEmpty()) {
                    return 'ALREADY_REGISTERED';
                }
            }

            // Full event without VIP requests: Hybrid waitlist capture
            // (unconverted Lead for new visitors; Closed Lost Opp + Campaign for Contacts).
            if (
                selectedEvent.Remaining_Seats__c <= 0 &&
                !selectedEvent.Allow_Special_Requests__c
            ) {
                return PublicRegistrationService.processFullEventWaitlist(
                    data,
                    existingContact,
                    selectedEvent,
                    UserInfo.getUserId(),
                    false
                );
            }

            // Reuse existing Contact or convert a Lead.
            Contact attendee = existingContact != null
                ? existingContact
                : findOrCreateContact(data, email);

            String registrationStatus;
            String opportunityStage;

            // Decide the registration outcome.
            if (selectedEvent.Remaining_Seats__c > 0) {
                registrationStatus = 'Confirmed';
                opportunityStage = WON_STAGE;
            } else {
                registrationStatus = 'Pending Approval';
                opportunityStage = OPEN_STAGE;
            }

            // Capture the customer's interest.
            Opportunity opportunity = PublicRegistrationService.buildOpportunity(
                data,
                selectedEvent,
                attendee,
                null,
                opportunityStage
            );

            insert as user opportunity;

            Registration__c registration =
                new Registration__c(

                    Event__c = selectedEvent.Id,
                    Contact__c = attendee.Id,
                    Opportunity__c = opportunity.Id,
                    Status__c = registrationStatus
                );

            insert as user registration;

            // Send confirmation email via shared helper for Confirmed registrations.
            if (registrationStatus == 'Confirmed') {
                PublicRegistrationService.sendConfirmationEmail(
                    registration.Id,
                    email,
                    getText(data, 'firstName'),
                    selectedEvent
                );
            }

            // Remaining post-save automation:
            // - RegistrationTrigger / RegistrationHandler handles seat deduction,
            //   VIP approval submission, and VIP outcome emails
            // - Handle_VIP_Approval_Outcome & Registration_Seat_Engine update Opportunity stage

            return registrationStatus;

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
    // 3. FIND OR CREATE CONTACT
    // ==========================================

    private static Contact findOrCreateContact(
        Map<String, Object> data,
        String email
    ) {

        // First search for an existing Contact.
        List<Contact> contacts = [
            SELECT Id, AccountId, Email
            FROM Contact
            WHERE Email = :email
            WITH USER_MODE
            LIMIT 1
        ];

        if (!contacts.isEmpty()) {
            return contacts[0];
        }

        // Search for an existing unconverted Lead.
        List<Lead> leads = [
            SELECT Id
            FROM Lead
            WHERE Email = :email
              AND IsConverted = FALSE
            WITH USER_MODE
            LIMIT 1
        ];

        Lead candidate;

        if (!leads.isEmpty()) {

            candidate = leads[0];

        } else {

            // Create a new Lead.
            candidate = new Lead(

                FirstName = getText(data, 'firstName'),
                LastName = getText(data, 'lastName'),
                Email = email,
                Phone = getText(data, 'phone'),
                Company = String.isBlank(getText(data, 'company'))
                            ? getText(data, 'firstName') + ' ' + getText(data, 'lastName')
                            : getText(data, 'company'),
                Title = getText(data, 'jobTitle')
            );

            insert as user candidate;
        }

        // Retrieve an available converted Lead status.
        LeadStatus convertedStatus = [
            SELECT MasterLabel
            FROM LeadStatus
            WHERE IsConverted = TRUE
            WITH USER_MODE
            LIMIT 1
        ];

        // Configure Lead conversion.
        Database.LeadConvert conversion =
            new Database.LeadConvert();

        conversion.setLeadId(candidate.Id);

        conversion.setConvertedStatus(
            convertedStatus.MasterLabel
        );

        conversion.setOwnerId(UserInfo.getUserId());

        // We create our own Opportunity separately.
        conversion.setDoNotCreateOpportunity(true);

        Database.LeadConvertResult result =
            Database.convertLead(
                conversion,
                false,
                AccessLevel.USER_MODE
            );

        if (!result.isSuccess()) {

            throw new AuraHandledException(
                'Unable to create the attendee record.'
            );
        }

        return [
            SELECT Id, AccountId, Email
            FROM Contact
            WHERE Id = :result.getContactId()
            WITH USER_MODE
            LIMIT 1
        ];
    }


    // ==========================================
    // 4. INPUT VALIDATION
    // ==========================================

    private static void validateInput(
        Map<String, Object> data
    ) {

        if (data == null) {
            throw new AuraHandledException(
                'Registration details are required.'
            );
        }

        Map<String, Integer> requiredFields =
            new Map<String, Integer>{

                'firstName' => 40,
                'lastName'  => 80,
                'email'     => 80,
                'jobTitle'  => 128,
                'qualification' => 100,
                'eventId'   => 18
            };

        Map<String, Integer> optionalFields =
            new Map<String, Integer>{
                'phone'   => 40,
                'company' => 255
            };

        for (String field : requiredFields.keySet()) {

            String value = getText(data, field);

            if (
                String.isBlank(value) ||
                value.length() > requiredFields.get(field)
            ) {

                throw new AuraHandledException(
                    'Invalid or missing field: ' + field
                );
            }
        }

        for (String field : optionalFields.keySet()) {

            String value = getText(data, field);

            if (
                !String.isBlank(value) &&
                value.length() > optionalFields.get(field)
            ) {

                throw new AuraHandledException(
                    'Field too long: ' + field
                );
            }
        }

        String email = getText(data, 'email');

        if (!Pattern.matches(
            '^[^\\s@]+@[^\\s@]+\\.[^\\s@]+$',
            email
        )) {

            throw new AuraHandledException(
                'Enter a valid email address.'
            );
        }

        String yearsVal = getText(data, 'yearsOfExperience');

        if (
            String.isBlank(yearsVal) ||
            !Pattern.matches('^[0-9]{1,3}$', yearsVal) ||
            Integer.valueOf(yearsVal) > 100
        ) {

            throw new AuraHandledException(
                'Enter valid years of experience.'
            );
        }

        try {

            Id eventId = Id.valueOf(
                getText(data, 'eventId')
            );

            if (
                eventId.getSObjectType() !=
                Event__c.SObjectType
            ) {
                throw new AuraHandledException(
                    'Invalid Event.'
                );
            }

        } catch (Exception ex) {

            throw new AuraHandledException(
                'Invalid Event ID.'
            );
        }
    }


    // ==========================================
    // 5. HELPER METHOD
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