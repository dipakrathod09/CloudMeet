public with sharing class EventController {
  private static final String CONFIRMED_STAGE = 'Confirmed';
  private static final String PENDING_STAGE = 'Pending Approval';
  private static final String APPROVED_STAGE = 'Approved';

  // ==========================================
  // 1. FETCH UPCOMING EVENTS (PRODUCT2)
  // ==========================================

  @AuraEnabled(cacheable=true)
  public static List<Product2> getOpenEvents() {
    Datetime startTime = System.now();
    Datetime endTime = startTime.addMonths(
      PublicRegistrationService.getDiscoveryWindowMonths()
    );
    Id eventRtId = PublicRegistrationService.getEventProductRecordTypeId();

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
      WITH USER_MODE
      ORDER BY Start_DateTime__c ASC
      LIMIT 200
    ];
  }

  // ==========================================
  // 1B. GET PAYMENT STATUS
  // ==========================================

  @AuraEnabled
  public static Map<String, Object> getPaymentStatus(String paymentLinkId) {
    try {
      return PublicRegistrationService.getPaymentStatus(paymentLinkId);
    } catch (AuraHandledException ex) {
      throw ex;
    } catch (Exception ex) {
      throw new AuraHandledException('Unable to retrieve payment status.');
    }
  }

  // ==========================================
  // 2. PROCESS REGISTRATION (OPPORTUNITY)
  // ==========================================

  @AuraEnabled
  public static String registerCandidate(Map<String, Object> data) {
    validateInput(data);

    if (UserInfo.getUserType() == 'Guest') {
      return PublicRegistrationService.register(data);
    }

    // Verify reCAPTCHA BEFORE setting Savepoint (callouts cannot follow Savepoint)
    if (!RecaptchaService.verifyToken(getText(data, 'captchaToken'))) {
      return 'CAPTCHA_FAILED';
    }

    Id productId = Id.valueOf(getText(data, 'eventId'));
    Id eventRtId = PublicRegistrationService.getEventProductRecordTypeId();
    Datetime nowTime = System.now();
    Datetime endTime = nowTime.addMonths(
      PublicRegistrationService.getDiscoveryWindowMonths()
    );

    List<Product2> precheck = [
      SELECT Id, Ticket_Price__c
      FROM Product2
      WHERE
        Id = :productId
        AND RecordTypeId = :eventRtId
        AND Published__c = TRUE
        AND Start_DateTime__c >= :nowTime
        AND Start_DateTime__c <= :endTime
      WITH USER_MODE
      LIMIT 1
    ];
    if (precheck.isEmpty()) {
      throw new AuraHandledException('This event is no longer available.');
    }
    if (
      precheck[0].Ticket_Price__c != null &&
      precheck[0].Ticket_Price__c > 0
    ) {
      return PublicRegistrationService.register(data, false);
    }

    Savepoint sp = Database.setSavepoint();

    try {
      List<Product2> products = [
        SELECT
          Id,
          Name,
          Start_DateTime__c,
          Remaining_Seats__c,
          Allow_Special_Requests__c,
          Ticket_Price__c
        FROM Product2
        WHERE
          Id = :productId
          AND RecordTypeId = :eventRtId
          AND Published__c = TRUE
          AND Start_DateTime__c >= :nowTime
          AND Start_DateTime__c <= :endTime
        WITH USER_MODE
        FOR UPDATE
      ];

      if (products.isEmpty()) {
        throw new AuraHandledException('This event is no longer available.');
      }

      Product2 selectedProduct = products[0];
      if (
        selectedProduct.Ticket_Price__c != null &&
        selectedProduct.Ticket_Price__c > 0
      ) {
        Database.rollback(sp);
        return PublicRegistrationService.register(data, false);
      }

      List<Map<String, String>> attendees = PublicRegistrationService.parseAttendees(
        data
      );
      Integer requestedSeats = attendees.size();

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

      if (PublicRegistrationService.exceedsPerEmailCap(productId, attendees)) {
        return 'ALREADY_REGISTERED';
      }

      if (
        selectedProduct.Remaining_Seats__c <= 0 &&
        !selectedProduct.Allow_Special_Requests__c
      ) {
        return PublicRegistrationService.processFullEventWaitlist(
          data,
          null,
          selectedProduct,
          UserInfo.getUserId(),
          false
        );
      }

      String bookingStage = selectedProduct.Remaining_Seats__c > 0
        ? CONFIRMED_STAGE
        : PENDING_STAGE;

      String groupKey = PublicRegistrationService.resolveGroupKey(data);
      PublicRegistrationService.createGroupFreeBookings(
        attendees,
        selectedProduct,
        UserInfo.getUserId(),
        bookingStage,
        groupKey,
        false,
        false
      );

      return bookingStage;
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
  // 3. INPUT VALIDATION
  // ==========================================

  private static void validateInput(Map<String, Object> data) {
    if (data == null) {
      throw new AuraHandledException('Registration details are required.');
    }

    Map<String, Integer> requiredFields = new Map<String, Integer>{
      'firstName' => 40,
      'lastName' => 80,
      'email' => 80,
      'jobTitle' => 128,
      'qualification' => 100,
      'eventId' => 18
    };

    Map<String, Integer> optionalFields = new Map<String, Integer>{
      'phone' => 40,
      'company' => 255
    };

    for (String field : requiredFields.keySet()) {
      String value = getText(data, field);
      if (String.isBlank(value) || value.length() > requiredFields.get(field)) {
        throw new AuraHandledException('Invalid or missing field: ' + field);
      }
    }

    for (String field : optionalFields.keySet()) {
      String value = getText(data, field);
      if (
        !String.isBlank(value) && value.length() > optionalFields.get(field)
      ) {
        throw new AuraHandledException('Field too long: ' + field);
      }
    }

    String email = getText(data, 'email');
    if (!Pattern.matches('^[^\\s@]+@[^\\s@]+\\.[^\\s@]+$', email)) {
      throw new AuraHandledException('Enter a valid email address.');
    }

    String yearsVal = getText(data, 'yearsOfExperience');
    if (
      String.isBlank(yearsVal) ||
      !Pattern.matches('^[0-9]{1,3}$', yearsVal) ||
      Integer.valueOf(yearsVal) > 100
    ) {
      throw new AuraHandledException('Enter valid years of experience.');
    }

    try {
      Id productId = Id.valueOf(getText(data, 'eventId'));
      if (productId.getSObjectType() != Product2.SObjectType) {
        throw new AuraHandledException('Invalid Event.');
      }
    } catch (Exception ex) {
      throw new AuraHandledException('Invalid Event ID.');
    }
  }

  private static String getText(Map<String, Object> data, String key) {
    Object value = data.get(key);
    return value == null ? '' : String.valueOf(value).trim();
  }
}
