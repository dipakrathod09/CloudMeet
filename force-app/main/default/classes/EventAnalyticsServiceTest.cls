@IsTest
private class EventAnalyticsServiceTest {
  @IsTest
  static void testGetDashboardData() {
    Id eventRtId = Schema.SObjectType.Product2
      .getRecordTypeInfosByDeveloperName()
      .get('Event')
      .getRecordTypeId();

    Product2 ev = new Product2(
      Name = 'Analytics Summit',
      RecordTypeId = eventRtId,
      IsActive = true,
      Published__c = true,
      Start_DateTime__c = DateTime.now().addDays(5),
      Max_Seats__c = 100,
      Ticket_Price__c = 499
    );
    insert ev;

    Lead l1 = new Lead(
      FirstName = 'Test',
      LastName = 'Pending',
      Email = 'pending.analytics@example.com',
      Company = 'Individual',
      LeadSource = 'Email',
      Status = 'Pending Payment',
      Event_Product__c = ev.Id
    );
    insert l1;

    Payment__c p = new Payment__c(
      Lead__c = l1.Id,
      Event_Product__c = ev.Id,
      Amount__c = 499,
      Currency_Code__c = 'INR',
      Status__c = 'Paid'
    );
    insert p;

    Test.startTest();
    EventAnalyticsService.DashboardData dash = EventAnalyticsService.getDashboardData();
    Test.stopTest();

    System.assertNotEquals(null, dash);
    System.assert(dash.totalRevenue >= 499);
    System.assert(dash.pendingPayments >= 1);
    System.assert(!dash.events.isEmpty());
    System.assert(!dash.leadSources.isEmpty());
  }

  @IsTest
  static void testPartialGroupRefundUpdatesRevenueAndRefundTotals() {
    Id eventRtId = Schema.SObjectType.Product2
      .getRecordTypeInfosByDeveloperName()
      .get('Event')
      .getRecordTypeId();
    Id oppRtId = Schema.SObjectType.Opportunity
      .getRecordTypeInfosByDeveloperName()
      .get('Event_Registration')
      .getRecordTypeId();

    Product2 ev = new Product2(
      Name = 'Partial Refund Analytics Event',
      RecordTypeId = eventRtId,
      IsActive = true,
      Published__c = true,
      Start_DateTime__c = DateTime.now().addDays(6),
      Max_Seats__c = 20,
      Ticket_Price__c = 300
    );
    insert ev;

    Payment__c groupPay = new Payment__c(
      Event_Product__c = ev.Id,
      Amount__c = 600,
      Currency_Code__c = 'INR',
      Status__c = 'Paid'
    );
    insert groupPay;

    Opportunity keptSeat = new Opportunity(
      Name = 'Kept Seat',
      RecordTypeId = oppRtId,
      Event_Product__c = ev.Id,
      Group_Payment__c = groupPay.Id,
      StageName = 'Confirmed',
      Payment_Status__c = 'Paid',
      Amount = 300,
      CloseDate = Date.today()
    );
    Opportunity refundedSeat = new Opportunity(
      Name = 'Refunded Seat',
      RecordTypeId = oppRtId,
      Event_Product__c = ev.Id,
      Group_Payment__c = groupPay.Id,
      StageName = 'Confirmed',
      Payment_Status__c = 'Paid',
      Amount = 300,
      CloseDate = Date.today()
    );
    insert new List<Opportunity>{ keptSeat, refundedSeat };
    refundedSeat.StageName = 'Closed Lost';
    refundedSeat.Payment_Status__c = 'Refunded';
    update refundedSeat;

    Test.startTest();
    EventAnalyticsService.DashboardData dash = EventAnalyticsService.getDashboardData();
    Test.stopTest();

    System.assertEquals(
      300,
      dash.totalRevenue,
      'Net revenue must subtract partial group refund.'
    );
    System.assertEquals(
      300,
      dash.totalRefunded,
      'Partial group refund must appear in totalRefunded.'
    );
  }
}
