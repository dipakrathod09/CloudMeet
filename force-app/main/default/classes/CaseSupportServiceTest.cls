@IsTest
private class CaseSupportServiceTest {
  @TestSetup
  static void setupData() {
    Account supportAcct = new Account(Name = 'CloudMeet Attendee Support');
    insert supportAcct;

    List<SlaProcess> slaList = [
      SELECT Id
      FROM SlaProcess
      WHERE Name = 'CloudMeet_Event_SLA' AND IsActive = TRUE
      LIMIT 1
    ];
    if (!slaList.isEmpty()) {
      Entitlement ent = new Entitlement(
        Name = 'CloudMeet Standard Support',
        AccountId = supportAcct.Id,
        SlaProcessId = slaList[0].Id,
        StartDate = Date.today().addDays(-1),
        EndDate = Date.today().addDays(365),
        Type = 'Web Support'
      );
      insert ent;
    }

    Id eventRtId = Schema.SObjectType.Product2.getRecordTypeInfosByDeveloperName()
      .get('Event')
      .getRecordTypeId();
    Product2 evt = new Product2(
      Name = 'CloudMeet Service Summit',
      RecordTypeId = eventRtId,
      IsActive = true,
      Published__c = true,
      Max_Seats__c = 50,
      Remaining_Seats__c = 49,
      Ticket_Price__c = 499,
      Start_DateTime__c = Datetime.now().addDays(5)
    );
    insert evt;

    Account attendeeAcct = new Account(Name = 'Test Attendee Corp');
    insert attendeeAcct;

    Contact con = new Contact(
      FirstName = 'Riya',
      LastName = 'Sharma',
      Email = 'riya.sharma@example.com',
      AccountId = attendeeAcct.Id
    );
    insert con;

    Id oppRtId = Schema.SObjectType.Opportunity.getRecordTypeInfosByDeveloperName()
      .get('Event_Registration')
      .getRecordTypeId();
    Opportunity opp = new Opportunity(
      Name = 'Riya Sharma - CloudMeet Service Summit',
      RecordTypeId = oppRtId,
      AccountId = attendeeAcct.Id,
      Attendee__c = con.Id,
      Event_Product__c = evt.Id,
      StageName = 'Confirmed',
      Payment_Status__c = 'Paid',
      Amount = 499,
      CloseDate = Date.today()
    );
    insert opp;
  }

  @IsTest
  static void testEmailCaseAutoLinksAndInfersCategory() {
    Opportunity opp = [
      SELECT Id, Booking_Reference__c, Event_Product__c, Attendee__c
      FROM Opportunity
      LIMIT 1
    ];

    Case emailCase = new Case(
      Subject = 'Double payment charge for ' + opp.Booking_Reference__c,
      Description = 'Razorpay deducted twice, please refund.',
      SuppliedEmail = 'someoneelse@example.com',
      Origin = 'Email'
    );

    Database.DmlOptions dmlOpts = new Database.DmlOptions();
    dmlOpts.assignmentRuleHeader.useDefaultRule = true;

    Test.startTest();
    Database.insert(emailCase, dmlOpts);
    Test.stopTest();

    Case inserted = [
      SELECT
        Booking_Reference__c,
        Case_Category__c,
        Priority,
        Opportunity__c,
        Event_Product__c,
        ContactId,
        EntitlementId,
        OwnerId
      FROM Case
      WHERE Id = :emailCase.Id
    ];
    Group payQueue = [
      SELECT Id, Name
      FROM Group
      WHERE DeveloperName = 'Payment_Support_Queue' AND Type = 'Queue'
      LIMIT 1
    ];

    System.assertEquals(
      opp.Booking_Reference__c,
      inserted.Booking_Reference__c
    );
    System.assertEquals('Payment / Refund', inserted.Case_Category__c);
    System.assertEquals('High', inserted.Priority);
    System.assertEquals(opp.Id, inserted.Opportunity__c);
    System.assertEquals(opp.Event_Product__c, inserted.Event_Product__c);
    System.assertEquals(opp.Attendee__c, inserted.ContactId);
    System.assertEquals(payQueue.Id, inserted.OwnerId);
    System.assertNotEquals(null, inserted.EntitlementId);
  }

  @IsTest
  static void testMilestonesAutoCompleteOnStatusTransition() {
    Opportunity opp = [SELECT Booking_Reference__c FROM Opportunity LIMIT 1];

    Case techCase = new Case(
      Subject = 'QR Pass broken in email',
      Description = 'Cannot scan QR code.',
      SuppliedEmail = 'riya.sharma@example.com',
      Origin = 'Web'
    );

    Database.DmlOptions dmlOpts = new Database.DmlOptions();
    dmlOpts.assignmentRuleHeader.useDefaultRule = true;
    Database.insert(techCase, dmlOpts);

    Case afterInsert = [
      SELECT Case_Category__c, EntitlementId, OwnerId, Booking_Reference__c
      FROM Case
      WHERE Id = :techCase.Id
    ];
    Group techQueue = [
      SELECT Id
      FROM Group
      WHERE DeveloperName = 'Technical_Support_Queue' AND Type = 'Queue'
      LIMIT 1
    ];
    System.assertEquals('QR Pass / Technical', afterInsert.Case_Category__c);
    System.assertEquals(techQueue.Id, afterInsert.OwnerId);
    System.assertEquals(
      opp.Booking_Reference__c,
      afterInsert.Booking_Reference__c
    );

    Test.startTest();
    techCase.Status = 'Working';
    update techCase;
    techCase.Status = 'Closed';
    update techCase;
    Test.stopTest();

    List<CaseMilestone> milestones = [
      SELECT MilestoneType.Name, CompletionDate
      FROM CaseMilestone
      WHERE CaseId = :techCase.Id
    ];
    System.assert(!milestones.isEmpty(), 'Expected SLA milestones on Case.');
    for (CaseMilestone cm : milestones) {
      System.assertNotEquals(
        null,
        cm.CompletionDate,
        'Milestone should be completed: ' + cm.MilestoneType.Name
      );
    }
  }

