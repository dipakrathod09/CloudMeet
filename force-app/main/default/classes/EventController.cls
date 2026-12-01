public with sharing class EventController {

    private static final String CONFIRMED_STAGE = 'Confirmed';
    private static final String PENDING_STAGE = 'Pending Approval';
    private static final String APPROVED_STAGE = 'Approved';

    // ==========================================
    // 1. FETCH UPCOMING EVENTS (PRODUCT2)
    // ==========================================

    @AuraEnabled(cacheable=true)
    public static List<Product2> getOpenEvents() {
        Datetime startTime = System.now();
        Datetime endTime = startTime.addMonths(4);
        Id eventRtId = PublicRegistrationService.getEventProductRecordTypeId();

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
            WITH USER_MODE
            ORDER BY Start_DateTime__c ASC
            LIMIT 200
        ];
    }


    // ==========================================
    // 2. PROCESS REGISTRATION (OPPORTUNITY)
    // ==========================================

    @AuraEnabled
    public static String registerCandidate(Map<String, Object> data) {
        validateInput(data);

        if (UserInfo.getUserType() == 'Guest') {
            return PublicRegistrationService.register(data);
        }

        Savepoint sp = Database.setSavepoint();

        try {
            String email = getText(data, 'email').toLowerCase();
            Id productId = Id.valueOf(getText(data, 'eventId'));
            Id eventRtId = PublicRegistrationService.getEventProductRecordTypeId();

            Datetime nowTime = System.now();
            Datetime endTime = nowTime.addMonths(4);

            List<Product2> products = [
                SELECT Id,
                       Name,
                       Start_DateTime__c,
                       Remaining_Seats__c,
                       Allow_Special_Requests__c
                FROM Product2
                WHERE Id = :productId
                  AND RecordTypeId = :eventRtId
                  AND Published__c = TRUE
                  AND Start_DateTime__c >= :nowTime
                  AND Start_DateTime__c <= :endTime
                WITH USER_MODE
                FOR UPDATE
            ];

            if (products.isEmpty()) {
                throw new AuraHandledException('This event is no longer available.');
            }

            Product2 selectedProduct = products[0];

            List<Contact> existingContacts = [
                SELECT Id, AccountId, Email
                FROM Contact
                WHERE Email = :email
                WITH USER_MODE
                LIMIT 1
            ];
            Contact existingContact = existingContacts.isEmpty() ? null : existingContacts[0];

            if (existingContact != null) {
                List<Opportunity> existing = [
                    SELECT Id
                    FROM Opportunity
                    WHERE Attendee__c = :existingContact.Id
                      AND Event_Product__c = :productId
                      AND StageName IN :new Set<String>{
                          CONFIRMED_STAGE,
                          PENDING_STAGE,
                          APPROVED_STAGE
                      }
                    WITH USER_MODE
                    LIMIT 1
                ];

                if (!existing.isEmpty()) {
                    return 'ALREADY_REGISTERED';
                }
            }

            if (
                selectedProduct.Remaining_Seats__c <= 0 &&
                !selectedProduct.Allow_Special_Requests__c
            ) {
                return PublicRegistrationService.processFullEventWaitlist(
                    data,
                    existingContact,
                    selectedProduct,
                    UserInfo.getUserId(),
                    false
                );
            }

            Contact attendee = existingContact != null
                ? existingContact
                : findOrCreateContact(data, email);

            String bookingStage = selectedProduct.Remaining_Seats__c > 0
                ? CONFIRMED_STAGE
                : PENDING_STAGE;

            Opportunity opp = PublicRegistrationService.createEventBooking(
                data,
                selectedProduct,
                attendee,
                null,
                bookingStage,
                false
            );

            if (bookingStage == CONFIRMED_STAGE) {
                PublicRegistrationService.sendConfirmationEmail(
                    opp.Id,
                    email,
                    getText(data, 'firstName'),
                    selectedProduct
                );
            }

            return bookingStage;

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
    // 3. FIND OR CREATE CONTACT
    // ==========================================

    private static Contact findOrCreateContact(Map<String, Object> data, String email) {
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

        LeadStatus convertedStatus = [
            SELECT MasterLabel
            FROM LeadStatus
            WHERE IsConverted = TRUE
            WITH USER_MODE
            LIMIT 1
        ];

        Database.LeadConvert conversion = new Database.LeadConvert();
        conversion.setLeadId(candidate.Id);
        conversion.setConvertedStatus(convertedStatus.MasterLabel);
        conversion.setOwnerId(UserInfo.getUserId());
        conversion.setDoNotCreateOpportunity(true);

        Database.LeadConvertResult result = Database.convertLead(
            conversion,
            false,
            AccessLevel.USER_MODE
        );

        if (!result.isSuccess()) {
            throw new AuraHandledException('Unable to create the attendee record.');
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

    private static void validateInput(Map<String, Object> data) {
        if (data == null) {
            throw new AuraHandledException('Registration details are required.');
        }

        Map<String, Integer> requiredFields = new Map<String, Integer>{
            'firstName' => 40,
            'lastName' => 80,
            'email' => 80,
            'jobTitle' => 128,
            'qualification' => 100,
            'eventId' => 18
        };

        Map<String, Integer> optionalFields = new Map<String, Integer>{
            'phone' => 40,
            'company' => 255
        };

        for (String field : requiredFields.keySet()) {
            String value = getText(data, field);
            if (String.isBlank(value) || value.length() > requiredFields.get(field)) {
                throw new AuraHandledException('Invalid or missing field: ' + field);
            }
        }

        for (String field : optionalFields.keySet()) {
            String value = getText(data, field);
            if (!String.isBlank(value) && value.length() > optionalFields.get(field)) {
                throw new AuraHandledException('Field too long: ' + field);
            }
        }

        String email = getText(data, 'email');
        if (!Pattern.matches('^[^\\s@]+@[^\\s@]+\\.[^\\s@]+$', email)) {
            throw new AuraHandledException('Enter a valid email address.');
        }

        String yearsVal = getText(data, 'yearsOfExperience');
        if (
            String.isBlank(yearsVal) ||
            !Pattern.matches('^[0-9]{1,3}$', yearsVal) ||
            Integer.valueOf(yearsVal) > 100
        ) {
            throw new AuraHandledException('Enter valid years of experience.');
        }

        try {
            Id productId = Id.valueOf(getText(data, 'eventId'));
            if (productId.getSObjectType() != Product2.SObjectType) {
                throw new AuraHandledException('Invalid Event.');
            }
        } catch (Exception ex) {
            throw new AuraHandledException('Invalid Event ID.');
        }
    }


    private static String getText(Map<String, Object> data, String key) {
        Object value = data.get(key);
        return value == null ? '' : String.valueOf(value).trim();
    }
}
