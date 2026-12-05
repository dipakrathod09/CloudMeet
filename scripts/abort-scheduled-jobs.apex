// Abort scheduled EventReminderScheduler jobs so its class can be redeployed
List<CronTrigger> jobs = [
    SELECT Id, CronJobDetail.Name, CronExpression
    FROM CronTrigger
    WHERE CronJobDetail.JobType = '7'
];
for (CronTrigger ct : jobs) {
    System.debug('Aborting: ' + ct.Id + ' (' + ct.CronJobDetail.Name + ')');
    System.abortJob(ct.Id);
}
System.debug('Aborted ' + jobs.size() + ' scheduled job(s)');
