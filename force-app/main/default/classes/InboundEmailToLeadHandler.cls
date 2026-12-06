/**
 * @description Inbound Email Service handler for Email-to-Lead.
 *              Creates a new Lead from an inbound email (or logs a follow-up Task
 *              on an existing open Email Lead for the same sender) and optionally
 *              matches an active event Product2 mentioned in the subject or body.
 */
public without sharing class InboundEmailToLeadHandler implements Messaging.InboundEmailHandler {

    @TestVisible
    private static final String EMAIL_LEAD_SOURCE = 'Email';

    private static final Set<String> FREE_EMAIL_DOMAINS = new Set<String>{
        'gmail.com', 'yahoo.com', 'outlook.com', 'hotmail.com',
        'icloud.com', 'proton.me', 'protonmail.com', 'live.com'
    };

    public Messaging.InboundEmailResult handleInboundEmail(
        Messaging.InboundEmail email,
        Messaging.InboundEnvelope envelope
    ) {
        Messaging.InboundEmailResult result = new Messaging.InboundEmailResult();
        result.success = false;

        try {
            String senderEmail = resolveSenderEmail(email, envelope);
            if (String.isBlank(senderEmail)) {
                result.message = 'Sender email address is missing.';
                return result;
            }

            String subject = String.isNotBlank(email?.subject)
                ? email.subject.trim()
                : '(No Subject)';
            String bodyText = extractBody(email);

            // Reuse an existing open Email-to-Lead record for reply threads
            List<Lead> existingEmailLeads = [
                SELECT Id, Event_Product__c
                FROM Lead
                WHERE Email = :senderEmail
                  AND LeadSource = :EMAIL_LEAD_SOURCE
                  AND IsConverted = FALSE
                WITH SYSTEM_MODE
                ORDER BY CreatedDate DESC
                LIMIT 1
            ];

            Id leadId;
            if (!existingEmailLeads.isEmpty()) {
                leadId = existingEmailLeads[0].Id;
            } else {
                Lead newLead = buildLead(senderEmail, email?.fromName, subject, bodyText);
                Database.DmlOptions dmlOpts = new Database.DmlOptions();
                dmlOpts.DuplicateRuleHeader.allowSave = true;
                dmlOpts.optAllOrNone = true;

                Database.SaveResult sr = Database.insert(newLead, dmlOpts, AccessLevel.SYSTEM_MODE);
                if (!sr.isSuccess()) {
                    result.message = sr.getErrors()[0].getMessage();
                    return result;
                }
                leadId = sr.getId();
            }

            logEmailTask(leadId, subject, bodyText);

            result.success = true;
        } catch (Exception ex) {
            result.success = false;
            result.message = ex.getMessage();
        }

        return result;
    }

    private static String resolveSenderEmail(
        Messaging.InboundEmail email,
        Messaging.InboundEnvelope envelope
    ) {
        String raw = String.isNotBlank(email?.fromAddress)
            ? email.fromAddress
            : envelope?.fromAddress;
        return String.isNotBlank(raw) ? raw.trim().toLowerCase() : null;
    }

    private static String extractBody(Messaging.InboundEmail email) {
        if (String.isNotBlank(email?.plainTextBody)) {
            return email.plainTextBody.trim();
        }
        if (String.isNotBlank(email?.htmlBody)) {
            return email.htmlBody.stripHtmlTags().trim();
        }
        return '';
    }

    private static Lead buildLead(
        String senderEmail,
        String fromName,
        String subject,
        String bodyText
    ) {
        String[] nameParts = parseName(fromName, senderEmail);
        PublicRegistrationService.DuplicateWarningInfo dupInfo =
            PublicRegistrationService.buildDuplicateWarning(senderEmail);

        Id matchedEventId = matchEventFromText(subject, bodyText);

        String descriptionText = ('Subject: ' + subject + '\n\n' + bodyText).left(32000);

        return new Lead(
            FirstName = nameParts[0],
            LastName = nameParts[1],
            Email = senderEmail,
            Company = deriveCompany(senderEmail),
            LeadSource = EMAIL_LEAD_SOURCE,
            Status = 'Open - Not Contacted',
            Description = descriptionText,
            Event_Product__c = matchedEventId,
            Potential_Duplicate__c = dupInfo != null && dupInfo.isDuplicate,
            Duplicate_Warning__c = dupInfo != null ? dupInfo.warningText : null
        );
    }

    private static String[] parseName(String fromName, String senderEmail) {
        String cleaned = String.isNotBlank(fromName) ? fromName.trim() : '';
        if (String.isBlank(cleaned)) {
            String localPart = senderEmail.substringBefore('@').replace('.', ' ').replace('_', ' ').trim();
            cleaned = String.isNotBlank(localPart) ? localPart : 'Email Inquiry';
        }

        List<String> tokens = cleaned.split('\\s+');
        if (tokens.size() == 1) {
            return new String[]{ null, tokens[0].left(80) };
        }
        String lastName = tokens[tokens.size() - 1].left(80);
        tokens.remove(tokens.size() - 1);
        String firstName = String.join(tokens, ' ').left(40);
        return new String[]{ firstName, lastName };
    }

    private static String deriveCompany(String senderEmail) {
        String domain = senderEmail.substringAfter('@').toLowerCase();
        if (String.isBlank(domain) || FREE_EMAIL_DOMAINS.contains(domain)) {
            return 'Individual';
        }
        return domain.left(255);
    }

    private static Id matchEventFromText(String subject, String bodyText) {
        String combined = ((subject != null ? subject : '') + ' ' + (bodyText != null ? bodyText : '')).toLowerCase();
        for (Product2 ev : [
            SELECT Id, Name
            FROM Product2
            WHERE IsActive = TRUE
              AND Start_DateTime__c != NULL
            WITH SYSTEM_MODE
            ORDER BY Start_DateTime__c ASC
            LIMIT 50
        ]) {
            if (String.isNotBlank(ev.Name) && combined.contains(ev.Name.toLowerCase())) {
                return ev.Id;
            }
        }
        return null;
    }

    private static void logEmailTask(Id leadId, String subject, String bodyText) {
        Task t = new Task(
            WhoId = leadId,
            Subject = ('Inbound Email: ' + subject).left(255),
            Description = bodyText.left(32000),
            Status = 'Completed',
            Priority = 'Normal',
            ActivityDate = Date.today()
        );
        Database.insert(t, AccessLevel.SYSTEM_MODE);
    }
}
