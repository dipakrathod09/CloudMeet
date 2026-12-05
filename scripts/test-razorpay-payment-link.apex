// Test creating a real payment link and log the raw response
List<Lead> leads = [
    SELECT Id, FirstName, LastName, Email, Phone, Event_Product__c,
           Event_Product__r.Name, Event_Product__r.Ticket_Price__c
    FROM Lead
    WHERE Status = 'Pending Payment'
    AND Event_Product__c != null
    LIMIT 1
];

if (leads.isEmpty()) {
    System.debug('No pending payment leads found.');
    return;
}

Lead testLead = leads[0];

System.debug('Testing with Lead: ' + testLead.Id + ' - ' + testLead.Email);

Razorpay_Settings__mdt settings = [
    SELECT Default_Currency__c, Callback_Base_URL__c
    FROM Razorpay_Settings__mdt
    WHERE DeveloperName = 'Default'
    LIMIT 1
];

Integer amountInPaise = Integer.valueOf(testLead.Event_Product__r.Ticket_Price__c * 100);
Long expireBy = System.now().addMinutes(60).getTime() / 1000;

String callbackUrl = settings.Callback_Base_URL__c + '?lead_id=' + testLead.Id;

Map<String, Object> requestBody = new Map<String, Object>{
    'amount'          => amountInPaise,
    'currency'        => 'INR',
    'description'     => 'Event Registration - ' + testLead.Event_Product__r.Name,
    'customer'        => new Map<String, Object>{
        'name'    => testLead.FirstName + ' ' + testLead.LastName,
        'email'   => testLead.Email,
        'contact' => testLead.Phone
    },
    'callback_url'    => callbackUrl,
    'callback_method' => 'get',
    'expire_by'       => expireBy,
    'reference_id'    => testLead.Id,
    'notes'           => new Map<String, String>{
        'lead_id'    => testLead.Id,
        'event_id'   => testLead.Event_Product__c,
        'event_name' => testLead.Event_Product__r.Name
    }
};

HttpRequest req = new HttpRequest();
req.setEndpoint('callout:Razorpay_API/v1/payment_links');
req.setMethod('POST');
req.setHeader('Content-Type', 'application/json');
req.setBody(JSON.serialize(requestBody));
req.setTimeout(10000);

Http http = new Http();
HttpResponse res = http.send(req);

System.debug('STATUS: ' + res.getStatusCode());
System.debug('RAW RESPONSE: ' + res.getBody());

// Parse and check key fields
Map<String, Object> responseMap = (Map<String, Object>) JSON.deserializeUntyped(res.getBody());
System.debug('id        : ' + responseMap.get('id'));
System.debug('short_url : ' + responseMap.get('short_url'));
System.debug('status    : ' + responseMap.get('status'));
System.debug('amount    : ' + responseMap.get('amount'));
