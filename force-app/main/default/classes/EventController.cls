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
                   Allow_Special_Requests__c,
                   Ticket_Price__c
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
    // 1B. GET PAYMENT STATUS
    // ==========================================

    @AuraEnabled
    public static Map<String, Object> getPaymentStatus(String paymentLinkId) {
        if (String.isBlank(paymentLinkId)) {
            throw new AuraHandledException('Payment link ID is required.');
        }

        try {
            List<Payment__c> payments = [
                SELECT Id, Status__c, Lead__c, Opportunity__c, Payment_URL__c,
                       Lead__r.Email, Opportunity__r.StageName
                FROM Payment__c
                WHERE Razorpay_Payment_Link_Id__c = :paymentLinkId
                WITH USER_MODE
                LIMIT 1
            ];

            Map<String, Object> result = new Map<String, Object>();

            if (payments.isEmpty()) {
                result.put('status', 'NOT_FOUND');
                result.put('message', 'Payment record not found');
                return result;
            }

            Payment__c payment = payments[0];

            if (payment.Status__c == 'Paid' && payment.Opportunity__c != null) {
                result.put('status', 'CONFIRMED');
                result.put('message', 'Payment successful - Registration confirmed');
            } else if (payment.Status__c == 'Refunded' || payment.Status__c == 'Refund Required') {
                result.put('status', 'REFUNDED');
                result.put('message', 'Event sold out - Refund initiated');
            } else if (payment.Status__c == 'Expired') {
                result.put('status', 'EXPIRED');
                result.put('message', 'Payment link has expired');
            } else if (payment.Status__c == 'Failed') {
                result.put('status', 'FAILED');
                result.put('message', 'Payment failed - Please try again');
            } else {
                result.put('status', 'PENDING');
                result.put('message', 'Payment is being processed');
                result.put('paymentUrl', payment.Payment_URL__c);
            }

            return result;

        } catch (Exception ex) {
            throw new AuraHandledException('Unable to retrieve payment status: ' + ex.getMessage());
        }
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
                       Allow_Special_Requests__c,
                       Ticket_Price__c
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

            List<Opportunity> existing = [
                SELECT Id
                FROM Opportunity
                WHERE Attendee__r.Email = :email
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

            // Check if this is a PAID event (internal users bypass payment for now - can be changed)
            Boolean isPaidEvent = selectedProduct.Ticket_Price__c != null && 
                                  selectedProduct.Ticket_Price__c > 0;

            // For internal users on paid events, we can either:
            // Option 1: Skip payment (admin override)
            // Option 2: Redirect to payment like guests
            // Current implementation: Option 1 - Admin can register without payment

            if (
                selectedProduct.Remaining_Seats__c <= 0 &&
                !selectedProduct.Allow_Special_Requests__c
            ) {
                return PublicRegistrationService.processFullEventWaitlist(
                    data,
                    null,
                    selectedProduct,
                    UserInfo.getUserId(),
                    false
                );
            }

            PublicRegistrationService.DuplicateWarningInfo dupInfo =
                PublicRegistrationService.buildDuplicateWarning(email);

            Contact attendee = PublicRegistrationService.createLeadAndConvert(
                data,
                email,
                selectedProduct.Id,
                UserInfo.getUserId(),
                dupInfo,
                false
            );

            String bookingStage = selectedProduct.Remaining_Seats__c > 0
                ? CONFIRMED_STAGE
                : PENDING_STAGE;

            Opportunity opp = PublicRegistrationService.createEventBooking(
                data,
                selectedProduct,
                attendee,
                null,
                bookingStage,
                false,
                dupInfo
            );

            // Set payment status for paid events (internal users marked as exempt/complimentary)
            if (isPaidEvent) {
                opp.Payment_Status__c = 'Not Required';
                update opp;
            }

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
    // 3. INPUT VALIDATION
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
