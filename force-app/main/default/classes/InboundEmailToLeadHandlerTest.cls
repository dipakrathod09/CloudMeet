@IsTest
private class InboundEmailToLeadHandlerTest {

    @IsTest
    static void testCreatesLeadAndLogsTaskWithMatchedEvent() {
        Product2 ev = new Product2(
            Name = 'AI Builders Summit',
            IsActive = true,
            Published__c = true,
            Start_DateTime__c = DateTime.now().addDays(14),
            Max_Seats__c = 50,
            Ticket_Price__c = 0
        );
        insert ev;

        Messaging.InboundEmail email = new Messaging.InboundEmail();
        email.fromAddress = 'priya.sharma@acme.io';
        email.fromName = 'Priya Sharma';
        email.subject = 'Question about AI Builders Summit';
        email.plainTextBody = 'Hi team, I would like group passes for AI Builders Summit.';

        Messaging.InboundEnvelope env = new Messaging.InboundEnvelope();
        env.fromAddress = 'priya.sharma@acme.io';

        Test.startTest();
        Messaging.InboundEmailResult res =
            new InboundEmailToLeadHandler().handleInboundEmail(email, env);
        Test.stopTest();

        System.assertEquals(true, res.success, 'Inbound email should succeed');

        Lead created = [
            SELECT FirstName, LastName, Email, Company, LeadSource, Status, Event_Product__c, Potential_Duplicate__c
            FROM Lead
            WHERE Email = 'priya.sharma@acme.io'
            LIMIT 1
        ];
        System.assertEquals('Priya', created.FirstName);
        System.assertEquals('Sharma', created.LastName);
        System.assertEquals('acme.io', created.Company);
        System.assertEquals('Email', created.LeadSource);
        System.assertEquals('Open - Not Contacted', created.Status);
        System.assertEquals(ev.Id, created.Event_Product__c);
        System.assertEquals(false, created.Potential_Duplicate__c);

        List<Task> tasks = [SELECT Subject, Status FROM Task WHERE WhoId = :created.Id];
        System.assertEquals(1, tasks.size());
        System.assertEquals('Completed', tasks[0].Status);
    }

    @IsTest
    static void testFollowUpEmailAppendsTaskWithoutDuplicateLead() {
        InboundEmailToLeadHandler handler = new InboundEmailToLeadHandler();

        Messaging.InboundEmail firstEmail = new Messaging.InboundEmail();
        firstEmail.fromAddress = 'rahul@gmail.com';
        firstEmail.fromName = 'Rahul';
        firstEmail.subject = 'Initial Inquiry';
        firstEmail.plainTextBody = 'Hello, any upcoming workshops?';

        Messaging.InboundEmail secondEmail = new Messaging.InboundEmail();
        secondEmail.fromAddress = 'rahul@gmail.com';
        secondEmail.fromName = 'Rahul';
        secondEmail.subject = 'Re: Initial Inquiry';
        secondEmail.plainTextBody = 'Following up on my earlier email.';

        Messaging.InboundEnvelope env = new Messaging.InboundEnvelope();
        env.fromAddress = 'rahul@gmail.com';

        Test.startTest();
        System.assertEquals(true, handler.handleInboundEmail(firstEmail, env).success);
        System.assertEquals(true, handler.handleInboundEmail(secondEmail, env).success);
        Test.stopTest();

        List<Lead> leads = [SELECT Id, Company FROM Lead WHERE Email = 'rahul@gmail.com'];
        System.assertEquals(1, leads.size(), 'Reply thread should reuse existing open Email Lead');
        System.assertEquals('Individual', leads[0].Company);

        List<Task> tasks = [SELECT Id FROM Task WHERE WhoId = :leads[0].Id];
        System.assertEquals(2, tasks.size(), 'Both emails should be logged as completed tasks');
    }

    @IsTest
    static void testFlagsPotentialDuplicateWhenContactExists() {
        Account acc = new Account(Name = 'Duplicate Co');
        insert acc;
        Contact existingContact = new Contact(
            FirstName = 'Existing',
            LastName = 'User',
            Email = 'existing.user@example.com',
            AccountId = acc.Id
        );
        insert existingContact;

        Messaging.InboundEmail email = new Messaging.InboundEmail();
        email.fromAddress = 'existing.user@example.com';
        email.subject = 'Sponsor inquiry';
        email.htmlBody = '<p>Interested in sponsoring.</p>';

        Messaging.InboundEnvelope env = new Messaging.InboundEnvelope();
        env.fromAddress = 'existing.user@example.com';

        Test.startTest();
        Messaging.InboundEmailResult res =
            new InboundEmailToLeadHandler().handleInboundEmail(email, env);
        Test.stopTest();

        System.assertEquals(true, res.success);
        Lead created = [
            SELECT Potential_Duplicate__c, Duplicate_Warning__c
            FROM Lead
            WHERE Email = 'existing.user@example.com'
            LIMIT 1
        ];
        System.assertEquals(true, created.Potential_Duplicate__c);
        System.assertNotEquals(null, created.Duplicate_Warning__c);
    }

    @IsTest
    static void testMissingSenderFailsGracefully() {
        Messaging.InboundEmail email = new Messaging.InboundEmail();
        Messaging.InboundEnvelope env = new Messaging.InboundEnvelope();

        Messaging.InboundEmailResult res =
            new InboundEmailToLeadHandler().handleInboundEmail(email, env);
        System.assertEquals(false, res.success);
    }
}
