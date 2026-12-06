@IsTest
private class RecaptchaServiceTest {

    private class MockSiteVerify implements HttpCalloutMock {
        private Integer statusCode;
        private String body;

        MockSiteVerify(Integer statusCode, String body) {
            this.statusCode = statusCode;
            this.body = body;
        }

        public HttpResponse respond(HttpRequest req) {
            HttpResponse res = new HttpResponse();
            res.setStatusCode(statusCode);
            res.setBody(body);
            return res;
        }
    }

    @IsTest
    static void testVerifyTokenSuccess() {
        RecaptchaService.bypassInTests = false;
        RecaptchaService.testSettingsOverride = new reCAPTCHA_Settings__mdt(
            Is_Enabled__c = true,
            Site_Key__c = 'test-site-key',
            Secret_Key__c = 'test-secret-key'
        );
        Test.setMock(HttpCalloutMock.class, new MockSiteVerify(200, '{"success":true}'));

        Test.startTest();
        Boolean valid = RecaptchaService.verifyToken('valid-token');
        Test.stopTest();

        System.assertEquals(true, valid);
    }

    @IsTest
    static void testVerifyTokenRejectedByGoogle() {
        RecaptchaService.bypassInTests = false;
        RecaptchaService.testSettingsOverride = new reCAPTCHA_Settings__mdt(
            Is_Enabled__c = true,
            Site_Key__c = 'test-site-key',
            Secret_Key__c = 'test-secret-key'
        );
        Test.setMock(HttpCalloutMock.class, new MockSiteVerify(200, '{"success":false}'));

        Test.startTest();
        Boolean valid = RecaptchaService.verifyToken('bad-token');
        Test.stopTest();

        System.assertEquals(false, valid);
    }

    @IsTest
    static void testBlankTokenAndDisabledSettings() {
        RecaptchaService.bypassInTests = false;
        RecaptchaService.testSettingsOverride = new reCAPTCHA_Settings__mdt(
            Is_Enabled__c = true,
            Site_Key__c = 'test-site-key',
            Secret_Key__c = 'test-secret-key'
        );
        System.assertEquals(false, RecaptchaService.verifyToken(''));

        RecaptchaService.testSettingsOverride = new reCAPTCHA_Settings__mdt(
            Is_Enabled__c = false,
            Site_Key__c = 'test-site-key'
        );
        System.assertEquals(true, RecaptchaService.verifyToken(''));

        RecaptchaService ctrl = new RecaptchaService();
        System.assertEquals('test-site-key', ctrl.getSiteKey());
        System.assertEquals(false, ctrl.getIsEnabled());
    }
}
