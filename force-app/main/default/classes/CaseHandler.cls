/**
 * @description Auto-links incoming Cases (Web-to-Case, Email-to-Case, Portal) to the
 *              matching Contact, Account, Event Product, Opportunity, and Registration,
 *              infers Case Category when blank, attaches the default CloudMeet Support
 *              Entitlement, and completes SLA CaseMilestones on status transitions.
 */
public without sharing class CaseHandler {
  private static final Pattern BOOKING_REF_PATTERN = Pattern.compile(
    '(?i)\\b(BOOK-\\d+)\\b'
  );
  private static final String DEFAULT_ENTITLEMENT_NAME = 'CloudMeet Standard Support';
  private static final String FIRST_RESPONSE_MILESTONE = 'First Response to Customer';

  @TestVisible
  private static Boolean isApplying = false;

  public static void beforeInsert(List<Case> newCases) {
    if (newCases == null || newCases.isEmpty()) {
      return;
    }

    Map<Integer, String> extractedRefs = new Map<Integer, String>();
    Set<String> bookingRefs = new Set<String>();
    Set<String> suppliedEmails = new Set<String>();
    Set<Id> explicitAccountIds = new Set<Id>();

    for (Integer i = 0; i < newCases.size(); i++) {
      Case c = newCases[i];
      String ref = resolveBookingRef(c);
      if (String.isNotBlank(ref)) {
        extractedRefs.put(i, ref);
        bookingRefs.add(ref);
      }
      if (String.isNotBlank(c.SuppliedEmail)) {
        suppliedEmails.add(c.SuppliedEmail.trim().toLowerCase());
      }
      if (c.AccountId != null) {
        explicitAccountIds.add(c.AccountId);
      }
    }

    // Load matching Opportunities by Booking_Reference__c or Attendee Email
    Map<String, Opportunity> oppByRef = new Map<String, Opportunity>();
    Map<String, Opportunity> latestOppByEmail = new Map<String, Opportunity>();
    Set<Id> matchedOppIds = new Set<Id>();

    if (!bookingRefs.isEmpty() || !suppliedEmails.isEmpty()) {
      for (Opportunity opp : [
        SELECT
          Id,
          AccountId,
          Attendee__c,
          Attendee__r.Email,
          Attendee__r.AccountId,
          Booking_Reference__c,
          Event_Product__c
        FROM Opportunity
        WHERE
          (Booking_Reference__c IN :bookingRefs
          OR Attendee__r.Email IN :suppliedEmails)
          AND Event_Product__c != NULL
        WITH SYSTEM_MODE
        ORDER BY CreatedDate DESC
        LIMIT 200
      ]) {
        if (String.isNotBlank(opp.Booking_Reference__c)) {
          String key = opp.Booking_Reference__c.trim().toUpperCase();
          if (!oppByRef.containsKey(key)) {
            oppByRef.put(key, opp);
          }
        }
        if (String.isNotBlank(opp.Attendee__r?.Email)) {
          String emailKey = opp.Attendee__r.Email.trim().toLowerCase();
          if (!latestOppByEmail.containsKey(emailKey)) {
            latestOppByEmail.put(emailKey, opp);
          }
        }
        matchedOppIds.add(opp.Id);
      }
    }

    // Load matching Registration__c records keyed by Opportunity__c
    Map<Id, Registration__c> regByOppId = new Map<Id, Registration__c>();
    if (!matchedOppIds.isEmpty()) {
      for (Registration__c reg : [
        SELECT Id, Opportunity__c
        FROM Registration__c
        WHERE Opportunity__c IN :matchedOppIds
        WITH SYSTEM_MODE
        ORDER BY CreatedDate DESC
      ]) {
        if (
          reg.Opportunity__c != null &&
          !regByOppId.containsKey(reg.Opportunity__c)
        ) {
          regByOppId.put(reg.Opportunity__c, reg);
        }
      }
    }

    // Fallback Contact lookup by Email when no Opportunity or ContactId is set
    Map<String, Contact> contactByEmail = new Map<String, Contact>();
    if (!suppliedEmails.isEmpty()) {
      for (Contact con : [
        SELECT Id, Email, AccountId
        FROM Contact
        WHERE Email IN :suppliedEmails
        WITH SYSTEM_MODE
        ORDER BY CreatedDate DESC
        LIMIT 200
      ]) {
        if (String.isNotBlank(con.Email)) {
          String emailKey = con.Email.trim().toLowerCase();
          if (!contactByEmail.containsKey(emailKey)) {
            contactByEmail.put(emailKey, con);
          }
          if (con.AccountId != null) {
            explicitAccountIds.add(con.AccountId);
          }
        }
      }
    }

    for (Opportunity opp : oppByRef.values()) {
      if (opp.Attendee__r?.AccountId != null) {
        explicitAccountIds.add(opp.Attendee__r.AccountId);
      } else if (opp.AccountId != null) {
        explicitAccountIds.add(opp.AccountId);
      }
    }
    for (Opportunity opp : latestOppByEmail.values()) {
      if (opp.Attendee__r?.AccountId != null) {
        explicitAccountIds.add(opp.Attendee__r.AccountId);
      } else if (opp.AccountId != null) {
        explicitAccountIds.add(opp.AccountId);
      }
    }

    // Load active Entitlements: prefer Account-specific, fallback to CloudMeet Standard Support
    Map<Id, Entitlement> entitlementByAccountId = new Map<Id, Entitlement>();
    Entitlement defaultEntitlement;
    for (Entitlement ent : [
      SELECT Id, Name, AccountId
      FROM Entitlement
      WHERE
        Status = 'Active'
        AND (AccountId IN :explicitAccountIds
        OR Name = :DEFAULT_ENTITLEMENT_NAME)
      WITH SYSTEM_MODE
      ORDER BY CreatedDate DESC
      LIMIT 100
    ]) {
      if (
        ent.AccountId != null &&
        !entitlementByAccountId.containsKey(ent.AccountId)
      ) {
        entitlementByAccountId.put(ent.AccountId, ent);
      }
      if (ent.Name == DEFAULT_ENTITLEMENT_NAME && defaultEntitlement == null) {
        defaultEntitlement = ent;
      }
    }

    for (Integer i = 0; i < newCases.size(); i++) {
      Case c = newCases[i];
      String ref = extractedRefs.get(i);
      String emailKey = String.isNotBlank(c.SuppliedEmail)
        ? c.SuppliedEmail.trim().toLowerCase()
        : null;

      Opportunity matchedOpp = (ref != null && oppByRef.containsKey(ref))
        ? oppByRef.get(ref)
        : (emailKey != null ? latestOppByEmail.get(emailKey) : null);

      if (String.isBlank(c.Booking_Reference__c) && String.isNotBlank(ref)) {
        c.Booking_Reference__c = ref;
      }

      if (matchedOpp != null) {
        if (c.Opportunity__c == null) {
          c.Opportunity__c = matchedOpp.Id;
        }
        if (c.Event_Product__c == null && matchedOpp.Event_Product__c != null) {
          c.Event_Product__c = matchedOpp.Event_Product__c;
        }
        if (
          String.isBlank(c.Booking_Reference__c) &&
          String.isNotBlank(matchedOpp.Booking_Reference__c)
        ) {
          c.Booking_Reference__c = matchedOpp.Booking_Reference__c;
        }
        if (
          c.Registration__c == null && regByOppId.containsKey(matchedOpp.Id)
        ) {
          c.Registration__c = regByOppId.get(matchedOpp.Id).Id;
        }
        if (c.ContactId == null && matchedOpp.Attendee__c != null) {
          c.ContactId = matchedOpp.Attendee__c;
        }
        Id oppAccountId = matchedOpp.Attendee__r?.AccountId != null
          ? matchedOpp.Attendee__r.AccountId
          : matchedOpp.AccountId;
        if (c.AccountId == null && oppAccountId != null) {
          c.AccountId = oppAccountId;
        }
      }

      if (
        c.ContactId == null &&
        emailKey != null &&
        contactByEmail.containsKey(emailKey)
      ) {
        Contact con = contactByEmail.get(emailKey);
        c.ContactId = con.Id;
        if (c.AccountId == null && con.AccountId != null) {
          c.AccountId = con.AccountId;
        }
      }

      if (String.isBlank(c.Case_Category__c)) {
        c.Case_Category__c = inferCategory(c.Subject, c.Description);
      }

      if (
        c.Case_Category__c == 'Payment / Refund' &&
        (String.isBlank(c.Priority) ||
        (c.Priority == 'Medium' &&
        (c.Origin == 'Email' ||
        c.Origin == 'Web' ||
        c.Origin == 'Portal')))
      ) {
        c.Priority = 'High';
      } else if (String.isBlank(c.Priority)) {
        c.Priority = 'Medium';
      }

      if (c.EntitlementId == null) {
        Entitlement chosen = (c.AccountId != null &&
          entitlementByAccountId.containsKey(c.AccountId))
          ? entitlementByAccountId.get(c.AccountId)
          : defaultEntitlement;
        if (chosen != null) {
          c.EntitlementId = chosen.Id;
          if (c.AccountId == null) {
            c.AccountId = chosen.AccountId;
          }
        }
      }
    }
  }

  public static void beforeUpdate(List<Case> newCases, Map<Id, Case> oldMap) {
    if (
      isApplying ||
      newCases == null ||
      newCases.isEmpty() ||
      oldMap == null
    ) {
      return;
    }

    Set<Id> firstResponseCaseIds = new Set<Id>();
    Set<Id> closedCaseIds = new Set<Id>();

    for (Case newCase : newCases) {
      Case oldCase = oldMap.get(newCase.Id);
      if (oldCase == null || newCase.EntitlementId == null) {
        continue;
      }
      if (oldCase.Status == 'New' && newCase.Status != 'New') {
        firstResponseCaseIds.add(newCase.Id);
      }
      Boolean closingNow =
        (newCase.Status == 'Closed' || newCase.IsClosed) &&
        oldCase.Status != 'Closed' &&
        !oldCase.IsClosed;
      if (closingNow) {
        closedCaseIds.add(newCase.Id);
      }
    }

    if (firstResponseCaseIds.isEmpty() && closedCaseIds.isEmpty()) {
      return;
    }

    Set<Id> allCaseIds = new Set<Id>();
    allCaseIds.addAll(firstResponseCaseIds);
    allCaseIds.addAll(closedCaseIds);

    List<CaseMilestone> milestonesToComplete = new List<CaseMilestone>();
    Datetime nowTs = System.now();
    for (CaseMilestone cm : [
      SELECT Id, CaseId, MilestoneType.Name, CompletionDate
      FROM CaseMilestone
      WHERE CaseId IN :allCaseIds AND CompletionDate = NULL
      WITH SYSTEM_MODE
    ]) {
      Boolean shouldComplete =
        closedCaseIds.contains(cm.CaseId) ||
        (firstResponseCaseIds.contains(cm.CaseId) &&
        cm.MilestoneType?.Name == FIRST_RESPONSE_MILESTONE);
      if (shouldComplete) {
        cm.CompletionDate = nowTs;
        milestonesToComplete.add(cm);
      }
    }

    if (!milestonesToComplete.isEmpty()) {
      isApplying = true;
      try {
        Database.update(milestonesToComplete, false, AccessLevel.SYSTEM_MODE);
      } finally {
        isApplying = false;
      }
    }
  }

  private static String resolveBookingRef(Case c) {
    if (String.isNotBlank(c.Booking_Reference__c)) {
      Matcher directMatcher = BOOKING_REF_PATTERN.matcher(
        c.Booking_Reference__c.trim()
      );
      if (directMatcher.find()) {
        return directMatcher.group(1).toUpperCase();
      }
      return c.Booking_Reference__c.trim().toUpperCase();
    }
    String combined =
      (String.isNotBlank(c.Subject) ? c.Subject : '') +
      ' ' +
      (String.isNotBlank(c.Description) ? c.Description : '');
    Matcher m = BOOKING_REF_PATTERN.matcher(combined);
    return m.find() ? m.group(1).toUpperCase() : null;
  }

  @TestVisible
  private static String inferCategory(String subject, String description) {
    String text = ((subject != null ? subject : '') +
      ' ' +
      (description != null ? description : ''))
      .toLowerCase();
    if (
      containsAny(
        text,
        new List<String>{
          'refund',
          'payment',
          'razorpay',
          'paid',
          'charge',
          'deduct',
          'transaction',
          'invoice'
        }
      )
    ) {
      return 'Payment / Refund';
    }
    if (
      containsAny(
        text,
        new List<String>{
          'qr',
          'pass',
          'ics',
          'calendar',
          'check-in',
          'checkin',
          'scan',
          'portal',
          'captcha',
          'recaptcha',
          'error',
          'bug'
        }
      )
    ) {
      return 'QR Pass / Technical';
    }
    if (
      containsAny(
        text,
        new List<String>{
          'vip',
          'waitlist',
          'cancel',
          'seat',
          'attendee',
          'registration',
          'register',
          'transfer',
          'ticket'
        }
      )
    ) {
      return 'Registration / VIP';
    }
    return 'General Inquiry';
  }

  private static Boolean containsAny(String haystack, List<String> needles) {
    for (String needle : needles) {
      if (haystack.contains(needle)) {
        return true;
      }
    }
    return false;
  }
}
