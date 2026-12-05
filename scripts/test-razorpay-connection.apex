// Test Razorpay Named Credential connection
HttpRequest req = new HttpRequest();
req.setEndpoint('callout:Razorpay_API/v1/payments?count=1');
req.setMethod('GET');
req.setTimeout(10000);

try {
    Http http = new Http();
    HttpResponse res = http.send(req);
    System.debug('STATUS CODE : ' + res.getStatusCode());
    System.debug('BODY        : ' + res.getBody().left(300));
    
    if (res.getStatusCode() == 200) {
        System.debug('RESULT: Connected successfully');
    } else if (res.getStatusCode() == 401) {
        System.debug('RESULT: Reached Razorpay but credentials are wrong (401 Unauthorized)');
    } else if (res.getStatusCode() == 400) {
        System.debug('RESULT: Reached Razorpay - credentials OK');
    } else {
        System.debug('RESULT: Unexpected status - ' + res.getStatusCode());
    }
} catch (Exception e) {
    System.debug('RESULT: Callout failed - ' + e.getMessage());
}
