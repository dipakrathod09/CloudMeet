/**
 * @description Portal support service for creating and tracking attendee Cases
 *              from Track Registration ("Need Help?") using privacy-safe verification.
 */
public without sharing class CaseSupportService {
  private static final Set<String> VALID_CATEGORIES = new Set<String>{
    'Payment / Refund',
    'Registration / VIP',
    'QR Pass / Technical',
    'General Inquiry'
  };

  /**
   * @description Creates a support Case from Track Registration after verifying the
   *              attendee owns the email and booking token (Booking Ref or Last Name).
   */
  @AuraEnabled
  public static Map<String, Object> createSupportCase(
    String email,
    String verification,
    String bookingReference,
    String category,
    String subject,
    String description
  ) {
    String normalizedEmail = normalizeEmail(email);
    String token = normalizeText(verification);
    String cleanSubject = normalizeText(subject);
    String cleanDesc = normalizeText(description);
    String cleanRef = normalizeText(bookingReference);
    String chosenCategory = VALID_CATEGORIES.contains(category)
      ? category
      : 'General Inquiry';

    if (String.isBlank(normalizedEmail) || String.isBlank(token)) {
      throw new AuraHandledException(
        'Please verify your Email and Booking Reference (or Last Name) first.'
      );
    }
    if (String.isBlank(cleanSubject)) {
      throw new AuraHandledException(
        'Please enter a short summary of your issue.'
      );
    }

    // Verify ownership using Track Registration lookup before linking any records
    List<Map<String, Object>> verifiedRegistrations = PublicRegistrationService.lookupRegistration(
      normalizedEmail,
      token
    );
    if (verifiedRegistrations.isEmpty()) {
      throw new AuraHandledException(
        'No matching registration was found for that Email and Booking Reference / Last Name.'
      );
    }

    // Only allow linking a bookingReference that belongs to the verified result set
    String verifiedRef;
    for (Map<String, Object> reg : verifiedRegistrations) {
      String rowRef = reg.get('bookingReference') != null
        ? String.valueOf(reg.get('bookingReference'))
        : null;
      if (
        String.isNotBlank(cleanRef) &&
        String.isNotBlank(rowRef) &&
        rowRef.equalsIgnoreCase(cleanRef)
      ) {
        verifiedRef = rowRef;
        break;
      }
      if (verifiedRef == null && String.isNotBlank(rowRef)) {
        verifiedRef = rowRef;
      }
    }

    Case supportCase = new Case(
      Subject = cleanSubject.left(255),
      Description = cleanDesc,
      SuppliedEmail = normalizedEmail,
      Origin = 'Portal',
      Case_Category__c = chosenCategory,
      Booking_Reference__c = verifiedRef,
      Priority = chosenCategory == 'Payment / Refund' ? 'High' : 'Medium'
    );

    Database.DmlOptions dmlOpts = new Database.DmlOptions();
    dmlOpts.assignmentRuleHeader.useDefaultRule = true;
    dmlOpts.optAllOrNone = true;

    Database.SaveResult sr = Database.insert(
      supportCase,
      dmlOpts,
      AccessLevel.SYSTEM_MODE
    );
    if (!sr.isSuccess()) {
      throw new AuraHandledException(sr.getErrors()[0].getMessage());
    }

    Case created = [
      SELECT
        Id,
        CaseNumber,
        Subject,
        Status,
        Priority,
        Case_Category__c,
        Booking_Reference__c,
        OwnerId,
        Owner.Name,
        CreatedDate
      FROM Case
      WHERE Id = :sr.getId()
      WITH SYSTEM_MODE
      LIMIT 1
    ];

    Map<Id, String> queueNames = loadQueueNames(new List<Case>{ created });
    return toCaseDto(created, queueNames);
  }

  /**
   * @description Privacy-safe lookup returning support Cases tied to the verified attendee.
   */
  @AuraEnabled
  public static List<Map<String, Object>> getSupportCases(
    String email,
    String verification
  ) {
    String normalizedEmail = normalizeEmail(email);
    String token = normalizeText(verification);
    if (String.isBlank(normalizedEmail) || String.isBlank(token)) {
      return new List<Map<String, Object>>();
    }

    // Require a verified registration matching the email + token
    List<Map<String, Object>> verifiedRegs = PublicRegistrationService.lookupRegistration(
      normalizedEmail,
      token
    );
    if (verifiedRegs.isEmpty()) {
      return new List<Map<String, Object>>();
    }

    List<Case> cases = [
      SELECT
        Id,
        CaseNumber,
        Subject,
        Status,
        Priority,
        Case_Category__c,
        Booking_Reference__c,
        OwnerId,
        Owner.Name,
        CreatedDate
      FROM Case
      WHERE SuppliedEmail = :normalizedEmail OR Contact.Email = :normalizedEmail
      WITH SYSTEM_MODE
      ORDER BY CreatedDate DESC
      LIMIT 15
    ];
    Map<Id, String> queueNames = loadQueueNames(cases);
    List<Map<String, Object>> results = new List<Map<String, Object>>();
    for (Case c : cases) {
      results.add(toCaseDto(c, queueNames));
    }
    return results;
  }

  /**
   * @description Console Quick Action flow hook: resends the QR Entry Pass and
   *              calendar invite for a Case's linked Confirmed/Approved booking.
   */
  @InvocableMethod(
    label='Resend QR Pass & Invite'
    description='Resends the QR Entry Pass email and .ics calendar invite for the booking linked to a Case.'
  )
  public static List<String> resendQrPass(List<Id> caseIds) {
    List<String> outcomes = new List<String>();
    if (caseIds == null || caseIds.isEmpty()) {
      return outcomes;
    }

    Map<Id, Case> caseMap = new Map<Id, Case>(
      [
        SELECT
          Id,
          Status,
          SuppliedEmail,
          SuppliedName,
          Contact.Email,
          Contact.FirstName,
          Opportunity__c,
          Opportunity__r.StageName,
          Opportunity__r.Payment_Status__c,
          Opportunity__r.Attendee__r.Email,
          Opportunity__r.Attendee__r.FirstName,
          Opportunity__r.Event_Product__c,
          Opportunity__r.Event_Product__r.Id,
          Opportunity__r.Event_Product__r.Name,
          Opportunity__r.Event_Product__r.Start_DateTime__c,
          Opportunity__r.Event_Product__r.Family,
          Opportunity__r.Event_Product__r.Description
        FROM Case
        WHERE Id IN :caseIds
        WITH SYSTEM_MODE
      ]
    );

    List<Case> casesToUpdate = new List<Case>();
    List<CaseComment> commentsToInsert = new List<CaseComment>();

    for (Id cid : caseIds) {
      Case c = caseMap.get(cid);
      if (
        c == null ||
        c.Opportunity__c == null ||
        c.Opportunity__r?.Event_Product__c == null
      ) {
        outcomes.add(
          'No linked event booking (Opportunity) found on this Case.'
        );
        continue;
      }
      if (
        c.Opportunity__r.StageName != 'Confirmed' &&
        c.Opportunity__r.StageName != 'Approved'
      ) {
        outcomes.add(
          'Cannot resend QR pass because booking stage is ' +
            c.Opportunity__r.StageName +
            '.'
        );
        continue;
      }
      if (c.Opportunity__r.Payment_Status__c == 'Refunded') {
        outcomes.add(
          'Cannot resend QR pass because this booking was refunded.'
        );
        continue;
      }

      String recipientEmail = String.isNotBlank(
          c.Opportunity__r.Attendee__r?.Email
        )
        ? c.Opportunity__r.Attendee__r.Email
        : (String.isNotBlank(c.Contact?.Email)
            ? c.Contact.Email
            : c.SuppliedEmail);
      if (String.isBlank(recipientEmail)) {
        outcomes.add('No attendee email address found on the booking or Case.');
        continue;
      }

      String firstName = String.isNotBlank(
          c.Opportunity__r.Attendee__r?.FirstName
        )
        ? c.Opportunity__r.Attendee__r.FirstName
        : (String.isNotBlank(c.Contact?.FirstName)
            ? c.Contact.FirstName
            : c.SuppliedName);

      PublicRegistrationService.sendConfirmationEmail(
        c.Opportunity__c,
        recipientEmail,
        firstName,
        c.Opportunity__r.Event_Product__r
      );

      if (c.Status == 'New') {
        casesToUpdate.add(new Case(Id = c.Id, Status = 'Working'));
      }
      commentsToInsert.add(
        new CaseComment(
          ParentId = c.Id,
          IsPublished = true,
          CommentBody = 'Resent QR Entry Pass & calendar invite to ' +
            recipientEmail +
            '.'
        )
      );
      outcomes.add(
        'QR Entry Pass & calendar invite resent to ' + recipientEmail + '.'
      );
    }

    if (!casesToUpdate.isEmpty()) {
      Database.update(casesToUpdate, false, AccessLevel.SYSTEM_MODE);
    }
    if (!commentsToInsert.isEmpty()) {
      Database.insert(commentsToInsert, false, AccessLevel.SYSTEM_MODE);
    }
    return outcomes;
  }

  /**
   * @description Visualforce getter exposing published public FAQs as JSON
   *              for the Web-to-Case EventSupport portal page.
   */
  public String getPublicFaqsJson() {
    return JSON.serialize(queryKnowledge(null, null, true));
  }

  /**
   * @description Searches published public Knowledge articles (IsVisibleInPkb = true)
   *              for Experience Cloud attendee self-service before creating a Case.
   */
  @AuraEnabled(cacheable=true)
  public static List<Map<String, Object>> searchPublicFaqs(
    String searchKey,
    String caseCategory
  ) {
    return queryKnowledge(searchKey, caseCategory, true);
  }

  /**
   * @description Searches published CloudMeet Knowledge articles, filtering by
   *              CloudMeet_Support_Topics Data Category when a matching Case Category is passed.
   */
  @AuraEnabled(cacheable=true)
  public static List<Map<String, Object>> searchKnowledgeArticles(
    String searchKey,
    String caseCategory
  ) {
    return queryKnowledge(searchKey, caseCategory, false);
  }

  private static List<Map<String, Object>> queryKnowledge(
    String searchKey,
    String caseCategory,
    Boolean publicOnly
  ) {
    String term = String.isNotBlank(searchKey)
      ? '%' + searchKey.trim() + '%'
      : null;
    String soql =
      'SELECT Id, Title, Summary, Question__c, Answer__c, UrlName ' +
      'FROM Knowledge__kav ' +
      'WHERE PublishStatus = \'Online\' AND Language = \'en_US\'';
    if (publicOnly == true) {
      soql += ' AND IsVisibleInPkb = TRUE';
    }
    if (String.isNotBlank(term)) {
      soql += ' AND (Title LIKE :term OR Summary LIKE :term)';
    }
    String categoryApi = mapCaseCategoryToDataCategory(caseCategory);
    if (String.isNotBlank(categoryApi)) {
      soql +=
        ' WITH DATA CATEGORY CloudMeet_Support_Topics__c BELOW ' +
        categoryApi +
        '__c';
    }
    soql += ' WITH SYSTEM_MODE ORDER BY LastPublishedDate DESC LIMIT 10';

    List<Map<String, Object>> results = new List<Map<String, Object>>();
    for (Knowledge__kav kav : Database.query(soql)) {
      results.add(
        new Map<String, Object>{
          'id' => kav.Id,
          'title' => kav.Title,
          'summary' => kav.Summary,
          'question' => kav.Question__c,
          'displayQuestion' => String.isNotBlank(kav.Question__c)
            ? kav.Question__c
            : kav.Title,
          'answerHtml' => kav.Answer__c,
          'urlName' => kav.UrlName
        }
      );
    }
    return results;
  }

  private static String mapCaseCategoryToDataCategory(String caseCategory) {
    if (caseCategory == 'Payment / Refund') {
      return 'Payments_Refunds';
    }
    if (caseCategory == 'QR Pass / Technical') {
      return 'Tickets_QR_Passes';
    }
    if (caseCategory == 'Registration / VIP') {
      return 'VIP_Waitlist';
    }
    return null;
  }

  private static Map<Id, String> loadQueueNames(List<Case> cases) {
    Set<Id> queueIds = new Set<Id>();
    for (Case c : cases) {
      if (c.OwnerId != null && String.valueOf(c.OwnerId).startsWith('00G')) {
        queueIds.add(c.OwnerId);
      }
    }
    Map<Id, String> queueNames = new Map<Id, String>();
    if (!queueIds.isEmpty()) {
      for (Group g : [
        SELECT Id, Name
        FROM Group
        WHERE Id IN :queueIds AND Type = 'Queue'
        WITH SYSTEM_MODE
      ]) {
        queueNames.put(g.Id, g.Name);
      }
    }
    return queueNames;
  }

  private static Map<String, Object> toCaseDto(
    Case c,
    Map<Id, String> queueNames
  ) {
    String ownerName = queueNames.containsKey(c.OwnerId)
      ? queueNames.get(c.OwnerId)
      : c.Owner?.Name;
    return new Map<String, Object>{
      'id' => c.Id,
      'caseNumber' => c.CaseNumber,
      'subject' => c.Subject,
      'status' => c.Status,
      'priority' => c.Priority,
      'category' => c.Case_Category__c,
      'bookingReference' => c.Booking_Reference__c,
      'ownerName' => ownerName,
      'createdDate' => c.CreatedDate != null
        ? c.CreatedDate.format('MMM dd, yyyy hh:mm a', 'Asia/Kolkata') + ' IST'
        : ''
    };
  }

  private static String normalizeEmail(String email) {
    return String.isNotBlank(email) ? email.trim().toLowerCase() : '';
  }

  private static String normalizeText(String value) {
    return String.isNotBlank(value) ? value.trim() : '';
  }
}
