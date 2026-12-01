/**
 * Sends 24-hour reminder emails to Confirmed and Approved registrations
 * whose published event starts within the next 24 hours, and marks Reminder_Sent__c.
 */
public without sharing class EventReminderService {

    private static final String ORG_WIDE_EMAIL = 'workevoqdipak@gmail.com';
    private static final String EVENT_TIMEZONE = 'Asia/Kolkata';

    @TestVisible
    private static final Set<String> ELIGIBLE_STATUSES = new Set<String>{
        'Confirmed',
        'Approved'
    };


    // ==========================================
    // 1. QUERY ELIGIBLE REGISTRATIONS
    // ==========================================

    /**
     * Returns a QueryLocator for unreminded Confirmed/Approved registrations
     * on published events starting within the next 24 hours.
     */
    public static Database.QueryLocator getReminderQueryLocator() {
        Datetime nowTime = System.now();
        Datetime windowEnd = nowTime.addHours(24);

        return Database.getQueryLocator([
            SELECT Id,
                   Name,
                   Status__c,
                   Reminder_Sent__c,
                   Contact__c,
                   Contact__r.FirstName,
                   Contact__r.Email,
                   Event__c,
                   Event__r.Name,
                   Event__r.Start_DateTime__c
            FROM Registration__c
            WHERE Status__c IN :ELIGIBLE_STATUSES
              AND Reminder_Sent__c = FALSE
              AND Contact__c != NULL
              AND Contact__r.Email != NULL
              AND Event__r.Published__c = TRUE
              AND Event__r.Start_DateTime__c > :nowTime
              AND Event__r.Start_DateTime__c <= :windowEnd
            WITH SYSTEM_MODE
            ORDER BY Event__r.Start_DateTime__c ASC
        ]);
    }


    // ==========================================
    // 2. FLOW / ON-DEMAND ENTRY POINT
    // ==========================================

    /**
     * Allows Flows or admins to trigger the 24-hour reminder batch on demand.
     */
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


    // ==========================================
    // 3. SEND REMINDERS & MARK AS SENT
    // ==========================================

    /**
     * Sends 24-hour reminder emails for the given registrations and updates
     * Reminder_Sent__c = true only for emails accepted for delivery.
     */
    public static void sendReminders(List<Registration__c> registrations) {
        if (registrations == null || registrations.isEmpty()) {
            return;
        }

        Id oweId = getOrgWideEmailAddressId();

        List<Messaging.SingleEmailMessage> emails = new List<Messaging.SingleEmailMessage>();
        List<Registration__c> sentScope = new List<Registration__c>();

        for (Registration__c reg : registrations) {
            if (!isEligible(reg)) {
                continue;
            }
            emails.add(buildReminderEmail(reg, oweId));
            sentScope.add(reg);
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

        List<Registration__c> toUpdate = new List<Registration__c>();
        for (Integer i = 0; i < results.size(); i++) {
            if (results[i].isSuccess()) {
                toUpdate.add(new Registration__c(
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


    // ==========================================
    // 4. HELPERS
    // ==========================================

    private static Boolean isEligible(Registration__c reg) {
        return reg != null
            && ELIGIBLE_STATUSES.contains(reg.Status__c)
            && reg.Reminder_Sent__c != true
            && reg.Contact__c != null
            && reg.Contact__r != null
            && String.isNotBlank(reg.Contact__r.Email)
            && reg.Event__r != null;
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
        Registration__c reg,
        Id oweId
    ) {
        String greeting = String.isBlank(reg.Contact__r.FirstName)
            ? 'there'
            : reg.Contact__r.FirstName;

        String eventDate = reg.Event__r.Start_DateTime__c != null
            ? reg.Event__r.Start_DateTime__c.format('MMMM dd, yyyy hh:mm a', EVENT_TIMEZONE) + ' IST'
            : 'TBC';

        String refLine = String.isNotBlank(reg.Name)
            ? 'Booking Reference: ' + reg.Name + '\n\n'
            : '\n';

        String body =
            'Hi ' + greeting + ',\n\n' +
            'This is a friendly reminder that ' + reg.Event__r.Name + ' is less than 24 hours away!\n\n' +
            'Date and Time: ' + eventDate + '\n' +
            refLine +
            'Please keep your booking reference handy for a smooth check-in.\n\n' +
            'We look forward to seeing you there!\n\n' +
            'Warm regards,\n' +
            'The Events Team';

        Messaging.SingleEmailMessage mail = new Messaging.SingleEmailMessage();
        mail.setToAddresses(new List<String>{ reg.Contact__r.Email });
        mail.setSubject('Reminder: ' + reg.Event__r.Name + ' is in less than 24 hours!');
        mail.setPlainTextBody(body);

        if (oweId != null) {
            mail.setOrgWideEmailAddressId(oweId);
        }

        return mail;
    }
}