/**
 * Hourly scheduled batch job that sends 24-hour event reminder emails
 * via EventReminderService.
 */
public without sharing class EventReminderScheduler
    implements Schedulable, Database.Batchable<SObject> {

    public static final String JOB_NAME = 'Event 24-Hour Reminder Hourly';
    public static final String CRON_HOURLY = '0 0 * * * ?';
    public static final Integer BATCH_SIZE = 50;

    /**
     * Schedules the default hourly reminder job, replacing any existing instance.
     */
    public static Id scheduleHourly() {
        return scheduleJob(JOB_NAME);
    }

    @TestVisible
    private static Id scheduleJob(String jobName) {
        for (CronTrigger existing : [
            SELECT Id
            FROM CronTrigger
            WHERE CronJobDetail.Name = :jobName
            WITH SYSTEM_MODE
        ]) {
            System.abortJob(existing.Id);
        }
        return System.schedule(jobName, CRON_HOURLY, new EventReminderScheduler());
    }

    public void execute(SchedulableContext sc) {
        Database.executeBatch(new EventReminderScheduler(), BATCH_SIZE);
    }

    public Database.QueryLocator start(Database.BatchableContext bc) {
        return EventReminderService.getReminderQueryLocator();
    }

    public void execute(Database.BatchableContext bc, List<Registration__c> scope) {
        EventReminderService.sendReminders(scope);
    }

    public void finish(Database.BatchableContext bc) {
        System.debug(LoggingLevel.INFO, 'EventReminderScheduler batch completed.');
    }
}