  @IsTest
  static void testPortalSupportIntakeAndLookup() {
    Opportunity opp = [SELECT Booking_Reference__c FROM Opportunity LIMIT 1];

    Test.startTest();
    Map<String, Object> created = CaseSupportService.createSupportCase(
      'riya.sharma@example.com',
      opp.Booking_Reference__c,
      opp.Booking_Reference__c,
      'Registration / VIP',
      'Need seat transfer',
      'Please move my seat to the afternoon track.'
    );
    List<Map<String, Object>> cases = CaseSupportService.getSupportCases(
      'riya.sharma@example.com',
      'Sharma'
    );
    Test.stopTest();

    System.assertNotEquals(null, created.get('caseNumber'));
    System.assertEquals('Registration Support', created.get('ownerName'));
    System.assertEquals(1, cases.size());
    System.assertEquals(created.get('caseNumber'), cases[0].get('caseNumber'));
  }

  @IsTest
  static void testPortalSupportRejectsUnverifiedUser() {
    Boolean threw = false;
    try {
      CaseSupportService.createSupportCase(
        'riya.sharma@example.com',
        'WRONG-TOKEN',
        null,
        'Payment / Refund',
        'Unauthorized inquiry',
        'Should fail'
      );
    } catch (AuraHandledException ex) {
      threw = true;
    }
    System.assert(
      threw,
      'Expected verification error for mismatched booking token.'
    );
  }

  @IsTest
  static void testResendQrPassQuickAction() {
    Opportunity opp = [
      SELECT Id, Booking_Reference__c
      FROM Opportunity
      LIMIT 1
    ];
    Case cWithBooking = new Case(
      Subject = 'Missing QR for ' + opp.Booking_Reference__c,
      SuppliedEmail = 'riya.sharma@example.com',
      Origin = 'Portal'
    );
    Case cWithoutBooking = new Case(
      Subject = 'General question',
      Origin = 'Web'
    );
    insert new List<Case>{ cWithBooking, cWithoutBooking };

    Test.startTest();
    List<String> outcomes = CaseSupportService.resendQrPass(
      new List<Id>{ cWithBooking.Id, cWithoutBooking.Id }
    );
    Test.stopTest();

    System.assertEquals(2, outcomes.size());
    System.assert(outcomes[0].contains('riya.sharma@example.com'));
    System.assert(outcomes[1].contains('No linked event booking'));

    Case updated = [SELECT Status FROM Case WHERE Id = :cWithBooking.Id];
    System.assertEquals('Working', updated.Status);
    System.assertEquals(
      1,
      [SELECT COUNT() FROM CaseComment WHERE ParentId = :cWithBooking.Id]
    );
  }

  @IsTest
  static void testSearchKnowledgeArticles() {
    Knowledge__kav draft = new Knowledge__kav(
      Title = 'Test QR Pass Guide',
      UrlName = 'test-qr-pass-guide',
      Summary = 'Quick guide for QR passes',
      Question__c = 'Where is my QR pass?',
      Answer__c = '<p>Check your email inbox.</p>',
      IsVisibleInPkb = true
    );
    insert draft;
    Knowledge__kav inserted = [
      SELECT KnowledgeArticleId
      FROM Knowledge__kav
      WHERE Id = :draft.Id
    ];
    insert new Knowledge__DataCategorySelection(
      ParentId = draft.Id,
      DataCategoryGroupName = 'CloudMeet_Support_Topics',
      DataCategoryName = 'Tickets_QR_Passes'
    );
    KbManagement.PublishingService.publishArticle(
      inserted.KnowledgeArticleId,
      true
    );

    Test.startTest();
    List<Map<String, Object>> allHits = CaseSupportService.searchKnowledgeArticles(
      'QR',
      null
    );
    List<Map<String, Object>> catHits = CaseSupportService.searchKnowledgeArticles(
      '',
      'QR Pass / Technical'
    );
    List<Map<String, Object>> publicHits = CaseSupportService.searchPublicFaqs(
      'QR',
      null
    );
    String publicJson = new CaseSupportService().getPublicFaqsJson();
    Test.stopTest();

    System.assert(
      !allHits.isEmpty(),
      'Expected published Knowledge article match.'
    );
    System.assert(
      !catHits.isEmpty(),
      'Expected category-filtered Knowledge match.'
    );
    System.assert(
      !publicHits.isEmpty(),
      'Expected public Knowledge FAQ match.'
    );
    System.assert(
      publicJson.contains('Test QR Pass Guide'),
      'Expected Visualforce FAQ JSON to include published public article.'
    );
  }
}
