/**
 * @description Real-time analytics service for the Event Organizer Analytics Dashboard.
 */
public with sharing class EventAnalyticsService {
  public class DashboardData {
    @AuraEnabled
    public Decimal totalRevenue = 0;
    @AuraEnabled
    public Decimal totalRefunded = 0;
    @AuraEnabled
    public Integer paidRegistrations = 0;
    @AuraEnabled
    public Integer confirmedSeats = 0;
    @AuraEnabled
    public Integer checkedInCount = 0;
    @AuraEnabled
    public Integer pendingPayments = 0;
    @AuraEnabled
    public Integer pendingVipApprovals = 0;
    @AuraEnabled
    public List<EventStat> events = new List<EventStat>();
    @AuraEnabled
    public List<SourceStat> leadSources = new List<SourceStat>();
  }

  public class EventStat {
    @AuraEnabled
    public Id eventId;
    @AuraEnabled
    public String name;
    @AuraEnabled
    public Datetime startDate;
    @AuraEnabled
    public Decimal ticketPrice;
    @AuraEnabled
    public Decimal maxSeats;
    @AuraEnabled
    public Decimal remainingSeats;
    @AuraEnabled
    public Decimal filledPercent;
    @AuraEnabled
    public Integer checkedInCount;
    @AuraEnabled
    public Integer confirmedCount;
  }

  public class SourceStat {
    @AuraEnabled
    public String source;
    @AuraEnabled
    public Integer leadCount;
    @AuraEnabled
    public Integer convertedCount;
  }

  @AuraEnabled(cacheable=true)
  public static DashboardData getDashboardData() {
    DashboardData data = new DashboardData();

    // 1. Payments (Captured vs Refunded)
    for (AggregateResult ar : [
      SELECT Status__c status, COUNT(Id) cnt, SUM(Amount__c) amt
      FROM Payment__c
      WITH USER_MODE
      GROUP BY Status__c
    ]) {
      String status = (String) ar.get('status');
      Integer cnt = Integer.valueOf(ar.get('cnt'));
      Decimal amt = (Decimal) ar.get('amt');
      if (amt == null)
        amt = 0;

      if (status == 'Paid') {
        data.totalRevenue += amt;
        data.paidRegistrations += cnt;
      } else if (status == 'Refunded') {
        data.totalRefunded += amt;
      }
    }

    // Include partial group refunds where parent Payment__c remains 'Paid'
    Decimal partialRefundTotal = 0;
    for (AggregateResult ar : [
      SELECT SUM(Amount) amt
      FROM Opportunity
      WHERE
        Payment_Status__c = 'Refunded'
        AND StageName = 'Closed Lost'
        AND Group_Payment__c != NULL
        AND Group_Payment__r.Status__c = 'Paid'
      WITH USER_MODE
    ]) {
      Decimal amt = (Decimal) ar.get('amt');
      if (amt != null) {
        partialRefundTotal += amt;
      }
    }
    data.totalRefunded += partialRefundTotal;
    data.totalRevenue = Math.max(0, data.totalRevenue - partialRefundTotal);

    // 2. Confirmed & Checked-In Opportunities per Event (AggregateResult avoids 2,000-row cap)
    Map<Id, Integer> confirmedByEvent = new Map<Id, Integer>();
    Map<Id, Integer> checkedInByEvent = new Map<Id, Integer>();
    for (AggregateResult ar : [
      SELECT Event_Product__c eventId, Checked_In__c checkedIn, COUNT(Id) cnt
      FROM Opportunity
      WHERE StageName IN ('Confirmed', 'Approved') AND Event_Product__c != NULL
      WITH USER_MODE
      GROUP BY Event_Product__c, Checked_In__c
    ]) {
      Id eventId = (Id) ar.get('eventId');
      Boolean checkedIn = (Boolean) ar.get('checkedIn') == true;
      Integer cnt = Integer.valueOf(ar.get('cnt'));

      data.confirmedSeats += cnt;
      confirmedByEvent.put(
        eventId,
        (confirmedByEvent.containsKey(eventId)
          ? confirmedByEvent.get(eventId)
          : 0) + cnt
      );
      if (checkedIn) {
        data.checkedInCount += cnt;
        checkedInByEvent.put(
          eventId,
          (checkedInByEvent.containsKey(eventId)
            ? checkedInByEvent.get(eventId)
            : 0) + cnt
        );
      }
    }

    // 3. Events
    for (Product2 ev : [
      SELECT
        Id,
        Name,
        Start_DateTime__c,
        Ticket_Price__c,
        Max_Seats__c,
        Remaining_Seats__c
      FROM Product2
      WHERE RecordType.DeveloperName = 'Event' AND IsActive = TRUE
      WITH USER_MODE
      ORDER BY Start_DateTime__c DESC
      LIMIT 50
    ]) {
      EventStat es = new EventStat();
      es.eventId = ev.Id;
      es.name = ev.Name;
      es.startDate = ev.Start_DateTime__c;
      es.ticketPrice = ev.Ticket_Price__c != null ? ev.Ticket_Price__c : 0;
      es.maxSeats = ev.Max_Seats__c != null ? ev.Max_Seats__c : 0;
      es.remainingSeats = ev.Remaining_Seats__c != null
        ? ev.Remaining_Seats__c
        : 0;
      es.filledPercent = es.maxSeats > 0
        ? (((es.maxSeats - es.remainingSeats) / es.maxSeats) * 100).setScale(1)
        : 0;
      es.confirmedCount = confirmedByEvent.containsKey(ev.Id)
        ? confirmedByEvent.get(ev.Id)
        : 0;
      es.checkedInCount = checkedInByEvent.containsKey(ev.Id)
        ? checkedInByEvent.get(ev.Id)
        : 0;
      data.events.add(es);
    }

    // 4. Leads by Source & Pending Actions (AggregateResult avoids 2,000-row cap)
    for (AggregateResult ar : [
      SELECT Status status, COUNT(Id) cnt
      FROM Lead
      WHERE Status IN ('Pending Payment', 'Pending VIP Approval')
      WITH USER_MODE
      GROUP BY Status
    ]) {
      String status = (String) ar.get('status');
      Integer cnt = Integer.valueOf(ar.get('cnt'));
      if (status == 'Pending Payment') {
        data.pendingPayments = cnt;
      } else if (status == 'Pending VIP Approval') {
        data.pendingVipApprovals = cnt;
      }
    }

    Map<String, SourceStat> bySource = new Map<String, SourceStat>();
    for (AggregateResult ar : [
      SELECT LeadSource src, IsConverted conv, COUNT(Id) cnt
      FROM Lead
      WITH USER_MODE
      GROUP BY LeadSource, IsConverted
    ]) {
      String rawSrc = (String) ar.get('src');
      String src = String.isNotBlank(rawSrc) ? rawSrc : 'Other';
      Boolean isConverted = (Boolean) ar.get('conv') == true;
      Integer cnt = Integer.valueOf(ar.get('cnt'));

      if (!bySource.containsKey(src)) {
        SourceStat ss = new SourceStat();
        ss.source = src;
        ss.leadCount = 0;
        ss.convertedCount = 0;
        bySource.put(src, ss);
      }
      SourceStat stat = bySource.get(src);
      stat.leadCount += cnt;
      if (isConverted) {
        stat.convertedCount += cnt;
      }
    }
    data.leadSources.addAll(bySource.values());

    return data;
  }
}
