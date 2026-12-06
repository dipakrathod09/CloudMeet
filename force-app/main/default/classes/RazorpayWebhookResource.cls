/**
 * REST Resource for handling Razorpay webhook callbacks.
 * URL: /services/apexrest/razorpay/webhook
 * 
 * Handles events:
 * - payment_link.paid: Processes successful payments and converts Lead to Opportunity
 * - payment_link.expired: Marks payment as expired
 * - payment.failed: Marks payment as failed
 */
@RestResource(urlMapping='/razorpay/webhook')
global without sharing class RazorpayWebhookResource {

    private static final String EVENT_PAID = 'payment_link.paid';
    private static final String EVENT_EXPIRED = 'payment_link.expired';
    private static final String EVENT_FAILED = 'payment.failed';
    
    global class WebhookRequest {
        global String event;
        global Map<String, Object> payload;
        global Long created_at;
    }
    
    global class WebhookResponse {
        global Boolean success;
        global String message;
        global String status;
    }


    /**
     * Handles incoming webhook POST requests from Razorpay.
     */
    @HttpPost
    global static WebhookResponse handleWebhook() {
        RestRequest req = RestContext.request;
        RestResponse res = RestContext.response;
        
        WebhookResponse response = new WebhookResponse();
        response.success = false;
        
        try {
            // Get raw body and signature (case-insensitive because Site proxies lowercase headers)
            String rawBody = req.requestBody.toString();
            String signature = null;
            for (String headerKey : req.headers.keySet()) {
                if (headerKey != null && headerKey.equalsIgnoreCase('X-Razorpay-Signature')) {
                    signature = req.headers.get(headerKey);
                    break;
                }
            }
            
            // Verify signature
            if (!RazorpayService.verifyWebhookSignature(rawBody, signature)) {
                res.statusCode = 401;
                response.message = 'Invalid signature';
                return response;
            }
            
            // Parse webhook payload (deserializeUntyped required because payload has nested Maps)
            Map<String, Object> rawWebhook = (Map<String, Object>) JSON.deserializeUntyped(rawBody);
            String eventType = rawWebhook != null ? (String) rawWebhook.get('event') : null;
            Map<String, Object> payload = rawWebhook != null
                ? (Map<String, Object>) rawWebhook.get('payload')
                : null;

            if (String.isBlank(eventType) || payload == null) {
                res.statusCode = 400;
                response.message = 'Invalid payload';
                return response;
            }

            // Route to appropriate handler
            if (eventType == EVENT_PAID) {
                return handlePaymentSuccess(payload);
            } else if (eventType == EVENT_EXPIRED) {
                return handlePaymentExpired(payload);
            } else if (eventType == EVENT_FAILED) {
                return handlePaymentFailed(payload);
            } else {
                // Unknown event type - acknowledge but don't process
                res.statusCode = 200;
                response.success = true;
                response.message = 'Event type not handled: ' + eventType;
                return response;
            }
            
        } catch (Exception ex) {
            System.debug(LoggingLevel.ERROR, 'Webhook processing error: ' + ex.getMessage());
            System.debug(LoggingLevel.ERROR, ex.getStackTraceString());
            res.statusCode = 500;
            response.message = 'Internal error processing webhook';
            return response;
        }
    }


    /**
     * Handles payment_link.paid event.
     * Converts Lead to Account/Contact/Opportunity and confirms booking.
     */
    private static WebhookResponse handlePaymentSuccess(Map<String, Object> payload) {
        WebhookResponse response = new WebhookResponse();
        Savepoint sp = Database.setSavepoint();
        
        try {
            // Extract payment link data (supports both Razorpay .entity wrapper and flat map)
            Map<String, Object> paymentLink = extractEntity(payload, 'payment_link');
            Map<String, Object> paymentData = extractEntity(payload, 'payment');
            
            if (paymentLink == null) {
                response.message = 'Missing payment_link in payload';
                return response;
            }
            
            String paymentLinkId = (String) paymentLink.get('id');
            String paymentId = paymentData != null ? (String) paymentData.get('id') : null;
            
            // Look up Payment__c record
            List<Payment__c> payments = [
                SELECT Id, Status__c, Lead__c, Event_Product__c, Amount__c, Currency_Code__c,
                       Lead__r.Id, Lead__r.FirstName, Lead__r.LastName, Lead__r.Email,
                       Lead__r.Phone, Lead__r.Company, Lead__r.Title, Lead__r.Status,
                       Lead__r.Is_VIP_Request__c, Lead__r.Qualification__c,
                       Lead__r.Years_of_Experience__c,
                       Event_Product__r.Id, Event_Product__r.Name, Event_Product__r.Remaining_Seats__c,
                       Event_Product__r.Start_DateTime__c, Event_Product__r.Allow_Special_Requests__c,
                       Event_Product__r.CreatedById
                FROM Payment__c
                WHERE Razorpay_Payment_Link_Id__c = :paymentLinkId
                WITH SYSTEM_MODE
                LIMIT 1
            ];
            
            if (payments.isEmpty()) {
                response.message = 'Payment record not found for link: ' + paymentLinkId;
                return response;
            }
            
            Payment__c payment = payments[0];
            
            // Idempotency check - if already paid, return success
            if (payment.Status__c == 'Paid') {
                response.success = true;
                response.message = 'Payment already processed';
                response.status = 'Already Processed';
                return response;
            }
            
            // Lock Product2 record to check seat availability
            List<Product2> products = [
                SELECT Id, Name, Remaining_Seats__c, Allow_Special_Requests__c,
                       Start_DateTime__c, CreatedById
                FROM Product2
                WHERE Id = :payment.Event_Product__c
                WITH SYSTEM_MODE
                FOR UPDATE
            ];
            
            if (products.isEmpty()) {
                Database.rollback(sp);
                response.message = 'Event not found';
                return response;
            }
            
            Product2 eventProduct = products[0];
            Lead leadRecord = payment.Lead__r;
            
            // **SOLD-OUT RACE CONDITION CHECK**
            // If not a VIP request and no seats available, initiate refund
            if (!leadRecord.Is_VIP_Request__c && eventProduct.Remaining_Seats__c <= 0) {
                // Mark payment for refund
                payment.Status__c = 'Refund Required';
                payment.Failure_Reason__c = 'Event sold out - automatic refund initiated';
                payment.Razorpay_Payment_Id__c = paymentId;
                update as system payment;
                
                // Update Lead to waitlist
                leadRecord.Status = 'Closed - Not Converted';
                leadRecord.LeadSource = 'Event Waitlist';
                update as system leadRecord;
                
                // Enqueue refund
                if (String.isNotBlank(paymentId)) {
                    System.enqueueJob(new RazorpayService.RefundPaymentQueueable(
                        paymentId,
                        payment.Amount__c,
                        payment.Id
                    ));
                }
                
                // Send apology email
                sendRefundNotificationEmail(leadRecord, eventProduct);
                
                response.success = true;
                response.message = 'Event sold out - refund initiated';
                response.status = 'Refund Initiated';
                return response;
            }
            
            // **NORMAL SUCCESS PATH - Convert Lead to Opportunity**
            
            // Determine owner for new records
            Id ownerId = resolveInternalOwnerId(eventProduct.CreatedById);
            if (ownerId == null) {
                Database.rollback(sp);
                response.message = 'No active internal user available for record ownership';
                return response;
            }
            
            // Convert Lead using Database.LeadConvert
            Database.LeadConvert lc = new Database.LeadConvert();
            lc.setLeadId(leadRecord.Id);
            lc.setConvertedStatus('Closed - Converted');
            lc.setOwnerId(ownerId);
            lc.setDoNotCreateOpportunity(true); // We'll create custom Opportunity
            
            // Allow duplicates without blocking
            lc.setBypassAccountDedupeCheck(true);
            lc.setBypassContactDedupeCheck(true);
            
            Database.LeadConvertResult lcr = Database.convertLead(
                lc,
                false,
                AccessLevel.SYSTEM_MODE
            );
            
            if (!lcr.isSuccess()) {
                Database.rollback(sp);
                response.message = 'Lead conversion failed: ' + lcr.getErrors()[0].getMessage();
                return response;
            }
            
            Id contactId = lcr.getContactId();
            Id accountId = lcr.getAccountId();
            
            // Create Opportunity (Event Registration)
            Id eventRegRtId = PublicRegistrationService.getEventRegistrationRecordTypeId();
            PricebookEntry pbe = PublicRegistrationService.ensureStandardPricebookEntry(eventProduct.Id);
            
            String stageName = leadRecord.Is_VIP_Request__c ? 'Approved' : 'Confirmed';
            
            Opportunity opp = new Opportunity(
                Name = ('Event Interest - ' + eventProduct.Name).left(120),
                AccountId = accountId,
                Attendee__c = contactId,
                Event_Product__c = eventProduct.Id,
                StageName = stageName,
                CloseDate = Date.today(),
                OwnerId = ownerId,
                Payment_Status__c = 'Paid',
                Razorpay_Payment_Id__c = paymentId,
                Submitted_Company__c = leadRecord.Company,
                Submitted_Job_Title__c = leadRecord.Title,
                Qualification__c = leadRecord.Qualification__c,
                Years_of_Experience__c = leadRecord.Years_of_Experience__c
            );
            
            if (eventRegRtId != null) {
                opp.RecordTypeId = eventRegRtId;
            }
            if (pbe != null) {
                opp.Pricebook2Id = pbe.Pricebook2Id;
            }
            
            insert as system opp;
            
            // Create OpportunityLineItem
            if (pbe != null) {
                OpportunityLineItem oli = new OpportunityLineItem(
                    OpportunityId = opp.Id,
                    PricebookEntryId = pbe.Id,
                    Quantity = 1,
                    UnitPrice = payment.Amount__c
                );
                insert as system oli;
            }
            
            // Create OpportunityContactRole
            OpportunityContactRole ocr = new OpportunityContactRole(
                OpportunityId = opp.Id,
                ContactId = contactId,
                Role = 'Attendee',
                IsPrimary = true
            );
            insert as system ocr;
            
            // Update Payment__c record
            payment.Status__c = 'Paid';
            payment.Opportunity__c = opp.Id;
            payment.Razorpay_Payment_Id__c = paymentId;
            payment.Paid_At__c = System.now();
            update as system payment;
            
            // Send confirmation email
            PublicRegistrationService.sendConfirmationEmail(
                opp.Id,
                leadRecord.Email,
                leadRecord.FirstName,
                eventProduct
            );
            
            response.success = true;
            response.message = 'Payment processed successfully';
            response.status = 'Confirmed';
            return response;
            
        } catch (Exception ex) {
            Database.rollback(sp);
            System.debug(LoggingLevel.ERROR, 'Payment success handler error: ' + ex.getMessage());
            System.debug(LoggingLevel.ERROR, ex.getStackTraceString());
            response.message = 'Error processing payment: ' + ex.getMessage();
            return response;
        }
    }


    /**
     * Handles payment_link.expired event.
     */
    private static WebhookResponse handlePaymentExpired(Map<String, Object> payload) {
        WebhookResponse response = new WebhookResponse();
        
        try {
            Map<String, Object> paymentLink = extractEntity(payload, 'payment_link');
            if (paymentLink == null) {
                response.message = 'Missing payment_link in payload';
                return response;
            }
            String paymentLinkId = (String) paymentLink.get('id');
            
            List<Payment__c> payments = [
                SELECT Id, Status__c, Lead__c, Lead__r.Is_VIP_Request__c
                FROM Payment__c
                WHERE Razorpay_Payment_Link_Id__c = :paymentLinkId
                WITH SYSTEM_MODE
                LIMIT 1
            ];
            
            if (!payments.isEmpty()) {
                Payment__c payment = payments[0];
                payment.Status__c = 'Expired';
                update as system payment;
                
                // Update Lead status
                Lead leadRecord = new Lead(
                    Id = payment.Lead__c,
                    Status = payment.Lead__r.Is_VIP_Request__c 
                        ? 'VIP Payment Expired' 
                        : 'Payment Failed'
                );
                update as system leadRecord;
            }
            
            response.success = true;
            response.message = 'Payment expiration processed';
            return response;
            
        } catch (Exception ex) {
            System.debug(LoggingLevel.ERROR, 'Payment expired handler error: ' + ex.getMessage());
            response.message = 'Error processing expiration';
            return response;
        }
    }


    /**
     * Handles payment.failed event.
     */
    private static WebhookResponse handlePaymentFailed(Map<String, Object> payload) {
        WebhookResponse response = new WebhookResponse();
        
        try {
            Map<String, Object> paymentData = extractEntity(payload, 'payment');
            if (paymentData == null) {
                response.message = 'Missing payment in payload';
                return response;
            }
            String paymentId = (String) paymentData.get('id');
            String errorReason = (String) paymentData.get('error_reason');
            
            List<Payment__c> payments = [
                SELECT Id, Status__c, Lead__c
                FROM Payment__c
                WHERE Razorpay_Payment_Id__c = :paymentId
                WITH SYSTEM_MODE
                LIMIT 1
            ];
            
            if (!payments.isEmpty()) {
                Payment__c payment = payments[0];
                payment.Status__c = 'Failed';
                payment.Failure_Reason__c = errorReason;
                update as system payment;
                
                // Update Lead status
                Lead leadRecord = new Lead(
                    Id = payment.Lead__c,
                    Status = 'Payment Failed'
                );
                update as system leadRecord;
            }
            
            response.success = true;
            response.message = 'Payment failure processed';
            return response;
            
        } catch (Exception ex) {
            System.debug(LoggingLevel.ERROR, 'Payment failed handler error: ' + ex.getMessage());
            response.message = 'Error processing failure';
            return response;
        }
    }


    private static Map<String, Object> extractEntity(Map<String, Object> payload, String key) {
        if (payload == null || !payload.containsKey(key)) {
            return null;
        }
        Map<String, Object> wrapper = (Map<String, Object>) payload.get(key);
        if (wrapper != null && wrapper.containsKey('entity')) {
            return (Map<String, Object>) wrapper.get('entity');
        }
        return wrapper;
    }


    /**
     * Resolves an active internal user for record ownership.
     */
    private static Id resolveInternalOwnerId(Id preferredOwnerId) {
        if (preferredOwnerId != null) {
            List<User> preferred = [
                SELECT Id
                FROM User
                WHERE Id = :preferredOwnerId
                  AND IsActive = TRUE
                  AND UserType = 'Standard'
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
     * Sends refund notification email to attendee.
     */
    private static void sendRefundNotificationEmail(Lead leadRecord, Product2 eventProduct) {
        try {
            List<OrgWideEmailAddress> owes = [
                SELECT Id
                FROM OrgWideEmailAddress
                WHERE Address = 'workevoqdipak@gmail.com'
                WITH SYSTEM_MODE
                LIMIT 1
            ];
            
            String greeting = String.isBlank(leadRecord.FirstName) ? 'there' : leadRecord.FirstName;
            
            String body = 'Hi ' + greeting + ',\n\n' +
                'We sincerely apologize, but ' + eventProduct.Name + ' has reached full capacity.\n\n' +
                'Your payment has been automatically refunded to your original payment method within 5-7 business days.\n\n' +
                'You have been added to our waitlist and will be notified if seats become available.\n\n' +
                'We appreciate your interest and hope to see you at future events!\n\n' +
                'Best regards,\n' +
                'The Events Team';
            
            Messaging.SingleEmailMessage mail = new Messaging.SingleEmailMessage();
            mail.setToAddresses(new List<String>{ leadRecord.Email });
            mail.setSubject('Event Sold Out - Refund Initiated');
            mail.setPlainTextBody(body);
            
            if (!owes.isEmpty()) {
                mail.setOrgWideEmailAddressId(owes[0].Id);
            }
            
            Messaging.sendEmail(new List<Messaging.SingleEmailMessage>{ mail }, false);
            
        } catch (Exception ex) {
            System.debug(LoggingLevel.ERROR, 'Refund notification email failed: ' + ex.getMessage());
        }
    }
}
