/**
 * Service class for Razorpay payment integration.
 * Handles payment link creation, refunds, and webhook signature verification.
 */
public without sharing class RazorpayService {

    private static final String NAMED_CREDENTIAL = 'callout:Razorpay_API';
    private static final Integer DEFAULT_EXPIRY_MINUTES = 60;
    
    public class RazorpayException extends Exception {}
    
    public class PaymentLinkResponse {
        public String id;
        public String short_url;
        public Long expire_by;
        public Integer amount;
        public String currencyCode; // mapped manually — 'currency' is a reserved word in Apex
        public String status;
    }
    
    public class RefundResponse {
        public String id;
        public String payment_id;
        public Integer amount;
        public String currency_code;
        public String status;
    }


    /**
     * Creates a Razorpay payment link for a Lead registration.
     * 
     * @param leadRecord The Lead record for which payment link is being created
     * @param eventProduct The Product2 (Event) record
     * @param amount The payment amount in rupees (will be converted to paise)
     * @param expiryMinutes Payment link expiry time in minutes
     * @return PaymentLinkResponse containing payment link details
     */
    public static PaymentLinkResponse createPaymentLink(
        Lead leadRecord,
        Product2 eventProduct,
        Decimal amount,
        Integer expiryMinutes
    ) {
        if (leadRecord == null || eventProduct == null || amount == null || amount <= 0) {
            throw new RazorpayException('Invalid parameters for payment link creation.');
        }

        try {
            // Get settings from Custom Metadata
            Razorpay_Settings__mdt settings = getRazorpaySettings();
            
            // Convert amount to paise (Razorpay uses smallest currency unit)
            Integer amountInPaise = Integer.valueOf(amount * 100);
            
            // Calculate expiry timestamp (Unix timestamp in seconds)
            Long expireBy = System.now().addMinutes(
                expiryMinutes != null ? expiryMinutes : DEFAULT_EXPIRY_MINUTES
            ).getTime() / 1000;
            
            // Build callback URL
            String callbackUrl = buildCallbackUrl(settings, leadRecord.Id);
            
            // Prepare request body
            Map<String, Object> requestBody = new Map<String, Object>{
                'amount' => amountInPaise,
                'currency' => String.isNotBlank(settings.Default_Currency__c) 
                    ? settings.Default_Currency__c 
                    : 'INR',
                'description' => 'Event Registration - ' + eventProduct.Name,
                'customer' => new Map<String, Object>{
                    'name' => (leadRecord.FirstName != null ? leadRecord.FirstName + ' ' : '') + 
                              leadRecord.LastName,
                    'email' => leadRecord.Email,
                    'contact' => leadRecord.Phone
                },
                'callback_url' => callbackUrl,
                'callback_method' => 'get',
                'expire_by' => expireBy,
                'reference_id' => leadRecord.Id,
                'notes' => new Map<String, String>{
                    'lead_id' => leadRecord.Id,
                    'event_id' => eventProduct.Id,
                    'event_name' => eventProduct.Name
                }
            };
            
            // Make HTTP callout
            HttpRequest req = new HttpRequest();
            req.setEndpoint(NAMED_CREDENTIAL + '/v1/payment_links');
            req.setMethod('POST');
            req.setHeader('Content-Type', 'application/json');
            req.setBody(JSON.serialize(requestBody));
            req.setTimeout(120000);
            
            Http http = new Http();
            HttpResponse res = http.send(req);
            
            if (res.getStatusCode() == 200 || res.getStatusCode() == 201) {
                // Deserialize manually because 'currency' is a reserved word in Apex
                Map<String, Object> raw = (Map<String, Object>) JSON.deserializeUntyped(res.getBody());
                PaymentLinkResponse response = new PaymentLinkResponse();
                response.id        = (String)  raw.get('id');
                response.short_url = (String)  raw.get('short_url');
                response.status    = (String)  raw.get('status');
                response.amount    = (Integer) raw.get('amount');
                response.currencyCode = (String) raw.get('currency');
                Object expireByRaw = raw.get('expire_by');
                if (expireByRaw != null) {
                    response.expire_by = Long.valueOf(String.valueOf(expireByRaw));
                }
                return response;
            } else {
                String errorMsg = 'Razorpay API error: ' + res.getStatusCode() + ' - ' + res.getBody();
                System.debug(LoggingLevel.ERROR, errorMsg);
                throw new RazorpayException(errorMsg);
            }
            
        } catch (Exception ex) {
            System.debug(LoggingLevel.ERROR, 'Payment link creation failed: ' + ex.getMessage());
            throw new RazorpayException('Failed to create payment link: ' + ex.getMessage());
        }
    }


    /**
     * Refunds a payment (used for sold-out race conditions or cancellations).
     * 
     * @param razorpayPaymentId The Razorpay payment ID to refund
     * @param amount The refund amount in rupees (null for full refund)
     * @return RefundResponse containing refund details
     */
    public static RefundResponse refundPayment(String razorpayPaymentId, Decimal amount) {
        if (String.isBlank(razorpayPaymentId)) {
            throw new RazorpayException('Payment ID is required for refund.');
        }

        try {
            Map<String, Object> requestBody = new Map<String, Object>();
            
            if (amount != null && amount > 0) {
                requestBody.put('amount', Integer.valueOf(amount * 100));
            }
            
            HttpRequest req = new HttpRequest();
            req.setEndpoint(NAMED_CREDENTIAL + '/v1/payments/' + razorpayPaymentId + '/refund');
            req.setMethod('POST');
            req.setHeader('Content-Type', 'application/json');
            req.setBody(JSON.serialize(requestBody));
            req.setTimeout(120000);
            
            Http http = new Http();
            HttpResponse res = http.send(req);
            
            if (res.getStatusCode() == 200 || res.getStatusCode() == 201) {
                RefundResponse response = (RefundResponse) JSON.deserialize(
                    res.getBody(),
                    RefundResponse.class
                );
                return response;
            } else {
                String errorMsg = 'Razorpay refund error: ' + res.getStatusCode() + ' - ' + res.getBody();
                System.debug(LoggingLevel.ERROR, errorMsg);
                throw new RazorpayException(errorMsg);
            }
            
        } catch (Exception ex) {
            System.debug(LoggingLevel.ERROR, 'Payment refund failed: ' + ex.getMessage());
            throw new RazorpayException('Failed to process refund: ' + ex.getMessage());
        }
    }


    /**
     * Verifies the webhook signature from Razorpay.
     * 
     * @param rawBody The raw webhook payload body
     * @param signature The X-Razorpay-Signature header value
     * @return true if signature is valid, false otherwise
     */
    public static Boolean verifyWebhookSignature(String rawBody, String signature) {
        if (String.isBlank(rawBody) || String.isBlank(signature)) {
            return false;
        }

        try {
            Razorpay_Settings__mdt settings = getRazorpaySettings();
            
            if (String.isBlank(settings.Web__c)) {
                System.debug(LoggingLevel.ERROR, 'Webhook secret not configured in Razorpay_Settings__mdt');
                return false;
            }
            
            // Generate HMAC-SHA256 signature
            Blob secretBlob = Blob.valueOf(settings.Web__c);
            Blob dataBlob = Blob.valueOf(rawBody);
            Blob signatureBlob = Crypto.generateMac('hmacSHA256', dataBlob, secretBlob);
            String expectedSignature = EncodingUtil.convertToHex(signatureBlob);
            
            // Compare signatures (case-insensitive)
            return expectedSignature.equalsIgnoreCase(signature);
            
        } catch (Exception ex) {
            System.debug(LoggingLevel.ERROR, 'Signature verification failed: ' + ex.getMessage());
            return false;
        }
    }


    /**
     * Retrieves Razorpay settings from Custom Metadata.
     * 
     * @return Razorpay_Settings__mdt record
     */
    @TestVisible
    private static Razorpay_Settings__mdt getRazorpaySettings() {
        List<Razorpay_Settings__mdt> settings = [
            SELECT Default_Currency__c,
                   Callback_Base_URL__c,
                   Web__c
            FROM Razorpay_Settings__mdt
            WHERE DeveloperName = 'Default'
            WITH SYSTEM_MODE
            LIMIT 1
        ];
        
        if (settings.isEmpty()) {
            throw new RazorpayException('Razorpay settings not configured. Please create a Custom Metadata record.');
        }
        
        return settings[0];
    }


    /**
     * Builds the callback URL for payment completion redirect.
     * 
     * @param settings Razorpay settings
     * @param leadId The Lead ID to include in callback
     * @return Full callback URL
     */
    private static String buildCallbackUrl(Razorpay_Settings__mdt settings, String leadId) {
        String baseUrl = settings.Callback_Base_URL__c;
        
        if (String.isBlank(baseUrl)) {
            throw new RazorpayException('Callback Base URL not configured in Razorpay_Settings__mdt');
        }
        
        // Ensure baseUrl doesn't end with /
        if (baseUrl.endsWith('/')) {
            baseUrl = baseUrl.substring(0, baseUrl.length() - 1);
        }
        
        return baseUrl + '?lead_id=' + leadId;
    }


    /**
     * Queueable class for async payment link creation (used by LeadHandler).
     */
    public class CreatePaymentLinkQueueable implements Queueable, Database.AllowsCallouts {
        private Id leadId;
        private Integer expiryMinutes;
        
        public CreatePaymentLinkQueueable(Id leadId, Integer expiryMinutes) {
            this.leadId = leadId;
            this.expiryMinutes = expiryMinutes;
        }
        
        public void execute(QueueableContext context) {
            try {
                List<Lead> leads = [
                    SELECT Id, FirstName, LastName, Email, Phone,
                           Event_Product__c, Event_Product__r.Name,
                           Event_Product__r.Ticket_Price__c,
                           Status, Is_VIP_Request__c
                    FROM Lead
                    WHERE Id = :leadId
                    WITH SYSTEM_MODE
                    LIMIT 1
                ];
                
                if (leads.isEmpty()) {
                    System.debug(LoggingLevel.ERROR, 'Lead not found: ' + leadId);
                    return;
                }
                
                Lead leadRecord = leads[0];
                
                if (leadRecord.Event_Product__r.Ticket_Price__c == null || 
                    leadRecord.Event_Product__r.Ticket_Price__c <= 0) {
                    System.debug(LoggingLevel.ERROR, 'Invalid ticket price for Lead: ' + leadId);
                    return;
                }
                
                // Create payment link
                PaymentLinkResponse response = createPaymentLink(
                    leadRecord,
                    leadRecord.Event_Product__r,
                    leadRecord.Event_Product__r.Ticket_Price__c,
                    expiryMinutes
                );
                
                // Create Payment__c record
                Payment__c payment = new Payment__c(
                    Lead__c = leadId,
                    Event_Product__c = leadRecord.Event_Product__c,
                    Amount__c = leadRecord.Event_Product__r.Ticket_Price__c,
                    Currency_Code__c = response.currencyCode,
                    Status__c = 'Pending',
                    Razorpay_Payment_Link_Id__c = response.id,
                    Payment_URL__c = response.short_url,
                    Expires_At__c = Datetime.newInstance(response.expire_by * 1000)
                );
                
                insert as system payment;
                
                // Update Lead with payment URL
                leadRecord.Payment_URL__c = response.short_url;
                update as system leadRecord;
                
                // Send email with payment link
                sendPaymentLinkEmail(
                    leadRecord,
                    leadRecord.Event_Product__r,
                    leadRecord.Event_Product__r.Ticket_Price__c,
                    response.short_url
                );
                
            } catch (Exception ex) {
                System.debug(LoggingLevel.ERROR, 'CreatePaymentLinkQueueable failed: ' + ex.getMessage());

                // Persist the failure so it is visible on the Payment tab
                try {
                    List<Lead> failedLeads = [
                        SELECT Id, Event_Product__c
                        FROM Lead
                        WHERE Id = :leadId
                        WITH SYSTEM_MODE
                        LIMIT 1
                    ];
                    insert as system new Payment__c(
                        Lead__c = leadId,
                        Event_Product__c = failedLeads.isEmpty()
                            ? null
                            : failedLeads[0].Event_Product__c,
                        Status__c = 'Failed',
                        Failure_Reason__c = ('Payment link creation failed: ' + ex.getMessage()).left(255)
                    );
                } catch (Exception innerEx) {
                    System.debug(
                        LoggingLevel.ERROR,
                        'Failed to persist payment failure record: ' + innerEx.getMessage()
                    );
                }
            }
        }
        
        private void sendPaymentLinkEmail(
            Lead leadRecord,
            Product2 eventProduct,
            Decimal amount,
            String paymentUrl
        ) {
            try {
                List<OrgWideEmailAddress> owes = [
                    SELECT Id
                    FROM OrgWideEmailAddress
                    WHERE Address = 'workevoqdipak@gmail.com'
                    WITH SYSTEM_MODE
                    LIMIT 1
                ];

                String greeting = String.isBlank(leadRecord.FirstName) ? 'there' : leadRecord.FirstName;
                String eventName = eventProduct != null ? eventProduct.Name : 'the event';
                String amountLabel = amount != null ? 'INR ' + amount.setScale(2).format() : '';
                Integer mins = expiryMinutes != null ? expiryMinutes : DEFAULT_EXPIRY_MINUTES;
                String expiryLabel = (mins >= 60 && Math.mod(mins, 60) == 0)
                    ? (mins / 60) + ((mins / 60) == 1 ? ' hour' : ' hours')
                    : mins + ' minutes';

                String subject = leadRecord.Is_VIP_Request__c
                    ? 'VIP Access Approved — Complete Payment for ' + eventName
                    : 'Complete Your Payment for ' + eventName;

                String intro = leadRecord.Is_VIP_Request__c
                    ? 'Great news! Our Event Coordinator has approved your VIP request for ' + eventName + '.\n\n' +
                      'Please complete your payment' + (String.isNotBlank(amountLabel) ? ' of ' + amountLabel : '') +
                      ' within ' + expiryLabel + ' to lock in your VIP pass and receive your confirmation email:\n'
                    : 'Thank you for registering for ' + eventName + '!\n\n' +
                      'Your registration is currently pending payment. Please complete your payment' +
                      (String.isNotBlank(amountLabel) ? ' of ' + amountLabel : '') +
                      ' within ' + expiryLabel + ' to confirm your seat:\n';

                String body =
                    'Hi ' + greeting + ',\n\n' +
                    intro +
                    paymentUrl + '\n\n' +
                    'Once payment succeeds, your seat will be confirmed immediately and we will email your booking reference.\n\n' +
                    'Warm regards,\n' +
                    'The Events Team';

                Messaging.SingleEmailMessage mail = new Messaging.SingleEmailMessage();
                mail.setToAddresses(new List<String>{ leadRecord.Email });
                mail.setSubject(subject);
                mail.setPlainTextBody(body);

                if (!owes.isEmpty()) {
                    mail.setOrgWideEmailAddressId(owes[0].Id);
                }

                Messaging.sendEmail(new List<Messaging.SingleEmailMessage>{ mail }, false);

            } catch (Exception ex) {
                System.debug(LoggingLevel.ERROR, 'Payment link email failed: ' + ex.getMessage());
            }
        }
    }


    /**
     * Queueable class for async refund processing.
     */
    public class RefundPaymentQueueable implements Queueable, Database.AllowsCallouts {
        private String razorpayPaymentId;
        private Decimal amount;
        private Id paymentRecordId;
        
        public RefundPaymentQueueable(String razorpayPaymentId, Decimal amount, Id paymentRecordId) {
            this.razorpayPaymentId = razorpayPaymentId;
            this.amount = amount;
            this.paymentRecordId = paymentRecordId;
        }
        
        public void execute(QueueableContext context) {
            try {
                RefundResponse response = refundPayment(razorpayPaymentId, amount);
                
                // Update Payment__c record
                if (paymentRecordId != null) {
                    Payment__c payment = new Payment__c(
                        Id = paymentRecordId,
                        Status__c = 'Refunded',
                        Failure_Reason__c = 'Refund processed: ' + response.id
                    );
                    update as system payment;
                }
                
            } catch (Exception ex) {
                System.debug(LoggingLevel.ERROR, 'RefundPaymentQueueable failed: ' + ex.getMessage());
                
                // Update Payment__c with refund failure
                if (paymentRecordId != null) {
                    Payment__c payment = new Payment__c(
                        Id = paymentRecordId,
                        Status__c = 'Refund Required',
                        Failure_Reason__c = 'Refund failed: ' + ex.getMessage()
                    );
                    update as system payment;
                }
            }
        }
    }

    /**
     * Cancels a paid Opportunity registration and enqueues a Razorpay refund.
     * Used by the Opportunity "Refund & Cancel" Quick Action / Flow.
     */
    @InvocableMethod(
        label='Refund and Cancel Registration'
        description='Initiates a Razorpay refund and marks the Opportunity Closed Lost and Refunded.'
    )
    public static void refundAndCancelOpportunities(List<Id> opportunityIds) {
        if (opportunityIds == null || opportunityIds.isEmpty()) {
            return;
        }

        List<Opportunity> opps = [
            SELECT Id, StageName, Payment_Status__c, Razorpay_Payment_Id__c
            FROM Opportunity
            WHERE Id IN :opportunityIds
            WITH SYSTEM_MODE
        ];

        Map<Id, Payment__c> paymentByOppId = new Map<Id, Payment__c>();
        for (Payment__c p : [
            SELECT Id, Opportunity__c, Amount__c, Razorpay_Payment_Id__c, Status__c
            FROM Payment__c
            WHERE Opportunity__c IN :opportunityIds
              AND Status__c = 'Paid'
            WITH SYSTEM_MODE
            ORDER BY CreatedDate DESC
        ]) {
            if (!paymentByOppId.containsKey(p.Opportunity__c)) {
                paymentByOppId.put(p.Opportunity__c, p);
            }
        }

        List<Opportunity> oppsToUpdate = new List<Opportunity>();
        List<Payment__c> paymentsToMark = new List<Payment__c>();

        for (Opportunity opp : opps) {
            Payment__c pay = paymentByOppId.get(opp.Id);
            String razorpayPayId = String.isNotBlank(opp.Razorpay_Payment_Id__c)
                ? opp.Razorpay_Payment_Id__c
                : (pay != null ? pay.Razorpay_Payment_Id__c : null);

            if (opp.StageName == 'Closed Lost' && opp.Payment_Status__c == 'Refunded') {
                continue;
            }

            opp.StageName = 'Closed Lost';
            if (String.isNotBlank(razorpayPayId)) {
                opp.Payment_Status__c = 'Refunded';
                if (pay != null) {
                    pay.Status__c = 'Refund Required';
                    pay.Failure_Reason__c = 'Manual refund requested by organizer';
                    paymentsToMark.add(pay);
                }
                System.enqueueJob(new RefundPaymentQueueable(
                    razorpayPayId,
                    pay != null ? pay.Amount__c : null,
                    pay != null ? pay.Id : null
                ));
            }
            oppsToUpdate.add(opp);
        }

        if (!paymentsToMark.isEmpty()) {
            update as system paymentsToMark;
        }
        if (!oppsToUpdate.isEmpty()) {
            update as system oppsToUpdate;
        }
    }
}
