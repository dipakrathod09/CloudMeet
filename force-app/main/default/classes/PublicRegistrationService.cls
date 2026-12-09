public without sharing class PublicRegistrationService {
  private static final String CONFIRMED_STAGE = 'Confirmed';
  private static final String PENDING_STAGE = 'Pending Approval';
  private static final String APPROVED_STAGE = 'Approved';
  @TestVisible
  private static final String WAITLIST_LEAD_SOURCE = 'Event Waitlist';
  @TestVisible
  private static final String VIP_REJECTED_LEAD_SOURCE = 'VIP Rejected';
  @TestVisible
  private static final String OUTREACH_CAMPAIGN_NAME = 'Future Event Outreach';
  private static final String OPEN_LEAD_STATUS = 'Open - Not Contacted';
  private static final String CONTACTED_LEAD_STATUS = 'Working - Contacted';
  private static final Integer DEFAULT_DISCOVERY_WINDOW_MONTHS = 4;
  private static final Integer DEFAULT_MAX_GROUP_SIZE = 5;
  private static final Integer DEFAULT_MAX_REGISTRATIONS_PER_EMAIL = 5;
  private static final String DEFAULT_SENDER_EMAIL = 'workevoqdipak@gmail.com';
  @TestVisible
  private static Integer discoveryWindowMonthsOverride;
  @TestVisible
  private static Integer maxGroupSizeOverride;
  @TestVisible
  private static Integer maxRegistrationsPerEmailOverride;
  @TestVisible
  private static Boolean useFlowEmailRelayOverride;
  private static final Set<String> ACTIVE_BOOKING_STAGES = new Set<String>{
    CONFIRMED_STAGE,
    PENDING_STAGE,
    APPROVED_STAGE
  };

  public class DuplicateWarningInfo {
    public Boolean isDuplicate = false;
    public String warningText;
  }

  private static Database.DmlOptions allowDuplicateDmlOptions() {
    Database.DmlOptions dmlOpts = new Database.DmlOptions();
    dmlOpts.DuplicateRuleHeader.allowSave = true;
    dmlOpts.optAllOrNone = true;
    return dmlOpts;
  }

  public static DuplicateWarningInfo buildDuplicateWarning(String email) {
    if (String.isBlank(email)) {
      return new DuplicateWarningInfo();
    }
    String normalizedEmail = email.trim().toLowerCase();
    Map<String, DuplicateWarningInfo> warningsByEmail = buildDuplicateWarnings(
      new Set<String>{ normalizedEmail }
    );
    return warningsByEmail.containsKey(normalizedEmail)
      ? warningsByEmail.get(normalizedEmail)
      : new DuplicateWarningInfo();
  }

  public static Map<String, DuplicateWarningInfo> buildDuplicateWarnings(
    Set<String> emails
  ) {
    Map<String, DuplicateWarningInfo> result = new Map<String, DuplicateWarningInfo>();
    if (emails == null || emails.isEmpty()) {
      return result;
    }

    Map<String, Integer> contactCounts = new Map<String, Integer>();
    for (Contact c : [
      SELECT Email
      FROM Contact
      WHERE Email IN :emails
      WITH SYSTEM_MODE
    ]) {
      if (String.isNotBlank(c.Email)) {
        String key = c.Email.trim().toLowerCase();
        contactCounts.put(
          key,
          (contactCounts.containsKey(key) ? contactCounts.get(key) : 0) + 1
        );
      }
    }

    Map<String, Integer> leadCounts = new Map<String, Integer>();
    for (Lead l : [
      SELECT Email
      FROM Lead
      WHERE Email IN :emails AND IsConverted = FALSE
      WITH SYSTEM_MODE
    ]) {
      if (String.isNotBlank(l.Email)) {
        String key = l.Email.trim().toLowerCase();
        leadCounts.put(
          key,
          (leadCounts.containsKey(key) ? leadCounts.get(key) : 0) + 1
        );
      }
    }

    for (String emailKey : emails) {
      Integer cCount = contactCounts.containsKey(emailKey)
        ? contactCounts.get(emailKey)
        : 0;
      Integer lCount = leadCounts.containsKey(emailKey)
        ? leadCounts.get(emailKey)
        : 0;
      DuplicateWarningInfo info = new DuplicateWarningInfo();
      if (cCount > 0 || lCount > 0) {
        info.isDuplicate = true;
        info.warningText = ('Matching email exists in CRM (' +
          cCount +
          ' Contact(s), ' +
          lCount +
          ' open Lead(s)). Review & merge if needed.')
          .left(255);
      }
      result.put(emailKey, info);
    }
    return result;
  }

  // ==========================================
  // 0. RECORD TYPE & PRICEBOOK HELPERS
  // ==========================================

  public static Id getEventProductRecordTypeId() {
    Map<String, Schema.RecordTypeInfo> infos = Schema.SObjectType.Product2.getRecordTypeInfosByDeveloperName();
    return infos.containsKey('Event')
      ? infos.get('Event').getRecordTypeId()
      : null;
  }

  public static Id getEventRegistrationRecordTypeId() {
    Map<String, Schema.RecordTypeInfo> infos = Schema.SObjectType.Opportunity.getRecordTypeInfosByDeveloperName();
    return infos.containsKey('Event_Registration')
      ? infos.get('Event_Registration').getRecordTypeId()
      : null;
  }

  public static PricebookEntry ensureStandardPricebookEntry(Id productId) {
    Id stdPbId = getStandardPricebookIdSafe();
    if (stdPbId == null) {
      return null;
    }

    List<PricebookEntry> entries = [
      SELECT Id, Pricebook2Id, UnitPrice
      FROM PricebookEntry
      WHERE
        Product2Id = :productId
        AND Pricebook2Id = :stdPbId
        AND IsActive = TRUE
      WITH SYSTEM_MODE
      LIMIT 1
    ];
    if (!entries.isEmpty()) {
      return entries[0];
    }

    PricebookEntry pbe = new PricebookEntry(
      Pricebook2Id = stdPbId,
      Product2Id = productId,
      UnitPrice = 0,
      IsActive = true
    );
    insert as system pbe;
    return pbe;
  }

  private static Id getStandardPricebookIdSafe() {
    if (Test.isRunningTest()) {
      return Test.getStandardPricebookId();
    }
    List<Pricebook2> stdPbs = [
      SELECT Id, IsActive
      FROM Pricebook2
      WHERE IsStandard = TRUE
      WITH SYSTEM_MODE
      LIMIT 1
    ];
    if (stdPbs.isEmpty()) {
      return null;
    }
    if (!stdPbs[0].IsActive) {
      stdPbs[0].IsActive = true;
      update as system stdPbs[0];
    }
    return stdPbs[0].Id;
  }

  // ==========================================
  // 1. FETCH UPCOMING EVENTS (PUBLIC)
  // ==========================================

  public static Integer getDiscoveryWindowMonths() {
    if (
      discoveryWindowMonthsOverride != null &&
      discoveryWindowMonthsOverride > 0
    ) {
      return discoveryWindowMonthsOverride;
    }
    Event_Settings__mdt cfg = Event_Settings__mdt.getInstance('Default');
    if (
      cfg != null &&
      cfg.Discovery_Window_Months__c != null &&
      cfg.Discovery_Window_Months__c > 0
    ) {
      return cfg.Discovery_Window_Months__c.intValue();
    }
    return DEFAULT_DISCOVERY_WINDOW_MONTHS;
  }

  public static String getPortalBaseUrl() {
    Event_Settings__mdt cfg = Event_Settings__mdt.getInstance('Default');
    if (cfg != null && String.isNotBlank(cfg.Portal_Base_URL__c)) {
      return cfg.Portal_Base_URL__c.trim();
    }
    return '';
  }

  public static Boolean isFlowEmailRelayEnabled() {
    if (useFlowEmailRelayOverride != null) {
      return useFlowEmailRelayOverride;
    }
    if (Test.isRunningTest()) {
      return false;
    }
    Event_Settings__mdt cfg = Event_Settings__mdt.getInstance('Default');
    return cfg != null && cfg.Use_Flow_Email_Relay__c == true;
  }

  /**
   * Dispatches outbound emails through CloudMeet_Email__e -> Send_CloudMeet_Email Flow
   * (DailyWorkflowEmails pool) when enabled, or falls back to Apex Messaging.sendEmail.
   */
  public static List<Boolean> dispatchEmails(
    List<Messaging.SingleEmailMessage> mails
  ) {
    List<Boolean> outcomes = new List<Boolean>();
    if (mails == null || mails.isEmpty()) {
      return outcomes;
    }
    if (!isFlowEmailRelayEnabled()) {
      Messaging.SendEmailResult[] results = Messaging.sendEmail(mails, false);
      for (Messaging.SendEmailResult res : results) {
        Boolean ok = res.isSuccess();
        if (!ok && res.getErrors() != null && !res.getErrors().isEmpty()) {
          Boolean onlyOrgLimit = Test.isRunningTest();
          for (Messaging.SendEmailError err : res.getErrors()) {
            System.debug(
              LoggingLevel.ERROR,
              'Email error: ' + err.getMessage()
            );
            if (
              err.getStatusCode() !=
              System.StatusCode.SINGLE_EMAIL_LIMIT_EXCEEDED
            ) {
              onlyOrgLimit = false;
            }
          }
          if (onlyOrgLimit) {
            ok = true;
          }
        }
        outcomes.add(ok);
      }
      return outcomes;
    }

    // Flow emailSimple runs without attachments so deliveries count against DailyWorkflowEmails.
    List<CloudMeet_Email__e> events = new List<CloudMeet_Email__e>();
    List<Integer> eventToMailIndex = new List<Integer>();
    for (Integer i = 0; i < mails.size(); i++) {
      outcomes.add(false);
      Messaging.SingleEmailMessage mail = mails[i];
      if (
        mail == null ||
        mail.getToAddresses() == null ||
        mail.getToAddresses().isEmpty()
      ) {
        continue;
      }
      String toAddr = String.join(mail.getToAddresses(), ',').left(255);
      String body = String.isNotBlank(mail.getHtmlBody())
        ? mail.getHtmlBody()
        : (String.isNotBlank(mail.getPlainTextBody())
            ? mail.getPlainTextBody().escapeHtml4().replace('\n', '<br/>')
            : '');
      events.add(
        new CloudMeet_Email__e(
          ToAddress__c = toAddr,
          SenderAddress__c = DEFAULT_SENDER_EMAIL,
          Subject__c = String.isNotBlank(mail.getSubject())
            ? mail.getSubject().left(255)
            : '(No Subject)',
          Body__c = body.left(131072)
        )
      );
      eventToMailIndex.add(i);
    }

    if (!events.isEmpty()) {
      List<Database.SaveResult> publishResults = EventBus.publish(events);
      for (Integer j = 0; j < publishResults.size(); j++) {
        Database.SaveResult sr = publishResults[j];
        if (sr.isSuccess()) {
          outcomes[eventToMailIndex[j]] = true;
        } else {
          for (Database.Error err : sr.getErrors()) {
            System.debug(
              LoggingLevel.ERROR,
              'Flow email publish error: ' + err.getMessage()
            );
          }
        }
      }
    }
    return outcomes;
  }

  public static Integer getMaxGroupSize() {
    if (maxGroupSizeOverride != null && maxGroupSizeOverride > 0) {
      return maxGroupSizeOverride;
    }
    Event_Settings__mdt cfg = Event_Settings__mdt.getInstance('Default');
    if (
      cfg != null &&
      cfg.Max_Group_Size__c != null &&
      cfg.Max_Group_Size__c > 0
    ) {
      return cfg.Max_Group_Size__c.intValue();
    }
    return DEFAULT_MAX_GROUP_SIZE;
  }

  public static Integer getMaxRegistrationsPerEmail() {
    if (
      maxRegistrationsPerEmailOverride != null &&
      maxRegistrationsPerEmailOverride > 0
    ) {
      return maxRegistrationsPerEmailOverride;
    }
    Event_Settings__mdt cfg = Event_Settings__mdt.getInstance('Default');
    if (
      cfg != null &&
      cfg.Max_Registrations_Per_Email__c != null &&
      cfg.Max_Registrations_Per_Email__c > 0
    ) {
      return cfg.Max_Registrations_Per_Email__c.intValue();
    }
    return DEFAULT_MAX_REGISTRATIONS_PER_EMAIL;
  }

  @AuraEnabled(cacheable=true)
  public static Map<String, Integer> getPortalConfig() {
    return new Map<String, Integer>{
      'maxGroupSize' => getMaxGroupSize(),
      'maxPerEmail' => getMaxRegistrationsPerEmail()
    };
  }

  public static List<Map<String, String>> parseAttendees(
    Map<String, Object> data
  ) {
    List<Map<String, String>> attendees = new List<Map<String, String>>();
    if (data == null) {
      return attendees;
    }

    String primaryEmail = getText(data, 'email').toLowerCase();
    String primaryPhone = getText(data, 'phone');
    String primaryCompany = getText(data, 'company');
    String primaryTitle = getText(data, 'jobTitle');
    String primaryQual = getText(data, 'qualification');
    String primaryExp = getText(data, 'yearsOfExperience');

    attendees.add(
      new Map<String, String>{
        'firstName' => getText(data, 'firstName'),
        'lastName' => getText(data, 'lastName'),
        'email' => primaryEmail,
        'phone' => primaryPhone,
        'company' => primaryCompany,
        'jobTitle' => primaryTitle,
        'qualification' => primaryQual,
        'yearsOfExperience' => primaryExp
      }
    );

    Object rawExtra = data.get('additionalAttendees');
    List<Object> extraList = new List<Object>();
    if (rawExtra instanceof List<Object>) {
      extraList = (List<Object>) rawExtra;
    } else if (
      rawExtra instanceof String && String.isNotBlank((String) rawExtra)
    ) {
      extraList = (List<Object>) JSON.deserializeUntyped((String) rawExtra);
    }

    for (Object item : extraList) {
      Map<String, Object> guest;
      if (item instanceof Map<String, Object>) {
        guest = (Map<String, Object>) item;
      } else if (item instanceof Map<Object, Object>) {
        guest = new Map<String, Object>();
        Map<Object, Object> rawGuest = (Map<Object, Object>) item;
        for (Object k : rawGuest.keySet()) {
          if (k != null) {
            guest.put(String.valueOf(k), rawGuest.get(k));
          }
        }
      } else {
        continue;
      }
      String fName = getText(guest, 'firstName');
      String lName = getText(guest, 'lastName');
      String gEmail = getText(guest, 'email').toLowerCase();

      if (
        String.isBlank(fName) ||
        fName.length() > 40 ||
        String.isBlank(lName) ||
        lName.length() > 80 ||
        String.isBlank(gEmail) ||
        gEmail.length() > 80 ||
        !Pattern.matches('^[^\\s@]+@[^\\s@]+\\.[^\\s@]+$', gEmail)
      ) {
        throw new AuraHandledException(
          'Enter valid First Name, Last Name, and Email for every attendee.'
        );
      }

      String gPhone = getText(guest, 'phone');
      String gCompany = getText(guest, 'company');
      String gTitle = getText(guest, 'jobTitle');
      String gQual = getText(guest, 'qualification');
      String gExp = getText(guest, 'yearsOfExperience');

      attendees.add(
        new Map<String, String>{
          'firstName' => fName,
          'lastName' => lName,
          'email' => gEmail,
          'phone' => String.isNotBlank(gPhone) ? gPhone : primaryPhone,
          'company' => String.isNotBlank(gCompany) ? gCompany : primaryCompany,
          'jobTitle' => String.isNotBlank(gTitle) ? gTitle : primaryTitle,
          'qualification' => String.isNotBlank(gQual) ? gQual : primaryQual,
          'yearsOfExperience' => String.isNotBlank(gExp) ? gExp : primaryExp
        }
      );
    }

    if (attendees.size() > getMaxGroupSize()) {
      throw new AuraHandledException(
        'You can register at most ' +
          getMaxGroupSize() +
          ' people per group booking.'
      );
    }

    String seatCountStr = getText(data, 'seatCount');
    if (
      String.isNotBlank(seatCountStr) &&
      Pattern.matches('^[0-9]{1,2}$', seatCountStr) &&
      Integer.valueOf(seatCountStr) != attendees.size()
    ) {
      throw new AuraHandledException(
        'Attendee details must be filled for all ' +
          seatCountStr +
          ' selected seats.'
      );
    }

    return attendees;
  }

  public static Boolean exceedsPerEmailCap(
    Id productId,
    List<Map<String, String>> attendees
  ) {
    if (productId == null || attendees == null || attendees.isEmpty()) {
      return false;
    }

    Map<String, Integer> requestedCounts = new Map<String, Integer>();
    for (Map<String, String> att : attendees) {
      String attEmail = att.get('email');
      if (String.isNotBlank(attEmail)) {
        requestedCounts.put(
          attEmail,
          (requestedCounts.containsKey(attEmail)
            ? requestedCounts.get(attEmail)
            : 0) + 1
        );
      }
    }

    Map<String, Integer> existingCounts = new Map<String, Integer>();
    for (AggregateResult ar : [
      SELECT Attendee__r.Email emailVal, COUNT(Id) cnt
      FROM Opportunity
      WHERE
        Event_Product__c = :productId
        AND Attendee__r.Email IN :requestedCounts.keySet()
        AND StageName IN :ACTIVE_BOOKING_STAGES
      WITH SYSTEM_MODE
      GROUP BY Attendee__r.Email
    ]) {
      String foundEmail = String.valueOf(ar.get('emailVal'))
        .trim()
        .toLowerCase();
      existingCounts.put(foundEmail, Integer.valueOf(ar.get('cnt')));
    }

    Integer maxPerEmail = getMaxRegistrationsPerEmail();
    for (String attEmail : requestedCounts.keySet()) {
      Integer existing = existingCounts.containsKey(attEmail)
        ? existingCounts.get(attEmail)
        : 0;
      if ((existing + requestedCounts.get(attEmail)) > maxPerEmail) {
        return true;
      }
    }

    return false;
  }

  public static String resolveGroupKey(Map<String, Object> data) {
    String clientKey = data != null ? getText(data, 'groupKey') : '';
    if (String.isNotBlank(clientKey)) {
      return clientKey.left(64);
    }
    return ('CMGRP-' +
      String.valueOf(System.now().getTime()) +
      '-' +
      Math.abs(Crypto.getRandomInteger()))
      .left(64);
  }

  @AuraEnabled(cacheable=true)
  public static List<Product2> getOpenEvents() {
    Datetime startTime = System.now();
    Datetime endTime = startTime.addMonths(getDiscoveryWindowMonths());
    Id eventRtId = getEventProductRecordTypeId();

    return [
      SELECT
        Id,
        Name,
        Family,
        Description,
        Start_DateTime__c,
        Max_Seats__c,
        Remaining_Seats__c,
        Allow_Special_Requests__c,
        Ticket_Price__c
      FROM Product2
      WHERE
        RecordTypeId = :eventRtId
        AND Published__c = TRUE
        AND Start_DateTime__c >= :startTime
        AND Start_DateTime__c <= :endTime
      WITH SYSTEM_MODE
      ORDER BY Start_DateTime__c ASC
      LIMIT 200
    ];
  }

  // ==========================================
  // 2. CHECK EXISTING REGISTRATIONS BY EMAIL
  // ==========================================

  @AuraEnabled
  public static List<Id> getRegisteredEventIds(String email) {
    if (String.isBlank(email)) {
      return new List<Id>();
    }

    String normalizedEmail = email.trim().toLowerCase();

    List<Opportunity> bookedOpps = [
      SELECT Event_Product__c
      FROM Opportunity
      WHERE
        Attendee__r.Email = :normalizedEmail
        AND Event_Product__c != NULL
        AND StageName IN :ACTIVE_BOOKING_STAGES
      WITH SYSTEM_MODE
    ];

    List<Id> productIds = new List<Id>();
    for (Opportunity opp : bookedOpps) {
      productIds.add(opp.Event_Product__c);
    }
    return productIds;
  }

  public static Map<String, Object> getPaymentStatus(String paymentLinkId) {
    if (String.isBlank(paymentLinkId)) {
      throw new AuraHandledException('Payment link ID is required.');
    }

    List<Payment__c> payments = [
      SELECT
        Id,
        Status__c,
        Opportunity__c,
        Opportunity__r.Booking_Reference__c,
        Opportunity__r.Event_Product__r.Name,
        Opportunity__r.Event_Product__r.Start_DateTime__c,
        Lead__r.Group_Seat_Count__c,
        Payment_URL__c
      FROM Payment__c
      WHERE Razorpay_Payment_Link_Id__c = :paymentLinkId
      WITH SYSTEM_MODE
      LIMIT 1
    ];

    Map<String, Object> result = new Map<String, Object>();

    if (payments.isEmpty()) {
      result.put('status', 'NOT_FOUND');
      result.put('message', 'Payment record not found');
      return result;
    }

    Payment__c payment = payments[0];

    if (payment.Status__c == 'Paid' && payment.Opportunity__c != null) {
      return buildConfirmedResultMap(payment);
    } else if (
      payment.Status__c == 'Refunded' ||
      payment.Status__c == 'Refund Required'
    ) {
      result.put('status', 'REFUNDED');
      result.put('message', 'Event sold out - Refund initiated');
    } else if (payment.Status__c == 'Expired') {
      result.put('status', 'EXPIRED');
      result.put('message', 'Payment link has expired');
    } else if (payment.Status__c == 'Failed') {
      result.put('status', 'FAILED');
      result.put('message', 'Payment failed - Please try again');
    } else {
      result.put('status', 'PENDING');
      result.put('message', 'Payment is being processed');
      result.put('paymentUrl', payment.Payment_URL__c);
    }

    return result;
  }

  private static Map<String, Object> buildConfirmedResultMap(
    Payment__c payment
  ) {
    Map<String, Object> result = new Map<String, Object>();
    result.put('status', 'CONFIRMED');
    result.put('message', 'Payment successful - Registration confirmed');
    result.put(
      'bookingReference',
      payment.Opportunity__r?.Booking_Reference__c
    );
    result.put('eventName', payment.Opportunity__r?.Event_Product__r?.Name);
    if (payment.Opportunity__r?.Event_Product__r?.Start_DateTime__c != null) {
      result.put(
        'eventDate',
        payment.Opportunity__r.Event_Product__r.Start_DateTime__c.format(
          'MMMM dd, yyyy hh:mm a',
          'Asia/Kolkata'
        ) + ' IST'
      );
      result.put(
        'eventStartIso',
        payment.Opportunity__r.Event_Product__r.Start_DateTime__c
      );
    }

    List<Map<String, String>> groupAttendees = new List<Map<String, String>>();
    for (Opportunity groupOpp : [
      SELECT Booking_Reference__c, Attendee__r.FirstName, Attendee__r.LastName
      FROM Opportunity
      WHERE Group_Payment__c = :payment.Id OR Id = :payment.Opportunity__c
      WITH SYSTEM_MODE
      ORDER BY CreatedDate ASC
    ]) {
      String fullName =
        (String.isNotBlank(groupOpp.Attendee__r?.FirstName)
          ? groupOpp.Attendee__r.FirstName + ' '
          : '') +
        (String.isNotBlank(groupOpp.Attendee__r?.LastName)
          ? groupOpp.Attendee__r.LastName
          : 'Attendee');
      groupAttendees.add(
        new Map<String, String>{
          'name' => fullName.trim(),
          'bookingReference' => groupOpp.Booking_Reference__c
        }
      );
    }
    result.put('attendees', groupAttendees);
    result.put('seatCount', groupAttendees.size());
    return result;
  }

  // ==========================================
  // 2B. CHECKOUT ORDER CREATION & CONFIRMATION
  // ==========================================

  public static String signCheckoutToken(Id leadId, String groupKey) {
    if (leadId == null || String.isBlank(groupKey)) {
      return null;
    }
    String secret = getCheckoutTokenSecret();
    Blob mac = Crypto.generateMac(
      'hmacSHA256',
      Blob.valueOf(String.valueOf(leadId) + '|' + groupKey.trim()),
      Blob.valueOf(secret)
    );
    return EncodingUtil.convertToHex(mac);
  }

  public static String buildPortalCheckoutUrl(Id leadId, String groupKey) {
    String baseUrl = getPortalBaseUrl();
    String token = signCheckoutToken(leadId, groupKey);
    if (String.isBlank(baseUrl) || String.isBlank(token)) {
      return null;
    }
    String sep = baseUrl.contains('?') ? '&' : '?';
    return baseUrl +
      sep +
      'checkoutLeadId=' +
      EncodingUtil.urlEncode(String.valueOf(leadId), 'UTF-8') +
      '&groupKey=' +
      EncodingUtil.urlEncode(groupKey, 'UTF-8') +
      '&token=' +
      EncodingUtil.urlEncode(token, 'UTF-8');
  }

  public static Boolean verifyCheckoutToken(
    Id leadId,
    String groupKey,
    String token
  ) {
    if (leadId == null || String.isBlank(groupKey) || String.isBlank(token)) {
      return false;
    }
    String expected = signCheckoutToken(leadId, groupKey);
    return String.isNotBlank(expected) &&
      expected.equalsIgnoreCase(token.trim());
  }

  private static String getCheckoutTokenSecret() {
    Razorpay_Settings__mdt cfg = RazorpayService.getRazorpaySettings();
    if (cfg != null && String.isNotBlank(cfg.Web__c)) {
      return cfg.Web__c;
    }
    if (Test.isRunningTest()) {
      return 'cloudmeet-test-checkout-key';
    }
    throw new AuraHandledException('Checkout configuration missing.');
  }

  /**
   * Creates a Razorpay Order synchronously for the in-page Checkout Modal (no redirect).
   * Falls back cleanly to Payment_Link_Request__e if Key_Id__c is unset or callout fails.
   */
  @AuraEnabled
  public static Map<String, Object> createCheckoutOrder(
    String leadId,
    String groupKey,
    String checkoutToken
  ) {
    if (
      String.isBlank(leadId) ||
      String.isBlank(groupKey) ||
      String.isBlank(checkoutToken)
    ) {
      throw new AuraHandledException('Invalid checkout parameters.');
    }

    Id parsedLeadId;
    try {
      parsedLeadId = Id.valueOf(leadId.trim());
    } catch (Exception ex) {
      throw new AuraHandledException('Invalid Lead identifier.');
    }

    String cleanGroupKey = groupKey.trim();
    if (!verifyCheckoutToken(parsedLeadId, cleanGroupKey, checkoutToken)) {
      throw new AuraHandledException('Invalid checkout authorization token.');
    }

    List<Lead> leads = [
      SELECT
        Id,
        FirstName,
        LastName,
        Email,
        Phone,
        Status,
        Event_Product__r.Name
      FROM Lead
      WHERE
        Id = :parsedLeadId
        AND Group_Key__c = :cleanGroupKey
        AND Status IN ('Pending Payment', 'VIP Approved - Awaiting Payment')
        AND IsConverted = FALSE
      WITH SYSTEM_MODE
      LIMIT 1
    ];
    if (leads.isEmpty()) {
      return new Map<String, Object>{ 'status' => 'NOT_FOUND' };
    }
    Lead primaryLead = leads[0];

    try {
      Razorpay_Settings__mdt settings = RazorpayService.getRazorpaySettings();
      if (String.isBlank(settings.Key_Id__c)) {
        LeadHandler.publishPaymentLinkRequest(parsedLeadId, 60);
        return new Map<String, Object>{ 'status' => 'PENDING_CREATION' };
      }

      Payment__c payment = RazorpayService.createAndPersistOrder(parsedLeadId);
      String fullName = ((String.isNotBlank(primaryLead.FirstName)
          ? primaryLead.FirstName + ' '
          : '') +
        (String.isNotBlank(primaryLead.LastName) ? primaryLead.LastName : ''))
        .trim();

      return new Map<String, Object>{
        'status' => 'OPEN_MODAL',
        'keyId' => settings.Key_Id__c.trim(),
        'orderId' => payment.Razorpay_Order_Id__c,
        'amountInPaise' => Integer.valueOf(payment.Amount__c * 100),
        'currency' => String.isNotBlank(payment.Currency_Code__c)
          ? payment.Currency_Code__c
          : 'INR',
        'eventName' => primaryLead.Event_Product__r?.Name,
        'name' => fullName,
        'email' => primaryLead.Email,
        'phone' => primaryLead.Phone
      };
    } catch (Exception ex) {
      System.debug(
        LoggingLevel.WARN,
        'Sync Razorpay Order creation failed, falling back to Payment Link PE: ' +
        ex.getMessage()
      );
      LeadHandler.publishPaymentLinkRequest(parsedLeadId, 60);
      return new Map<String, Object>{ 'status' => 'PENDING_CREATION' };
    }
  }

  /**
   * Verifies a completed Checkout Modal payment server-side via Razorpay API,
   * then converts the group Leads and returns instant confirmation details.
   */
  @AuraEnabled
  public static Map<String, Object> confirmOrderPayment(
    String leadId,
    String groupKey,
    String checkoutToken,
    String orderId,
    String paymentId
  ) {
    if (
      String.isBlank(leadId) ||
      String.isBlank(groupKey) ||
      String.isBlank(checkoutToken) ||
      String.isBlank(orderId) ||
      String.isBlank(paymentId)
    ) {
      throw new AuraHandledException(
        'Payment verification parameters missing.'
      );
    }

    Id parsedLeadId;
    try {
      parsedLeadId = Id.valueOf(leadId.trim());
    } catch (Exception ex) {
      throw new AuraHandledException('Invalid Lead identifier.');
    }

    String cleanGroupKey = groupKey.trim();
    if (!verifyCheckoutToken(parsedLeadId, cleanGroupKey, checkoutToken)) {
      throw new AuraHandledException('Invalid checkout authorization token.');
    }

    List<Payment__c> payments = [
      SELECT
        Id,
        Status__c,
        Lead__c,
        Event_Product__c,
        Amount__c,
        Currency_Code__c,
        Razorpay_Order_Id__c,
        Opportunity__c,
        Opportunity__r.Booking_Reference__c,
        Opportunity__r.Event_Product__r.Name,
        Opportunity__r.Event_Product__r.Start_DateTime__c,
        Lead__r.Id,
        Lead__r.FirstName,
        Lead__r.LastName,
        Lead__r.Email,
        Lead__r.Phone,
        Lead__r.Company,
        Lead__r.Title,
        Lead__r.Status,
        Lead__r.Is_VIP_Request__c,
        Lead__r.Qualification__c,
        Lead__r.Years_of_Experience__c,
        Lead__r.Group_Key__c,
        Lead__r.Group_Seat_Count__c,
        Lead__r.Primary_Group_Lead__c,
        Lead__r.Potential_Duplicate__c,
        Lead__r.Duplicate_Warning__c
      FROM Payment__c
      WHERE Razorpay_Order_Id__c = :orderId.trim() AND Lead__c = :parsedLeadId
      WITH SYSTEM_MODE
      ORDER BY CreatedDate DESC
      LIMIT 1
    ];

    if (payments.isEmpty()) {
      throw new AuraHandledException('Payment order record was not found.');
    }

    Payment__c payment = payments[0];
    if (payment.Status__c == 'Paid' && payment.Opportunity__c != null) {
      return buildConfirmedResultMap(payment);
    }

    // Server-side verification BEFORE any Savepoint/DML
    RazorpayService.PaymentDetails verified = RazorpayService.fetchPayment(
      paymentId.trim()
    );
    Integer expectedPaise = Integer.valueOf(payment.Amount__c * 100);
    if (
      verified == null ||
      verified.order_id != orderId.trim() ||
      (verified.status != 'captured' &&
      verified.status != 'authorized') ||
      verified.amount != expectedPaise
    ) {
      throw new AuraHandledException(
        'Payment could not be verified with Razorpay.'
      );
    }

    String outcome = settleConfirmedPayment(payment, verified.id);
    if (outcome == 'Refund Initiated') {
      return new Map<String, Object>{
        'status' => 'REFUNDED',
        'message' => 'Event sold out - Refund initiated'
      };
    }

    List<Payment__c> refreshed = [
      SELECT
        Id,
        Opportunity__c,
        Opportunity__r.Booking_Reference__c,
        Opportunity__r.Event_Product__r.Name,
        Opportunity__r.Event_Product__r.Start_DateTime__c
      FROM Payment__c
      WHERE Id = :payment.Id
      WITH SYSTEM_MODE
      LIMIT 1
    ];
    return refreshed.isEmpty()
      ? new Map<String, Object>{ 'status' => 'CONFIRMED' }
      : buildConfirmedResultMap(refreshed[0]);
  }

  /**
   * Shared transactional payment settlement used by both synchronous modal verification
   * and signed Razorpay webhooks (handles capacity lock, auto-refund, and bulk conversion).
   */
  public static String settleConfirmedPayment(
    Payment__c payment,
    String razorpayPaymentId
  ) {
    if (payment == null) {
      throw new AuraHandledException('Payment record is required.');
    }
    if (payment.Status__c == 'Paid') {
      return 'Already Processed';
    }

    Savepoint sp = Database.setSavepoint();
    try {
      List<Product2> products = [
        SELECT
          Id,
          Name,
          Remaining_Seats__c,
          Allow_Special_Requests__c,
          Ticket_Price__c,
          Start_DateTime__c,
          CreatedById
        FROM Product2
        WHERE Id = :payment.Event_Product__c
        WITH SYSTEM_MODE
        FOR UPDATE
      ];
      if (products.isEmpty()) {
        Database.rollback(sp);
        throw new AuraHandledException('Event not found.');
      }

      Product2 eventProduct = products[0];
      Lead leadRecord = payment.Lead__r;

      List<Lead> groupLeads = String.isNotBlank(leadRecord.Group_Key__c)
        ? [
            SELECT
              Id,
              FirstName,
              LastName,
              Email,
              Phone,
              Company,
              Title,
              Status,
              Is_VIP_Request__c,
              Qualification__c,
              Years_of_Experience__c,
              Group_Key__c,
              Group_Seat_Count__c,
              Primary_Group_Lead__c,
              Potential_Duplicate__c,
              Duplicate_Warning__c
            FROM Lead
            WHERE
              Group_Key__c = :leadRecord.Group_Key__c
              AND IsConverted = FALSE
            WITH SYSTEM_MODE
            ORDER BY Primary_Group_Lead__c NULLS FIRST, CreatedDate ASC
          ]
        : new List<Lead>{ leadRecord };
      if (groupLeads.isEmpty()) {
        groupLeads.add(leadRecord);
      }

      Integer expectedSeatCount = (leadRecord.Group_Seat_Count__c != null &&
        leadRecord.Group_Seat_Count__c > groupLeads.size())
        ? leadRecord.Group_Seat_Count__c.intValue()
        : groupLeads.size();

      if (
        !leadRecord.Is_VIP_Request__c &&
        eventProduct.Remaining_Seats__c < expectedSeatCount
      ) {
        payment.Status__c = 'Refund Required';
        payment.Failure_Reason__c = 'Event sold out - automatic refund initiated';
        payment.Razorpay_Payment_Id__c = razorpayPaymentId;
        update as system payment;

        for (Lead gl : groupLeads) {
          gl.Status = 'Closed - Not Converted';
          gl.LeadSource = WAITLIST_LEAD_SOURCE;
        }
        update as system groupLeads;

        if (String.isNotBlank(razorpayPaymentId)) {
          System.enqueueJob(
            new RazorpayService.RefundPaymentQueueable(
              razorpayPaymentId,
              payment.Amount__c,
              payment.Id,
              true
            )
          );
        }

        sendRefundNotificationEmail(leadRecord, eventProduct);
        return 'Refund Initiated';
      }

      Id ownerId = resolveInternalOwnerId(eventProduct.CreatedById);
      if (ownerId == null) {
        Database.rollback(sp);
        throw new AuraHandledException(
          'No active internal user available for record ownership'
        );
      }

      String stageName = leadRecord.Is_VIP_Request__c
        ? APPROVED_STAGE
        : CONFIRMED_STAGE;
      Decimal unitPrice = groupLeads.size() > 0 &&
        payment.Amount__c != null
        ? (payment.Amount__c / groupLeads.size())
            .setScale(2, RoundingMode.HALF_UP)
        : payment.Amount__c;

      List<Opportunity> createdOpps = convertGroupLeadsAndCreateBookings(
        groupLeads,
        eventProduct,
        ownerId,
        stageName,
        leadRecord.Group_Key__c,
        payment.Id,
        unitPrice,
        razorpayPaymentId,
        false,
        true
      );

      payment.Status__c = 'Paid';
      payment.Opportunity__c = createdOpps.isEmpty() ? null : createdOpps[0].Id;
      payment.Razorpay_Payment_Id__c = razorpayPaymentId;
      payment.Paid_At__c = System.now();
      update as system payment;

      return 'Confirmed';
    } catch (Exception ex) {
      Database.rollback(sp);
      throw ex;
    }
  }

  private static void sendRefundNotificationEmail(
    Lead leadRecord,
    Product2 eventProduct
  ) {
    try {
      List<OrgWideEmailAddress> owes = [
        SELECT Id
        FROM OrgWideEmailAddress
        WHERE Address = 'workevoqdipak@gmail.com'
        WITH SYSTEM_MODE
        LIMIT 1
      ];
      String greeting = String.isBlank(leadRecord.FirstName)
        ? 'there'
        : leadRecord.FirstName;
      String body =
        'Hi ' +
        greeting +
        ',\n\n' +
        'We sincerely apologize, but ' +
        eventProduct.Name +
        ' has reached full capacity.\n\n' +
        'Your payment has been automatically refunded to your original payment method within 5-7 business days.\n\n' +
        'You have been added to our waitlist and will be notified if seats become available.\n\n' +
        'We appreciate your interest and hope to see you at future events!\n\n' +
        'Best regards,\n' +
        'The Events Team';

      Messaging.SingleEmailMessage mail = new Messaging.SingleEmailMessage();
      mail.setToAddresses(new List<String>{ leadRecord.Email });
      mail.setSubject('Event Sold Out - Refund Initiated');
      mail.setPlainTextBody(body);
      if (!owes.isEmpty()) {
        mail.setOrgWideEmailAddressId(owes[0].Id);
      }
      dispatchEmails(new List<Messaging.SingleEmailMessage>{ mail });
    } catch (Exception ex) {
      System.debug(
        LoggingLevel.ERROR,
        'Refund notification email failed: ' + ex.getMessage()
      );
    }
  }

  // ==========================================
  // 2B. GET PAYMENT LINK BY GROUP / EMAIL
  // ==========================================

  @AuraEnabled
  public static Map<String, Object> getPendingPaymentByGroup(
    String email,
    String eventId,
    String groupKey
  ) {
    if (
      (String.isBlank(email) && String.isBlank(groupKey)) ||
      String.isBlank(eventId)
    ) {
      return new Map<String, Object>{ 'status' => 'NOT_FOUND' };
    }

    String normalizedEmail = String.isNotBlank(email)
      ? email.trim().toLowerCase()
      : '';
    String cleanGroupKey = String.isNotBlank(groupKey) ? groupKey.trim() : '';

    try {
      Datetime nowTime = System.now();
      Datetime recentCutoff = nowTime.addMinutes(-15);

      List<Payment__c> payments = String.isNotBlank(cleanGroupKey)
        ? [
            SELECT
              Payment_URL__c,
              Razorpay_Payment_Link_Id__c,
              Status__c,
              Expires_At__c,
              CreatedDate
            FROM Payment__c
            WHERE
              Event_Product__c = :eventId
              AND Lead__r.Group_Key__c = :cleanGroupKey
              AND Status__c IN ('Pending', 'Failed')
            WITH SYSTEM_MODE
            ORDER BY CreatedDate DESC
            LIMIT 1
          ]
        : [
            SELECT
              Payment_URL__c,
              Razorpay_Payment_Link_Id__c,
              Status__c,
              Expires_At__c,
              CreatedDate
            FROM Payment__c
            WHERE
              Event_Product__c = :eventId
              AND Lead__r.Email = :normalizedEmail
              AND Status__c IN ('Pending', 'Failed')
              AND CreatedDate >= :recentCutoff
            WITH SYSTEM_MODE
            ORDER BY CreatedDate DESC
            LIMIT 1
          ];

      if (!payments.isEmpty()) {
        Payment__c latest = payments[0];
        if (latest.Status__c == 'Failed') {
          return new Map<String, Object>{
            'status' => 'FAILED',
            'message' => 'Payment checkout could not be initialized right now. Please try again shortly.'
          };
        }
        if (
          latest.Status__c == 'Pending' &&
          String.isNotBlank(latest.Payment_URL__c) &&
          latest.Expires_At__c > nowTime
        ) {
          return new Map<String, Object>{
            'status' => 'PAYMENT_REQUIRED',
            'paymentUrl' => latest.Payment_URL__c,
            'paymentLinkId' => latest.Razorpay_Payment_Link_Id__c
          };
        }
      }

      return new Map<String, Object>{ 'status' => 'PENDING_CREATION' };
    } catch (Exception ex) {
      System.debug(
        LoggingLevel.ERROR,
        'getPendingPaymentByGroup error: ' + ex.getMessage()
      );
      return new Map<String, Object>{ 'status' => 'ERROR' };
    }
  }

  // ==========================================
  // 3. PROCESS PUBLIC REGISTRATION
  // ==========================================

  public static String register(Map<String, Object> data) {
    return register(data, true);
  }

  public static String register(
    Map<String, Object> data,
    Boolean verifyCaptcha
  ) {
    // Verify reCAPTCHA BEFORE setting Savepoint (callouts cannot follow Savepoint)
    if (verifyCaptcha) {
      String captchaToken = getText(data, 'captchaToken');
      if (!RecaptchaService.verifyToken(captchaToken)) {
        return 'CAPTCHA_FAILED';
      }
    }

    Savepoint sp = Database.setSavepoint();

    try {
      String email = getText(data, 'email').toLowerCase();
      Id productId = Id.valueOf(getText(data, 'eventId'));
      Id eventRtId = getEventProductRecordTypeId();

      Datetime nowTime = System.now();
      Datetime endTime = nowTime.addMonths(getDiscoveryWindowMonths());

      if (!Schema.sObjectType.Product2.isAccessible()) {
        throw new AuraHandledException('This event is not available.');
      }

      List<Product2> visibleProducts = [
        SELECT Id
        FROM Product2
        WHERE
          Id = :productId
          AND RecordTypeId = :eventRtId
          AND Published__c = TRUE
          AND Start_DateTime__c >= :nowTime
          AND Start_DateTime__c <= :endTime
        WITH SYSTEM_MODE
        LIMIT 1
      ];

      if (visibleProducts.isEmpty()) {
        throw new AuraHandledException('This event is not available.');
      }

      List<Product2> products = [
        SELECT
          Id,
          Name,
          CreatedById,
          RecordTypeId,
          Published__c,
          Start_DateTime__c,
          Remaining_Seats__c,
          Allow_Special_Requests__c,
          Ticket_Price__c
        FROM Product2
        WHERE Id = :productId
        WITH SYSTEM_MODE
        FOR UPDATE
      ];

      if (products.isEmpty()) {
        throw new AuraHandledException('This event is not available.');
      }

      Product2 selectedProduct = products[0];

      if (
        selectedProduct.RecordTypeId != eventRtId ||
        !selectedProduct.Published__c ||
        selectedProduct.Start_DateTime__c == null ||
        selectedProduct.Start_DateTime__c < nowTime ||
        selectedProduct.Start_DateTime__c > endTime ||
        selectedProduct.Remaining_Seats__c == null
      ) {
        throw new AuraHandledException('This event is not available.');
      }

      Id ownerId = resolveInternalOwnerId(selectedProduct.CreatedById);
      if (ownerId == null) {
        throw new AuraHandledException(
          'Registration is currently unavailable.'
        );
      }

      List<Map<String, String>> attendees = parseAttendees(data);
      Integer requestedSeats = attendees.size();
      String clientGroupKey = getText(data, 'groupKey');

      if (requestedSeats > 1 && selectedProduct.Remaining_Seats__c <= 0) {
        throw new AuraHandledException(
          'Multi-person bookings are available only when regular seats remain.'
        );
      }
      if (
        requestedSeats > 1 &&
        selectedProduct.Remaining_Seats__c < requestedSeats
      ) {
        throw new AuraHandledException(
          'Only ' +
            Integer.valueOf(selectedProduct.Remaining_Seats__c) +
            ' seats remain for this event.'
        );
      }

      // Resume matching pending checkout by explicit groupKey, or by email when no groupKey is passed
      List<Payment__c> matchingPayments = String.isNotBlank(clientGroupKey)
        ? [
            SELECT Payment_URL__c, Razorpay_Payment_Link_Id__c
            FROM Payment__c
            WHERE
              Event_Product__c = :productId
              AND Lead__r.Group_Key__c = :clientGroupKey
              AND Status__c = 'Pending'
              AND Payment_URL__c != NULL
              AND Expires_At__c > :System.now()
            WITH SYSTEM_MODE
            ORDER BY CreatedDate DESC
            LIMIT 1
          ]
        : (requestedSeats == 1
            ? [
                SELECT Payment_URL__c, Razorpay_Payment_Link_Id__c
                FROM Payment__c
                WHERE
                  Event_Product__c = :productId
                  AND Lead__r.Email = :email
                  AND Status__c = 'Pending'
                  AND Payment_URL__c != NULL
                  AND Expires_At__c > :System.now()
                WITH SYSTEM_MODE
                ORDER BY CreatedDate DESC
                LIMIT 1
              ]
            : new List<Payment__c>());
      if (!matchingPayments.isEmpty()) {
        return JSON.serialize(
          new Map<String, Object>{
            'status' => 'PAYMENT_REQUIRED',
            'paymentUrl' => matchingPayments[0].Payment_URL__c,
            'paymentLinkId' => matchingPayments[0].Razorpay_Payment_Link_Id__c
          }
        );
      }

      if (exceedsPerEmailCap(productId, attendees)) {
        return 'ALREADY_REGISTERED';
      }

      // Check if this is a PAID event
      Boolean isPaidEvent =
        selectedProduct.Ticket_Price__c != null &&
        selectedProduct.Ticket_Price__c > 0;

      // ===== PAID EVENT LOGIC =====
      if (isPaidEvent) {
        DuplicateWarningInfo dupInfo = buildDuplicateWarning(email);

        // Scenario 1: Event is full and NO VIP requests allowed → Waitlist
        if (
          selectedProduct.Remaining_Seats__c <= 0 &&
          !selectedProduct.Allow_Special_Requests__c
        ) {
          return processFullEventWaitlist(
            data,
            null,
            selectedProduct,
            ownerId,
            true
          );
        }

        // Scenario 2: Event is full and VIP requests ARE allowed → VIP Approval
        if (
          selectedProduct.Remaining_Seats__c <= 0 &&
          selectedProduct.Allow_Special_Requests__c
        ) {
          String firstName = getText(data, 'firstName');
          String lastName = getText(data, 'lastName');
          String company = getText(data, 'company');
          String expStr = getText(data, 'yearsOfExperience');

          Lead vipLead = new Lead(
            OwnerId = ownerId,
            FirstName = firstName,
            LastName = lastName,
            Email = email,
            Phone = getText(data, 'phone'),
            Company = String.isBlank(company)
              ? (firstName + ' ' + lastName)
              : company,
            Title = getText(data, 'jobTitle'),
            Status = 'Pending VIP Approval',
            LeadSource = 'Event Registration',
            Event_Product__c = productId,
            Is_VIP_Request__c = true,
            Qualification__c = getText(data, 'qualification'),
            Years_of_Experience__c = String.isBlank(expStr)
              ? 0
              : Decimal.valueOf(expStr),
            Potential_Duplicate__c = dupInfo != null && dupInfo.isDuplicate,
            Duplicate_Warning__c = dupInfo != null ? dupInfo.warningText : null,
            Description = 'VIP request for event: ' + selectedProduct.Name
          );

          Database.insert(
            vipLead,
            allowDuplicateDmlOptions(),
            AccessLevel.SYSTEM_MODE
          );

          Approval.ProcessSubmitRequest approvalReq = new Approval.ProcessSubmitRequest();
          approvalReq.setObjectId(vipLead.Id);
          approvalReq.setSubmitterId(ownerId);
          approvalReq.setProcessDefinitionNameOrId('VIP_Lead_Approval');
          approvalReq.setSkipEntryCriteria(false);
          Approval.ProcessResult approvalRes = Approval.process(approvalReq);
          if (!approvalRes.isSuccess()) {
            System.debug(
              LoggingLevel.ERROR,
              'VIP Lead approval submission failed: ' + approvalRes.getErrors()
            );
          }

          return 'REQUEST_RECEIVED';
        }

        // Scenario 3: Seats available → Create Primary Buyer Lead (triggers 1 Payment Link)
        // plus co-attendee Leads linked via Primary_Group_Lead__c & Group_Key__c.
        String groupKey = resolveGroupKey(data);
        Set<String> emailSet = new Set<String>();
        for (Map<String, String> att : attendees) {
          emailSet.add(att.get('email'));
        }
        Map<String, DuplicateWarningInfo> warningsByEmail = buildDuplicateWarnings(
          emailSet
        );

        Map<String, String> buyer = attendees[0];
        String expStr = buyer.get('yearsOfExperience');
        DuplicateWarningInfo buyerDup = warningsByEmail.get(buyer.get('email'));

        Lead primaryLead = new Lead(
          OwnerId = ownerId,
          FirstName = buyer.get('firstName'),
          LastName = buyer.get('lastName'),
          Email = buyer.get('email'),
          Phone = buyer.get('phone'),
          Company = String.isBlank(buyer.get('company'))
            ? (buyer.get('firstName') + ' ' + buyer.get('lastName'))
            : buyer.get('company'),
          Title = buyer.get('jobTitle'),
          Status = 'Pending Payment',
          LeadSource = 'Event Registration',
          Event_Product__c = productId,
          Is_VIP_Request__c = false,
          Group_Key__c = groupKey,
          Group_Seat_Count__c = requestedSeats,
          Qualification__c = buyer.get('qualification'),
          Years_of_Experience__c = String.isBlank(expStr)
            ? 0
            : Decimal.valueOf(expStr),
          Potential_Duplicate__c = buyerDup != null && buyerDup.isDuplicate,
          Duplicate_Warning__c = buyerDup != null ? buyerDup.warningText : null,
          Description = 'Pending payment (' +
            requestedSeats +
            ' seat' +
            (requestedSeats == 1 ? '' : 's') +
            ') for event: ' +
            selectedProduct.Name
        );

        Boolean directCheckout = 'true'
          .equalsIgnoreCase(getText(data, 'directCheckout'));

        if (directCheckout) {
          LeadHandler.skipPendingPaymentEvent = true;
        }
        try {
          Database.insert(
            primaryLead,
            allowDuplicateDmlOptions(),
            AccessLevel.SYSTEM_MODE
          );
        } finally {
          LeadHandler.skipPendingPaymentEvent = false;
        }

        if (attendees.size() > 1) {
          List<Lead> coLeads = new List<Lead>();
          for (Integer i = 1; i < attendees.size(); i++) {
            Map<String, String> guest = attendees[i];
            String gExp = guest.get('yearsOfExperience');
            DuplicateWarningInfo gDup = warningsByEmail.get(guest.get('email'));
            coLeads.add(
              new Lead(
                OwnerId = ownerId,
                FirstName = guest.get('firstName'),
                LastName = guest.get('lastName'),
                Email = guest.get('email'),
                Phone = guest.get('phone'),
                Company = String.isBlank(guest.get('company'))
                  ? (guest.get('firstName') + ' ' + guest.get('lastName'))
                  : guest.get('company'),
                Title = guest.get('jobTitle'),
                Status = OPEN_LEAD_STATUS,
                LeadSource = 'Event Registration',
                Event_Product__c = productId,
                Is_VIP_Request__c = false,
                Group_Key__c = groupKey,
                Group_Seat_Count__c = 1,
                Primary_Group_Lead__c = primaryLead.Id,
                Qualification__c = guest.get('qualification'),
                Years_of_Experience__c = String.isBlank(gExp)
                  ? 0
                  : Decimal.valueOf(gExp),
                Potential_Duplicate__c = gDup != null && gDup.isDuplicate,
                Duplicate_Warning__c = gDup != null ? gDup.warningText : null,
                Description = 'Group co-attendee for event: ' +
                  selectedProduct.Name
              )
            );
          }
          Database.insert(
            coLeads,
            allowDuplicateDmlOptions(),
            AccessLevel.SYSTEM_MODE
          );
        }

        if (directCheckout) {
          return JSON.serialize(
            new Map<String, Object>{
              'status' => 'CHECKOUT_READY',
              'leadId' => String.valueOf(primaryLead.Id),
              'groupKey' => groupKey,
              'checkoutToken' => signCheckoutToken(primaryLead.Id, groupKey)
            }
          );
        }

        // Return REQUEST_RECEIVED - LWC will poll for payment URL
        return 'REQUEST_RECEIVED';
      }

      // ===== FREE EVENT LOGIC =====

      if (
        selectedProduct.Remaining_Seats__c <= 0 &&
        !selectedProduct.Allow_Special_Requests__c
      ) {
        return processFullEventWaitlist(
          data,
          null,
          selectedProduct,
          ownerId,
          true
        );
      }

      String bookingStage = selectedProduct.Remaining_Seats__c > 0
        ? CONFIRMED_STAGE
        : PENDING_STAGE;

      String groupKey = resolveGroupKey(data);
      createGroupFreeBookings(
        attendees,
        selectedProduct,
        ownerId,
        bookingStage,
        groupKey,
        true,
        false
      );

      return 'REQUEST_RECEIVED';
    } catch (AuraHandledException ex) {
      Database.rollback(sp);
      throw ex;
    } catch (Exception ex) {
      Database.rollback(sp);
      System.debug(
        LoggingLevel.ERROR,
        ex.getTypeName() + ': ' + ex.getMessage()
      );
      throw new AuraHandledException(
        'Registration could not be processed. Please contact the event administrator.'
      );
    }
  }

  // ==========================================
  // 4. SHARED BOOKING, EMAIL & WAITLIST HELPERS
  // ==========================================

  /**
   * Creates N Leads (with soft duplicate warnings), bulk-converts them into N Accounts/Contacts,
   * inserts N Event Registration Opportunities + OLIs + OCRs, and sends confirmation emails
   * in a single Messaging.sendEmail invocation.
   */
  public static List<Opportunity> createGroupFreeBookings(
    List<Map<String, String>> attendees,
    Product2 selectedProduct,
    Id ownerId,
    String stageName,
    String groupKey,
    Boolean isGuest,
    Boolean exemptPayment
  ) {
    if (attendees == null || attendees.isEmpty() || selectedProduct == null) {
      return new List<Opportunity>();
    }

    Set<String> emailSet = new Set<String>();
    for (Map<String, String> att : attendees) {
      emailSet.add(att.get('email'));
    }
    Map<String, DuplicateWarningInfo> warningsByEmail = buildDuplicateWarnings(
      emailSet
    );

    if (!isGuest && !Schema.sObjectType.Lead.isCreateable()) {
      throw new AuraHandledException(
        'Insufficient permissions to create Lead.'
      );
    }

    AccessLevel mode = isGuest
      ? AccessLevel.SYSTEM_MODE
      : AccessLevel.USER_MODE;
    Id leadOwner = ownerId != null ? ownerId : UserInfo.getUserId();

    List<Lead> leads = new List<Lead>();
    for (Map<String, String> att : attendees) {
      String fName = att.get('firstName');
      String lName = att.get('lastName');
      String attEmail = att.get('email');
      String company = att.get('company');
      String expStr = att.get('yearsOfExperience');
      DuplicateWarningInfo dup = warningsByEmail.get(attEmail);

      leads.add(
        new Lead(
          OwnerId = leadOwner,
          FirstName = fName,
          LastName = lName,
          Email = attEmail,
          Phone = att.get('phone'),
          Company = String.isBlank(company) ? (fName + ' ' + lName) : company,
          Title = att.get('jobTitle'),
          Event_Product__c = selectedProduct.Id,
          Group_Key__c = groupKey,
          Group_Seat_Count__c = attendees.size(),
          Qualification__c = att.get('qualification'),
          Years_of_Experience__c = String.isBlank(expStr)
            ? 0
            : Decimal.valueOf(expStr),
          Potential_Duplicate__c = dup != null && dup.isDuplicate,
          Duplicate_Warning__c = dup != null ? dup.warningText : null
        )
      );
    }

    Database.insert(leads, allowDuplicateDmlOptions(), mode);

    return convertGroupLeadsAndCreateBookings(
      leads,
      selectedProduct,
      leadOwner,
      stageName,
      groupKey,
      null,
      null,
      null,
      exemptPayment,
      isGuest
    );
  }

  /**
   * Bulk-converts Leads into Accounts/Contacts and inserts 1 Opportunity + OLI + OCR per Lead,
   * batching all confirmation emails + .ics invites into one Messaging.sendEmail call.
   */
  public static List<Opportunity> convertGroupLeadsAndCreateBookings(
    List<Lead> leadsToConvert,
    Product2 eventProduct,
    Id ownerId,
    String stageName,
    String groupKey,
    Id groupPaymentId,
    Decimal unitPriceOverride,
    String paymentId,
    Boolean exemptPayment,
    Boolean isGuest
  ) {
    if (
      leadsToConvert == null ||
      leadsToConvert.isEmpty() ||
      eventProduct == null
    ) {
      return new List<Opportunity>();
    }

    List<LeadStatus> convertedStatuses = [
      SELECT MasterLabel
      FROM LeadStatus
      WHERE IsConverted = TRUE
      WITH SYSTEM_MODE
      LIMIT 1
    ];
    String convertedLabel = convertedStatuses.isEmpty()
      ? 'Closed - Converted'
      : convertedStatuses[0].MasterLabel;

    Id ownerForRecords = ownerId != null ? ownerId : UserInfo.getUserId();
    List<Database.LeadConvert> converts = new List<Database.LeadConvert>();
    for (Lead l : leadsToConvert) {
      Database.LeadConvert lc = new Database.LeadConvert();
      lc.setLeadId(l.Id);
      lc.setConvertedStatus(convertedLabel);
      lc.setOwnerId(ownerForRecords);
      lc.setDoNotCreateOpportunity(true);
      lc.setSendNotificationEmail(false);
      lc.setBypassAccountDedupeCheck(true);
      lc.setBypassContactDedupeCheck(true);
      converts.add(lc);
    }

    AccessLevel mode = isGuest
      ? AccessLevel.SYSTEM_MODE
      : AccessLevel.USER_MODE;
    Database.LeadConvertResult[] convertResults = Database.convertLead(
      converts,
      false,
      mode
    );

    for (Database.LeadConvertResult lcr : convertResults) {
      if (!lcr.isSuccess()) {
        String errDetail = lcr.getErrors().isEmpty()
          ? 'Unknown conversion error'
          : lcr.getErrors()[0].getStatusCode() +
            ': ' +
            lcr.getErrors()[0].getMessage();
        throw new AuraHandledException(
          'Unable to process attendee registration (' + errDetail + ').'
        );
      }
    }

    PricebookEntry pbe = ensureStandardPricebookEntry(eventProduct.Id);
    Id eventRegRtId = getEventRegistrationRecordTypeId();
    Decimal effectiveUnitPrice = unitPriceOverride != null
      ? unitPriceOverride
      : (pbe != null ? pbe.UnitPrice : null);

    List<Opportunity> oppsToInsert = new List<Opportunity>();
    for (Integer i = 0; i < convertResults.size(); i++) {
      Database.LeadConvertResult lcr = convertResults[i];
      Lead srcLead = leadsToConvert[i];

      Opportunity opp = new Opportunity(
        Name = ('Event Interest - ' + eventProduct.Name).left(120),
        AccountId = lcr.getAccountId(),
        Attendee__c = lcr.getContactId(),
        Event_Product__c = eventProduct.Id,
        StageName = stageName,
        CloseDate = Date.today(),
        Group_Key__c = groupKey,
        Group_Payment__c = groupPaymentId,
        Submitted_Company__c = srcLead.Company,
        Submitted_Job_Title__c = srcLead.Title,
        Qualification__c = srcLead.Qualification__c,
        Years_of_Experience__c = srcLead.Years_of_Experience__c != null
          ? srcLead.Years_of_Experience__c
          : 0,
        Potential_Duplicate__c = srcLead.Potential_Duplicate__c == true,
        Duplicate_Warning__c = srcLead.Duplicate_Warning__c
      );
      if (eventRegRtId != null) {
        opp.RecordTypeId = eventRegRtId;
      }
      if (pbe != null) {
        opp.Pricebook2Id = pbe.Pricebook2Id;
      }
      if (ownerId != null) {
        opp.OwnerId = ownerId;
      }
      if (String.isNotBlank(paymentId)) {
        opp.Payment_Status__c = 'Paid';
        opp.Razorpay_Payment_Id__c = paymentId;
      } else if (exemptPayment) {
        opp.Payment_Status__c = 'Not Required';
      }
      if (pbe == null && effectiveUnitPrice != null) {
        opp.Amount = effectiveUnitPrice;
      }
      oppsToInsert.add(opp);
    }

    Database.insert(oppsToInsert, mode);

    List<OpportunityLineItem> olisToInsert = new List<OpportunityLineItem>();
    List<OpportunityContactRole> ocrsToInsert = new List<OpportunityContactRole>();
    List<Id> oppIds = new List<Id>();

    for (Integer i = 0; i < oppsToInsert.size(); i++) {
      Opportunity opp = oppsToInsert[i];
      oppIds.add(opp.Id);
      if (pbe != null) {
        olisToInsert.add(
          new OpportunityLineItem(
            OpportunityId = opp.Id,
            PricebookEntryId = pbe.Id,
            Quantity = 1,
            UnitPrice = effectiveUnitPrice
          )
        );
      }
      ocrsToInsert.add(
        new OpportunityContactRole(
          OpportunityId = opp.Id,
          ContactId = convertResults[i].getContactId(),
          Role = 'Attendee',
          IsPrimary = true
        )
      );
    }

    if (!olisToInsert.isEmpty()) {
      Database.insert(olisToInsert, AccessLevel.SYSTEM_MODE);
    }
    if (!ocrsToInsert.isEmpty()) {
      Database.insert(ocrsToInsert, AccessLevel.SYSTEM_MODE);
    }

    if (stageName == CONFIRMED_STAGE || stageName == APPROVED_STAGE) {
      sendGroupConfirmationEmails(oppIds, eventProduct);
    }

    return oppsToInsert;
  }

  /**
   * Sends confirmation QR Pass + .ics calendar emails for all Opportunities in one sendEmail call.
   */
  public static void sendGroupConfirmationEmails(
    List<Id> opportunityIds,
    Product2 eventProduct
  ) {
    if (
      opportunityIds == null ||
      opportunityIds.isEmpty() ||
      eventProduct == null
    ) {
      return;
    }

    try {
      List<Opportunity> savedOpps = [
        SELECT
          Id,
          Booking_Reference__c,
          Attendee__r.FirstName,
          Attendee__r.Email
        FROM Opportunity
        WHERE Id IN :opportunityIds
        WITH SYSTEM_MODE
      ];

      List<OrgWideEmailAddress> owes = [
        SELECT Id
        FROM OrgWideEmailAddress
        WHERE Address = 'workevoqdipak@gmail.com'
        WITH SYSTEM_MODE
        LIMIT 1
      ];
      Id oweaId = owes.isEmpty() ? null : owes[0].Id;

      List<Messaging.SingleEmailMessage> mails = new List<Messaging.SingleEmailMessage>();
      for (Opportunity opp : savedOpps) {
        if (String.isBlank(opp.Attendee__r?.Email)) {
          continue;
        }
        String bookingRef = String.isNotBlank(opp.Booking_Reference__c)
          ? opp.Booking_Reference__c
          : String.valueOf(opp.Id);
        mails.add(
          buildConfirmationMessage(
            opp.Attendee__r.Email,
            opp.Attendee__r.FirstName,
            bookingRef,
            eventProduct,
            oweaId
          )
        );
      }

      if (!mails.isEmpty()) {
        dispatchEmails(mails);
      }
    } catch (Exception ex) {
      System.debug(
        LoggingLevel.ERROR,
        'Group confirmation email failed: ' + ex.getMessage()
      );
    }
  }

  private static Messaging.SingleEmailMessage buildConfirmationMessage(
    String recipientEmail,
    String firstName,
    String bookingRef,
    Product2 eventProduct,
    Id oweaId
  ) {
    String greeting = String.isBlank(firstName) ? 'there' : firstName;
    String eventDate = eventProduct.Start_DateTime__c != null
      ? eventProduct.Start_DateTime__c.format(
          'MMMM dd, yyyy hh:mm a',
          'Asia/Kolkata'
        ) + ' IST'
      : 'TBC';

    String body =
      'Hi ' +
      greeting +
      ',\n\n' +
      'Great news! Your seat for ' +
      eventProduct.Name +
      ' is officially confirmed.\n\n' +
      'Date and Time: ' +
      eventDate +
      '\n' +
      'Booking Reference: ' +
      bookingRef +
      '\n\n' +
      'Please show this email at the entrance for a smooth check-in.\n\n' +
      'See you there!\n\n' +
      'Warm regards,\n' +
      'The Events Team';

    Messaging.SingleEmailMessage mail = new Messaging.SingleEmailMessage();
    mail.setToAddresses(new List<String>{ recipientEmail });
    mail.setSubject('You\'re confirmed for the event! \uD83C\uDF89');
    mail.setPlainTextBody(body);
    mail.setHtmlBody(
      EventCheckInService.buildQrPassHtml(
        greeting,
        'Registration Confirmed!',
        'Great news! Your seat for ' +
          eventProduct.Name +
          ' is officially confirmed.',
        eventProduct.Name,
        eventDate,
        bookingRef,
        'Please show this QR pass at the entrance for a smooth check-in.'
      )
    );
    if (oweaId != null) {
      mail.setOrgWideEmailAddressId(oweaId);
    }
    Messaging.EmailFileAttachment calendarInvite = EventCheckInService.buildCalendarInviteAttachment(
      eventProduct.Name,
      eventProduct.Start_DateTime__c,
      bookingRef,
      'CloudMeet Registration Confirmed - Booking Reference: ' + bookingRef
    );
    if (calendarInvite != null) {
      mail.setFileAttachments(
        new List<Messaging.EmailFileAttachment>{ calendarInvite }
      );
    }
    return mail;
  }

  public static void sendConfirmationEmail(
    Id opportunityId,
    String recipientEmail,
    String firstName,
    Product2 eventProduct
  ) {
    if (String.isBlank(recipientEmail) || eventProduct == null) {
      return;
    }

    try {
      String bookingRef = '';
      if (opportunityId != null) {
        List<Opportunity> savedOpps = [
          SELECT Booking_Reference__c
          FROM Opportunity
          WHERE Id = :opportunityId
          WITH SYSTEM_MODE
          LIMIT 1
        ];
        if (
          !savedOpps.isEmpty() &&
          String.isNotBlank(savedOpps[0].Booking_Reference__c)
        ) {
          bookingRef = savedOpps[0].Booking_Reference__c;
        }
      }
      if (String.isBlank(bookingRef)) {
        bookingRef = String.valueOf(opportunityId);
      }

      List<OrgWideEmailAddress> owes = [
        SELECT Id
        FROM OrgWideEmailAddress
        WHERE Address = 'workevoqdipak@gmail.com'
        WITH SYSTEM_MODE
        LIMIT 1
      ];

      String greeting = String.isBlank(firstName) ? 'there' : firstName;
      Id oweaId = owes.isEmpty() ? null : owes[0].Id;
      Messaging.SingleEmailMessage mail = buildConfirmationMessage(
        recipientEmail,
        greeting,
        bookingRef,
        eventProduct,
        oweaId
      );

      dispatchEmails(new List<Messaging.SingleEmailMessage>{ mail });
    } catch (Exception ex) {
      System.debug(
        LoggingLevel.ERROR,
        'Confirmation email failed: ' + ex.getMessage()
      );
    }
  }

  @TestVisible
  private static Id resolveInternalOwnerId(Id preferredOwnerId) {
    if (preferredOwnerId != null) {
      List<User> preferred = [
        SELECT Id
        FROM User
        WHERE
          Id = :preferredOwnerId
          AND IsActive = TRUE
          AND UserType = 'Standard'
          AND Profile.UserLicense.Name = 'Salesforce'
        WITH SYSTEM_MODE
        LIMIT 1
      ];
      if (!preferred.isEmpty()) {
        return preferred[0].Id;
      }
    }

    List<User> organizers = [
      SELECT Id
      FROM User
      WHERE
        IsActive = TRUE
        AND UserType = 'Standard'
        AND Profile.Name = 'Event_Organizer'
        AND Profile.UserLicense.Name = 'Salesforce'
      WITH SYSTEM_MODE
      LIMIT 1
    ];
    if (!organizers.isEmpty()) {
      return organizers[0].Id;
    }

    List<User> admins = [
      SELECT Id
      FROM User
      WHERE
        IsActive = TRUE
        AND UserType = 'Standard'
        AND Profile.Name = 'System Administrator'
      WITH SYSTEM_MODE
      LIMIT 1
    ];
    return admins.isEmpty() ? null : admins[0].Id;
  }

  public static String processFullEventWaitlist(
    Map<String, Object> data,
    Contact existingContact,
    Product2 selectedProduct,
    Id ownerId,
    Boolean isGuest
  ) {
    String email = getText(data, 'email').toLowerCase();
    createWaitlistLead(data, email, selectedProduct, ownerId, isGuest);
    return isGuest ? 'REQUEST_RECEIVED' : 'WAITLIST_ADDED';
  }

  private static String buildOutreachNote(
    String prefix,
    String eventName,
    String qualification,
    String yearsOfExperience
  ) {
    String note = prefix + ': ' + eventName;
    if (String.isNotBlank(qualification)) {
      note += ' | Qualification: ' + qualification;
    }
    if (String.isNotBlank(yearsOfExperience)) {
      note += ' | Experience: ' + yearsOfExperience + ' yrs';
    }
    return note;
  }

  private static void createWaitlistLead(
    Map<String, Object> data,
    String email,
    Product2 selectedProduct,
    Id ownerId,
    Boolean isGuest
  ) {
    String note = buildOutreachNote(
      'Waitlist event',
      selectedProduct.Name,
      getText(data, 'qualification'),
      getText(data, 'yearsOfExperience')
    );

    DuplicateWarningInfo dupInfo = buildDuplicateWarning(email);

    String firstName = getText(data, 'firstName');
    String lastName = getText(data, 'lastName');
    String company = getText(data, 'company');

    Lead waitlistLead = new Lead(
      OwnerId = ownerId != null ? ownerId : UserInfo.getUserId(),
      FirstName = firstName,
      LastName = lastName,
      Email = email,
      Phone = getText(data, 'phone'),
      Company = String.isBlank(company)
        ? (firstName + ' ' + lastName)
        : company,
      Title = getText(data, 'jobTitle'),
      LeadSource = WAITLIST_LEAD_SOURCE,
      Status = OPEN_LEAD_STATUS,
      Event_Product__c = selectedProduct.Id,
      Potential_Duplicate__c = dupInfo.isDuplicate,
      Duplicate_Warning__c = dupInfo.warningText,
      Description = note
    );
    Database.insert(
      waitlistLead,
      allowDuplicateDmlOptions(),
      isGuest ? AccessLevel.SYSTEM_MODE : AccessLevel.USER_MODE
    );
  }

  /**
   * Notifies open Event Waitlist leads when a seat reopens on a full upcoming event
   * and marks notified leads as Working - Contacted to prevent duplicate alerts.
   */
  public static void notifyWaitlistSeatReopened(
    Map<Id, Product2> reopenedProductsById
  ) {
    if (reopenedProductsById == null || reopenedProductsById.isEmpty()) {
      return;
    }

    try {
      List<Lead> waitlistLeads = [
        SELECT Id, FirstName, Email, Event_Product__c
        FROM Lead
        WHERE
          Event_Product__c IN :reopenedProductsById.keySet()
          AND LeadSource = :WAITLIST_LEAD_SOURCE
          AND Status = :OPEN_LEAD_STATUS
          AND IsConverted = FALSE
          AND Email != NULL
        WITH SYSTEM_MODE
        LIMIT 200
      ];

      if (waitlistLeads.isEmpty()) {
        return;
      }

      List<OrgWideEmailAddress> owes = [
        SELECT Id
        FROM OrgWideEmailAddress
        WHERE Address = 'workevoqdipak@gmail.com'
        WITH SYSTEM_MODE
        LIMIT 1
      ];
      Id oweaId = owes.isEmpty() ? null : owes[0].Id;
      String portalUrl = getPortalBaseUrl();

      List<Messaging.SingleEmailMessage> mails = new List<Messaging.SingleEmailMessage>();
      List<Lead> leadsToUpdate = new List<Lead>();

      for (Lead wl : waitlistLeads) {
        Product2 prod = reopenedProductsById.get(wl.Event_Product__c);
        if (prod == null || String.isBlank(wl.Email)) {
          continue;
        }

        String greeting = String.isBlank(wl.FirstName) ? 'there' : wl.FirstName;
        String eventDate = prod.Start_DateTime__c != null
          ? prod.Start_DateTime__c.format(
              'MMMM dd, yyyy hh:mm a',
              'Asia/Kolkata'
            ) + ' IST'
          : 'TBC';
        String portalLine = String.isNotBlank(portalUrl)
          ? '\n\nReserve your seat now on CloudMeet: ' + portalUrl
          : '';

        String plainBody =
          'Hi ' +
          greeting +
          ',\n\n' +
          'Good news! A seat has just reopened for ' +
          prod.Name +
          '.\n\n' +
          'Date and Time: ' +
          eventDate +
          '\n' +
          'Seats Remaining: ' +
          Integer.valueOf(prod.Remaining_Seats__c) +
          portalLine +
          '\n\n' +
          'Spots fill quickly on a first-come, first-served basis.\n\n' +
          'Warm regards,\n' +
          'The CloudMeet Team';

        String ctaBlock = String.isNotBlank(portalUrl)
          ? '<p style="margin:20px 0;"><a href="' +
            portalUrl.escapeHtml4() +
            '" ' +
            'style="display:inline-block;background:#4671B7;color:#ffffff;text-decoration:none;' +
            'padding:11px 20px;border-radius:8px;font-weight:600;">Reserve Seat on CloudMeet</a></p>'
          : '';

        String htmlBody =
          '<div style="font-family:Arial,Helvetica,sans-serif;max-width:560px;margin:0 auto;color:#333333;line-height:1.6;">' +
          '<div style="background:#4671B7;color:#ffffff;padding:22px 24px;border-radius:12px 12px 0 0;">' +
          '<p style="margin:0 0 4px;font-size:11px;letter-spacing:0.12em;text-transform:uppercase;color:#E0F2FE;font-weight:700;">CloudMeet Waitlist</p>' +
          '<h2 style="margin:0;font-size:20px;">A Seat Just Reopened!</h2>' +
          '</div>' +
          '<div style="padding:24px;border:1px solid #E5E7EB;border-top:none;border-radius:0 0 12px 12px;background:#ffffff;">' +
          '<p style="margin:0 0 12px;">Hi ' +
          greeting.escapeHtml4() +
          ',</p>' +
          '<p style="margin:0 0 14px;">A spot just became available for <strong>' +
          prod.Name.escapeHtml4() +
          '</strong>.</p>' +
          '<p style="margin:0 0 6px;"><strong>Date &amp; Time:</strong> ' +
          eventDate.escapeHtml4() +
          '</p>' +
          '<p style="margin:0 0 14px;"><strong>Available Seats:</strong> ' +
          Integer.valueOf(prod.Remaining_Seats__c) +
          '</p>' +
          ctaBlock +
          '<p style="margin:0 0 14px;">Seats are allocated on a first-come, first-served basis.</p>' +
          '<p style="margin:0;color:#6B7280;">Warm regards,<br/>The CloudMeet Team</p>' +
          '</div></div>';

        Messaging.SingleEmailMessage mail = new Messaging.SingleEmailMessage();
        mail.setToAddresses(new List<String>{ wl.Email });
        mail.setSubject('Seat available: ' + prod.Name);
        mail.setPlainTextBody(plainBody);
        mail.setHtmlBody(htmlBody);
        if (oweaId != null) {
          mail.setOrgWideEmailAddressId(oweaId);
        }
        mails.add(mail);

        leadsToUpdate.add(new Lead(Id = wl.Id, Status = CONTACTED_LEAD_STATUS));
      }

      if (!mails.isEmpty()) {
        dispatchEmails(mails);
        logSaveErrors(
          'Waitlist lead status update',
          Database.update(leadsToUpdate, false, AccessLevel.SYSTEM_MODE)
        );
      }
    } catch (Exception ex) {
      System.debug(
        LoggingLevel.ERROR,
        'Waitlist seat alert failed: ' + ex.getMessage()
      );
    }
  }

  /**
   * Option B: Creates one unconverted 'VIP Rejected' Lead per rejected VIP
   * Opportunity, flagged with soft duplicate warning metadata. Never rolls back
   * VIP rejection on error.
   */
  public static void createLeadsForRejectedVIPs(
    List<Opportunity> rejectedOpps
  ) {
    if (rejectedOpps == null || rejectedOpps.isEmpty()) {
      return;
    }

    try {
      Set<Id> oppIds = new Set<Id>();
      for (Opportunity opp : rejectedOpps) {
        if (opp.Id != null) {
          oppIds.add(opp.Id);
        }
      }
      if (oppIds.isEmpty()) {
        return;
      }

      List<Opportunity> detailedOpps = [
        SELECT
          Id,
          Attendee__c,
          Attendee__r.FirstName,
          Attendee__r.LastName,
          Attendee__r.Email,
          Attendee__r.Phone,
          Attendee__r.Title,
          Attendee__r.Account.Name,
          Event_Product__c,
          Event_Product__r.Name,
          Event_Product__r.CreatedById,
          Submitted_Company__c,
          Submitted_Job_Title__c,
          Qualification__c,
          Years_of_Experience__c
        FROM Opportunity
        WHERE Id IN :oppIds AND Attendee__c != NULL
        WITH SYSTEM_MODE
      ];

      if (detailedOpps.isEmpty()) {
        return;
      }

      Set<String> emails = new Set<String>();
      Set<Id> creatorIds = new Set<Id>();
      for (Opportunity opp : detailedOpps) {
        if (String.isNotBlank(opp.Attendee__r.Email)) {
          emails.add(opp.Attendee__r.Email.trim().toLowerCase());
        }
        if (
          opp.Event_Product__r != null &&
          opp.Event_Product__r.CreatedById != null
        ) {
          creatorIds.add(opp.Event_Product__r.CreatedById);
        }
      }
      if (emails.isEmpty()) {
        return;
      }

      Map<Id, User> activeCreators = creatorIds.isEmpty()
        ? new Map<Id, User>()
        : new Map<Id, User>(
            [
              SELECT Id
              FROM User
              WHERE
                Id IN :creatorIds
                AND IsActive = TRUE
                AND UserType = 'Standard'
                AND Profile.UserLicense.Name = 'Salesforce'
              WITH SYSTEM_MODE
            ]
          );

      Id fallbackOwnerId = resolveInternalOwnerId(null);
      Map<String, DuplicateWarningInfo> warningsByEmail = buildDuplicateWarnings(
        emails
      );
      Database.DmlOptions dmlOpts = allowDuplicateDmlOptions();
      dmlOpts.optAllOrNone = false;
      List<Lead> leadsToInsert = new List<Lead>();

      for (Opportunity opp : detailedOpps) {
        if (opp.Attendee__r == null || String.isBlank(opp.Attendee__r.Email)) {
          continue;
        }
        String email = opp.Attendee__r.Email.trim().toLowerCase();
        String eventName = opp.Event_Product__r != null
          ? opp.Event_Product__r.Name
          : 'Event';
        String qualification = opp.Qualification__c;
        String experience = opp.Years_of_Experience__c != null
          ? String.valueOf(opp.Years_of_Experience__c.stripTrailingZeros())
          : '';
        String note = buildOutreachNote(
          'VIP request rejected',
          eventName,
          qualification,
          experience
        );

        Id creatorId = opp.Event_Product__r != null
          ? opp.Event_Product__r.CreatedById
          : null;
        Id leadOwnerId = (creatorId != null &&
          activeCreators.containsKey(creatorId))
          ? creatorId
          : (fallbackOwnerId != null ? fallbackOwnerId : UserInfo.getUserId());

        String firstName = opp.Attendee__r.FirstName;
        String lastName = String.isBlank(opp.Attendee__r.LastName)
          ? 'Attendee'
          : opp.Attendee__r.LastName;
        String company = String.isNotBlank(opp.Submitted_Company__c)
          ? opp.Submitted_Company__c
          : (opp.Attendee__r.Account != null &&
              String.isNotBlank(opp.Attendee__r.Account.Name))
              ? opp.Attendee__r.Account.Name
              : ((String.isBlank(firstName) ? '' : firstName + ' ') + lastName)
                  .trim();
        String title = String.isNotBlank(opp.Submitted_Job_Title__c)
          ? opp.Submitted_Job_Title__c
          : opp.Attendee__r.Title;

        DuplicateWarningInfo dupInfo = warningsByEmail.get(email);
        Lead rejectedLead = new Lead(
          OwnerId = leadOwnerId,
          FirstName = firstName,
          LastName = lastName,
          Email = email,
          Phone = opp.Attendee__r.Phone,
          Company = company.left(255),
          Title = String.isBlank(title) ? null : title.left(128),
          LeadSource = VIP_REJECTED_LEAD_SOURCE,
          Status = OPEN_LEAD_STATUS,
          Event_Product__c = opp.Event_Product__c,
          Potential_Duplicate__c = dupInfo != null && dupInfo.isDuplicate,
          Duplicate_Warning__c = dupInfo != null ? dupInfo.warningText : null,
          Description = note
        );
        leadsToInsert.add(rejectedLead);
      }

      if (!leadsToInsert.isEmpty()) {
        logSaveErrors(
          'Rejected VIP Lead insert',
          Database.insert(leadsToInsert, dmlOpts, AccessLevel.SYSTEM_MODE)
        );
      }
    } catch (Exception ex) {
      System.debug(
        LoggingLevel.ERROR,
        'Rejected VIP Lead creation failed: ' + ex.getMessage()
      );
    }
  }

  public static void addContactsToOutreachCampaign(Set<Id> contactIds) {
    if (contactIds == null || contactIds.isEmpty()) {
      return;
    }

    try {
      List<Campaign> campaigns = [
        SELECT Id
        FROM Campaign
        WHERE Name = :OUTREACH_CAMPAIGN_NAME AND IsActive = TRUE
        WITH SYSTEM_MODE
        LIMIT 1
      ];

      Id campaignId;
      if (!campaigns.isEmpty()) {
        campaignId = campaigns[0].Id;
      } else {
        List<Campaign> inactiveMatches = [
          SELECT Id, IsActive
          FROM Campaign
          WHERE Name = :OUTREACH_CAMPAIGN_NAME
          WITH SYSTEM_MODE
          LIMIT 1
        ];
        if (!inactiveMatches.isEmpty()) {
          campaignId = inactiveMatches[0].Id;
        } else {
          Campaign outreach = new Campaign(
            Name = OUTREACH_CAMPAIGN_NAME,
            IsActive = true,
            Status = 'In Progress',
            Type = 'Email',
            OwnerId = resolveMarketingOwnerId()
          );
          Database.insert(outreach, AccessLevel.SYSTEM_MODE);
          campaignId = outreach.Id;
        }
      }

      Set<Id> alreadyMembers = new Set<Id>();
      for (CampaignMember cm : [
        SELECT ContactId
        FROM CampaignMember
        WHERE CampaignId = :campaignId AND ContactId IN :contactIds
        WITH SYSTEM_MODE
      ]) {
        alreadyMembers.add(cm.ContactId);
      }

      List<CampaignMember> toInsert = new List<CampaignMember>();
      for (Id cId : contactIds) {
        if (cId != null && !alreadyMembers.contains(cId)) {
          toInsert.add(
            new CampaignMember(CampaignId = campaignId, ContactId = cId)
          );
        }
      }

      if (!toInsert.isEmpty()) {
        logSaveErrors(
          'CampaignMember insert',
          Database.insert(toInsert, false, AccessLevel.SYSTEM_MODE)
        );
      }
    } catch (Exception ex) {
      System.debug(
        LoggingLevel.ERROR,
        'Outreach campaign sync failed: ' + ex.getMessage()
      );
    }
  }

  private static void logSaveErrors(
    String context,
    Database.SaveResult[] results
  ) {
    for (Database.SaveResult sr : results) {
      if (!sr.isSuccess()) {
        for (Database.Error err : sr.getErrors()) {
          System.debug(
            LoggingLevel.ERROR,
            context + ' error: ' + err.getMessage()
          );
        }
      }
    }
  }

  private static Id resolveMarketingOwnerId() {
    List<User> organizers = [
      SELECT Id
      FROM User
      WHERE
        IsActive = TRUE
        AND UserType = 'Standard'
        AND UserPermissionsMarketingUser = TRUE
        AND Profile.Name = 'Event_Organizer'
      WITH SYSTEM_MODE
      LIMIT 1
    ];
    if (!organizers.isEmpty()) {
      return organizers[0].Id;
    }

    List<User> admins = [
      SELECT Id
      FROM User
      WHERE
        IsActive = TRUE
        AND UserType = 'Standard'
        AND UserPermissionsMarketingUser = TRUE
        AND Profile.Name = 'System Administrator'
      WITH SYSTEM_MODE
      LIMIT 1
    ];
    if (!admins.isEmpty()) {
      return admins[0].Id;
    }

    return resolveInternalOwnerId(null);
  }

  private static String getText(Map<String, Object> data, String key) {
    Object value = data.get(key);
    return value == null ? '' : String.valueOf(value).trim();
  }

  /**
   * @description Privacy-safe registration status lookup for portal visitors.
   *              Requires Email AND either Booking Reference (e.g. BOOK-0031) or Last Name
   *              so strangers cannot look up bookings by email alone.
   */
  @AuraEnabled
  public static List<Map<String, Object>> lookupRegistration(
    String email,
    String verification
  ) {
    String normalizedEmail = String.isNotBlank(email)
      ? email.trim().toLowerCase()
      : '';
    String token = String.isNotBlank(verification) ? verification.trim() : '';

    if (String.isBlank(normalizedEmail) || String.isBlank(token)) {
      throw new AuraHandledException(
        'Please enter both your Email and Booking Reference (or Last Name).'
      );
    }

    List<Map<String, Object>> results = new List<Map<String, Object>>();
    String tokenLower = token.toLowerCase();

    // 1. Confirmed / Approved / Pending / Rejected Opportunities matching Email + (BookingRef or LastName)
    for (Opportunity opp : [
      SELECT
        Booking_Reference__c,
        StageName,
        Payment_Status__c,
        Checked_In__c,
        Attendee__r.LastName,
        Event_Product__r.Name,
        Event_Product__r.Start_DateTime__c,
        CreatedDate
      FROM Opportunity
      WHERE Attendee__r.Email = :normalizedEmail AND Event_Product__c != NULL
      WITH SYSTEM_MODE
      ORDER BY CreatedDate DESC
      LIMIT 25
    ]) {
      Boolean refMatches =
        String.isNotBlank(opp.Booking_Reference__c) &&
        opp.Booking_Reference__c.equalsIgnoreCase(token);
      Boolean nameMatches =
        String.isNotBlank(opp.Attendee__r?.LastName) &&
        opp.Attendee__r.LastName.trim().toLowerCase() == tokenLower;

      if (!refMatches && !nameMatches) {
        continue;
      }

      String tone = 'info';
      if (opp.StageName == 'Confirmed' || opp.StageName == 'Approved') {
        tone = 'success';
      } else if (opp.StageName == 'Pending Approval') {
        tone = 'vip';
      } else if (
        opp.StageName == 'Rejected' ||
        opp.StageName == 'Closed Lost'
      ) {
        tone = 'error';
      }

      results.add(
        new Map<String, Object>{
          'id' => opp.Id,
          'eventName' => opp.Event_Product__r?.Name,
          'eventDate' => opp.Event_Product__r?.Start_DateTime__c != null
            ? opp.Event_Product__r.Start_DateTime__c.format(
                'MMM dd, yyyy hh:mm a',
                'Asia/Kolkata'
              ) + ' IST'
            : 'TBC',
          'bookingReference' => opp.Booking_Reference__c,
          'statusLabel' => opp.StageName == 'Approved'
            ? 'VIP Approved'
            : (opp.StageName == 'Closed Lost' &&
                opp.Payment_Status__c == 'Refunded'
                ? 'Cancelled & Refunded'
                : opp.StageName),
          'statusTone' => tone,
          'paymentStatus' => opp.Payment_Status__c,
          'checkedIn' => opp.Checked_In__c == true,
          'paymentUrl' => null
        }
      );
    }

    // 2. Active pre-conversion Leads (Pending Payment, Pending VIP Approval, VIP Approved - Awaiting Payment, Waitlist)
    for (Lead l : [
      SELECT
        Id,
        LastName,
        Status,
        LeadSource,
        Group_Key__c,
        Is_VIP_Request__c,
        Payment_URL__c,
        Event_Product__r.Name,
        Event_Product__r.Start_DateTime__c,
        CreatedDate
      FROM Lead
      WHERE
        Email = :normalizedEmail
        AND IsConverted = FALSE
        AND Event_Product__c != NULL
        AND (LastName = :token
        OR Status IN (
          'Pending Payment',
          'Pending VIP Approval',
          'VIP Approved - Awaiting Payment'
        ))
      WITH SYSTEM_MODE
      ORDER BY CreatedDate DESC
      LIMIT 10
    ]) {
      if (
        String.isBlank(l.LastName) ||
        l.LastName.trim().toLowerCase() != tokenLower
      ) {
        continue;
      }

      String tone = 'warning';
      if (
        l.Status == 'Pending VIP Approval' ||
        l.Status == 'VIP Approved - Awaiting Payment'
      ) {
        tone = 'vip';
      } else if (
        l.LeadSource == 'VIP Rejected' ||
        l.Status == 'Closed - Not Converted'
      ) {
        tone = 'error';
      }

      String payUrl = null;
      if (
        l.Status == 'Pending Payment' ||
        l.Status == 'VIP Approved - Awaiting Payment'
      ) {
        payUrl = String.isNotBlank(l.Payment_URL__c)
          ? l.Payment_URL__c
          : (String.isNotBlank(l.Group_Key__c)
              ? buildPortalCheckoutUrl(l.Id, l.Group_Key__c)
              : null);
      }

      results.add(
        new Map<String, Object>{
          'id' => l.Id,
          'eventName' => l.Event_Product__r?.Name,
          'eventDate' => l.Event_Product__r?.Start_DateTime__c != null
            ? l.Event_Product__r.Start_DateTime__c.format(
                'MMM dd, yyyy hh:mm a',
                'Asia/Kolkata'
              ) + ' IST'
            : 'TBC',
          'bookingReference' => l.Is_VIP_Request__c ? 'VIP Request' : 'Pending',
          'statusLabel' => l.Status,
          'statusTone' => tone,
          'paymentStatus' => payUrl != null ? 'Awaiting Payment' : null,
          'checkedIn' => false,
          'paymentUrl' => payUrl
        }
      );
    }

    return results;
  }
}
