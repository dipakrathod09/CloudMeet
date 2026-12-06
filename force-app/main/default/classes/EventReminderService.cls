/**
 * Sends 24-hour reminder emails to Confirmed and Approved Event Opportunities
 * whose Event Product starts within the next 24 hours, and marks Reminder_Sent__c.
 */
public without sharing class EventReminderService {

    private static final String ORG_WIDE_EMAIL = 'workevoqdipak@gmail.com';
    private static final String EVENT_TIMEZONE = 'Asia/Kolkata';

    @TestVisible
    private static final Set<String> ELIGIBLE_STAGES = new Set<String>{
        'Confirmed',
        'Approved'
    };


    public static Database.QueryLocator getReminderQueryLocator() {
        Datetime nowTime = System.now();
        Datetime windowEnd = nowTime.addHours(24);
        Id eventProductRtId = PublicRegistrationService.getEventProductRecordTypeId();

        return Database.getQueryLocator([
            SELECT Id,
                   Booking_Reference__c,
                   StageName,
                   Reminder_Sent__c,
                   Attendee__c,
                   Attendee__r.FirstName,
                   Attendee__r.Email,
                   Event_Product__c,
                   Event_Product__r.Name,
                   Event_Product__r.Start_DateTime__c
            FROM Opportunity
            WHERE StageName IN :ELIGIBLE_STAGES
              AND Reminder_Sent__c = FALSE
              AND Attendee__c != NULL
              AND Attendee__r.Email != NULL
              AND Event_Product__c != NULL
              AND Event_Product__r.RecordTypeId = :eventProductRtId
              AND Event_Product__r.Published__c = TRUE
              AND Event_Product__r.Start_DateTime__c > :nowTime
              AND Event_Product__r.Start_DateTime__c <= :windowEnd
            WITH SYSTEM_MODE
            ORDER BY Event_Product__r.Start_DateTime__c ASC
        ]);
    }


    @InvocableMethod(
        label='Send 24-Hour Event Reminders'
        description='Queues a batch job to email Confirmed and Approved attendees whose event starts within 24 hours.'
    )
    public static void triggerRemindersFromFlow() {
        Database.executeBatch(
            new EventReminderScheduler(),
            EventReminderScheduler.BATCH_SIZE
        );
    }


    public static void sendReminders(List<Opportunity> opportunities) {
        if (opportunities == null || opportunities.isEmpty()) {
            return;
        }

        Id oweId = getOrgWideEmailAddressId();

        List<Messaging.SingleEmailMessage> emails = new List<Messaging.SingleEmailMessage>();
        List<Opportunity> sentScope = new List<Opportunity>();

        for (Opportunity opp : opportunities) {
            if (!isEligible(opp)) {
                continue;
            }
            emails.add(buildReminderEmail(opp, oweId));
            sentScope.add(opp);
        }

        if (emails.isEmpty()) {
            return;
        }

        Messaging.SendEmailResult[] results;
        try {
            results = Messaging.sendEmail(emails, false);
        } catch (Exception ex) {
            System.debug(
                LoggingLevel.ERROR,
                '24h reminder sendEmail failed: ' + ex.getMessage()
            );
            return;
        }

        List<Opportunity> toUpdate = new List<Opportunity>();
        for (Integer i = 0; i < results.size(); i++) {
            if (results[i].isSuccess()) {
                toUpdate.add(new Opportunity(
                    Id = sentScope[i].Id,
                    Reminder_Sent__c = true
                ));
            } else {
                for (Messaging.SendEmailError err : results[i].getErrors()) {
                    System.debug(
                        LoggingLevel.ERROR,
                        'Reminder failed for ' + sentScope[i].Id + ': ' + err.getMessage()
                    );
                }
            }
        }

        if (!toUpdate.isEmpty()) {
            Database.update(toUpdate, false, AccessLevel.SYSTEM_MODE);
        }
    }


    private static Boolean isEligible(Opportunity opp) {
        return opp != null
            && ELIGIBLE_STAGES.contains(opp.StageName)
            && opp.Reminder_Sent__c != true
            && opp.Attendee__c != null
            && opp.Attendee__r != null
            && String.isNotBlank(opp.Attendee__r.Email)
            && opp.Event_Product__r != null;
    }


    private static Id getOrgWideEmailAddressId() {
        List<OrgWideEmailAddress> owes = [
            SELECT Id
            FROM OrgWideEmailAddress
            WHERE Address = :ORG_WIDE_EMAIL
            WITH SYSTEM_MODE
            LIMIT 1
        ];
        return owes.isEmpty() ? null : owes[0].Id;
    }


    private static Messaging.SingleEmailMessage buildReminderEmail(
        Opportunity opp,
        Id oweId
    ) {
        String greeting = String.isBlank(opp.Attendee__r.FirstName)
            ? 'there'
            : opp.Attendee__r.FirstName;

        String eventDate = opp.Event_Product__r.Start_DateTime__c != null
            ? opp.Event_Product__r.Start_DateTime__c.format('MMMM dd, yyyy hh:mm a', EVENT_TIMEZONE) + ' IST'
            : 'TBC';

        String refLine = String.isNotBlank(opp.Booking_Reference__c)
            ? 'Booking Reference: ' + opp.Booking_Reference__c + '\n\n'
            : '\n';

        String body =
            'Hi ' + greeting + ',\n\n' +
            'This is a friendly reminder that ' + opp.Event_Product__r.Name + ' is less than 24 hours away!\n\n' +
            'Date and Time: ' + eventDate + '\n' +
            refLine +
            'Please keep your booking reference handy for a smooth check-in.\n\n' +
            'We look forward to seeing you there!\n\n' +
            'Warm regards,\n' +
            'The Events Team';

        Messaging.SingleEmailMessage mail = new Messaging.SingleEmailMessage();
        mail.setToAddresses(new List<String>{ opp.Attendee__r.Email });
        mail.setSubject('Reminder: ' + opp.Event_Product__r.Name + ' is in less than 24 hours!');
        mail.setPlainTextBody(body);
        mail.setHtmlBody(EventCheckInService.buildQrPassHtml(
            greeting,
            'Event Reminder: Tomorrow!',
            'This is a friendly reminder that ' + opp.Event_Product__r.Name + ' is less than 24 hours away!',
            opp.Event_Product__r.Name,
            eventDate,
            opp.Booking_Reference__c,
            'Please keep this QR pass handy for a smooth check-in.'
        ));

        if (oweId != null) {
            mail.setOrgWideEmailAddressId(oweId);
        }

        return mail;
    }
}
