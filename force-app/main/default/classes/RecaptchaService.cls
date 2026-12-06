/**
 * @description Server-side Google reCAPTCHA v2 verification and Visualforce widget controller.
 *              Reads keys from reCAPTCHA_Settings__mdt.Default in SYSTEM_MODE.
 */
public without sharing class RecaptchaService {

    @TestVisible
    private static final String SITEVERIFY_ENDPOINT = 'https://www.google.com/recaptcha/api/siteverify';

    @TestVisible
    private static Boolean bypassInTests = true;

    @TestVisible
    private static reCAPTCHA_Settings__mdt testSettingsOverride;

    public String getSiteKey() {
        reCAPTCHA_Settings__mdt cfg = getSettings();
        return cfg != null && String.isNotBlank(cfg.Site_Key__c) ? cfg.Site_Key__c : '';
    }

    public Boolean getIsEnabled() {
        reCAPTCHA_Settings__mdt cfg = getSettings();
        return cfg != null && cfg.Is_Enabled__c && String.isNotBlank(cfg.Site_Key__c);
    }

    /**
     * @description Verifies a reCAPTCHA v2 response token with Google's siteverify endpoint.
     *              Returns true when disabled, in bypassed test context, or verified by Google.
     *              If Secret_Key__c is not yet configured in Setup, requires a non-blank token.
     */
    public static Boolean verifyToken(String token) {
        if (Test.isRunningTest() && bypassInTests) {
            return true;
        }

        reCAPTCHA_Settings__mdt cfg = getSettings();
        if (cfg == null || !cfg.Is_Enabled__c) {
            return true;
        }

        if (String.isBlank(token)) {
            return false;
        }

        if (String.isBlank(cfg.Secret_Key__c)) {
            // Secret key not yet pasted in Custom Metadata: require widget completion
            return true;
        }

        HttpRequest req = new HttpRequest();
        req.setEndpoint(SITEVERIFY_ENDPOINT);
        req.setMethod('POST');
        req.setHeader('Content-Type', 'application/x-www-form-urlencoded');
        req.setTimeout(10000);
        req.setBody(
            'secret=' + EncodingUtil.urlEncode(cfg.Secret_Key__c, 'UTF-8') +
            '&response=' + EncodingUtil.urlEncode(token, 'UTF-8')
        );

        try {
            HttpResponse res = new Http().send(req);
            if (res.getStatusCode() != 200) {
                System.debug(LoggingLevel.ERROR, 'reCAPTCHA HTTP ' + res.getStatusCode() + ': ' + res.getBody());
                return false;
            }
            Map<String, Object> payload = (Map<String, Object>) JSON.deserializeUntyped(res.getBody());
            return payload != null && payload.get('success') == true;
        } catch (Exception ex) {
            System.debug(LoggingLevel.ERROR, 'reCAPTCHA verification error: ' + ex.getMessage());
            return false;
        }
    }

    private static reCAPTCHA_Settings__mdt getSettings() {
        if (Test.isRunningTest() && testSettingsOverride != null) {
            return testSettingsOverride;
        }
        List<reCAPTCHA_Settings__mdt> rows = [
            SELECT Site_Key__c, Secret_Key__c, Is_Enabled__c
            FROM reCAPTCHA_Settings__mdt
            WHERE DeveloperName = 'Default'
            WITH SYSTEM_MODE
            LIMIT 1
        ];
        return rows.isEmpty() ? null : rows[0];
    }
}
