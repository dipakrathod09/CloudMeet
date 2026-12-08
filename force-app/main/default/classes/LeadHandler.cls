/**
 * Handler for Lead trigger to manage VIP approval transitions and payment link generation.
 */
public without sharing class LeadHandler {
  private static final Integer VIP_PAYMENT_EXPIRY_HOURS = 48;
  private static final Integer STANDARD_PAYMENT_EXPIRY_MINUTES = 60;

  private static Set<Id> processedLeadIds = new Set<Id>();
  @TestVisible
  public static Boolean skipPendingPaymentEvent = false;

  /**
   * Main entry point for Lead trigger events.
   */
  public static void applyChanges(List<Lead> newLeads, List<Lead> oldLeads) {
    if (newLeads == null || newLeads.isEmpty()) {
      return;
    }

    Map<Id, Lead> oldMap = new Map<Id, Lead>();
    if (oldLeads != null) {
      for (Lead old : oldLeads) {
        oldMap.put(old.Id, old);
      }
    }

    List<Lead> vipApprovedLeads = new List<Lead>();
    List<Lead> vipRejectedLeads = new List<Lead>();
    List<Lead> pendingPaymentLeads = new List<Lead>();

    for (Lead newLead : newLeads) {
      // Skip if already processed in this transaction
      if (processedLeadIds.contains(newLead.Id)) {
        continue;
      }

      Lead oldLead = oldMap.get(newLead.Id);

      // Check for VIP Approved transition
      if (
        hasStatusChanged(oldLead, newLead, 'VIP Approved - Awaiting Payment')
      ) {
        vipApprovedLeads.add(newLead);
        processedLeadIds.add(newLead.Id);
      }
      // Check for VIP Rejected transition
      else if (
        hasStatusChanged(oldLead, newLead, 'Closed - Not Converted') &&
        newLead.LeadSource == 'VIP Rejected'
      ) {
        vipRejectedLeads.add(newLead);
        processedLeadIds.add(newLead.Id);
      }
      // Check for Pending Payment (only primary/standalone buyer triggers payment link)
      else if (
        !skipPendingPaymentEvent &&
        oldLead == null &&
        newLead.Status == 'Pending Payment' &&
        newLead.Primary_Group_Lead__c == null
      ) {
        pendingPaymentLeads.add(newLead);
        processedLeadIds.add(newLead.Id);
      }
    }

    // Process VIP approved leads - generate payment links
    if (!vipApprovedLeads.isEmpty()) {
      handleVIPApprovedLeads(vipApprovedLeads);
    }

    // Process VIP rejected leads - send rejection email
    if (!vipRejectedLeads.isEmpty()) {
      handleVIPRejectedLeads(vipRejectedLeads);
    }

    // Process pending payment leads - generate payment links
    if (!pendingPaymentLeads.isEmpty()) {
      handlePendingPaymentLeads(pendingPaymentLeads);
    }
  }

  /**
   * Checks if Lead status has changed to a specific value.
   */
  private static Boolean hasStatusChanged(
    Lead oldLead,
    Lead newLead,
    String targetStatus
  ) {
    if (oldLead == null) {
      return newLead.Status == targetStatus;
    }
    return oldLead.Status != targetStatus && newLead.Status == targetStatus;
  }

  /**
   * Publishes a platform event requesting payment link creation.
   * The event trigger runs as Automated Process, which can access the
   * Razorpay named credential (the guest user cannot).
   */
  public static void publishPaymentLinkRequest(
    Id leadId,
    Integer expiryMinutes
  ) {
    if (leadId == null) {
      return;
    }

    List<Payment_Link_Request__e> events = new List<Payment_Link_Request__e>{
      new Payment_Link_Request__e(
        LeadId__c = String.valueOf(leadId),
        ExpiryMinutes__c = expiryMinutes != null &&
          expiryMinutes > 0
          ? expiryMinutes
          : 60
      )
    };

    List<Database.SaveResult> results = EventBus.publish(events);
    for (Database.SaveResult res : results) {
      if (!res.isSuccess()) {
        for (Database.Error err : res.getErrors()) {
          System.debug(
            LoggingLevel.ERROR,
            'Payment link request publish failed: ' + err.getMessage()
          );
        }
      }
    }
  }

  /**
   * Handles VIP approved leads by generating a signed Portal Orders Checkout URL
   * instead of hitting Razorpay's test-mode Payment Links cap.
   */
  private static void handleVIPApprovedLeads(List<Lead> approvedLeads) {
    Set<Id> vipIds = new Set<Id>();
    for (Lead leadRecord : approvedLeads) {
      if (String.isNotBlank(leadRecord.Event_Product__c)) {
        vipIds.add(leadRecord.Id);
      }
    }
    if (vipIds.isEmpty()) {
      return;
    }

    List<Lead> toUpdate = new List<Lead>();
    for (Lead l : [
      SELECT
        Id,
        FirstName,
        LastName,
        Email,
        Group_Key__c,
        Payment_URL__c,
        Is_VIP_Request__c,
        Event_Product__c,
        Event_Product__r.Name,
        Event_Product__r.Ticket_Price__c
      FROM Lead
      WHERE Id IN :vipIds
      WITH SYSTEM_MODE
    ]) {
      if (
        l.Event_Product__r?.Ticket_Price__c == null ||
        l.Event_Product__r.Ticket_Price__c <= 0
      ) {
        continue;
      }

      String groupKey = String.isNotBlank(l.Group_Key__c)
        ? l.Group_Key__c
        : 'VIP-' + String.valueOf(l.Id);
      String checkoutUrl = PublicRegistrationService.buildPortalCheckoutUrl(
        l.Id,
        groupKey
      );
      if (String.isNotBlank(checkoutUrl)) {
        toUpdate.add(
          new Lead(
            Id = l.Id,
            Group_Key__c = groupKey,
            Payment_URL__c = checkoutUrl
          )
        );
        RazorpayService.sendCheckoutEmail(
          l,
          l.Event_Product__r,
          l.Event_Product__r.Ticket_Price__c,
          checkoutUrl,
          VIP_PAYMENT_EXPIRY_HOURS * 60
        );
      } else {
        publishPaymentLinkRequest(l.Id, VIP_PAYMENT_EXPIRY_HOURS * 60);
      }
    }

    if (!toUpdate.isEmpty()) {
      Database.update(toUpdate, false, AccessLevel.SYSTEM_MODE);
    }
  }

  /**
   * Handles VIP rejected leads by sending rejection email.
   */
  private static void handleVIPRejectedLeads(List<Lead> rejectedLeads) {
    for (Lead leadRecord : rejectedLeads) {
      sendVIPRejectionEmail(leadRecord);
    }
  }

  /**
   * Handles pending payment leads by requesting payment links.
   */
  private static void handlePendingPaymentLeads(List<Lead> pendingLeads) {
    for (Lead leadRecord : pendingLeads) {
      if (String.isNotBlank(leadRecord.Event_Product__c)) {
        // Request payment link with 60-minute expiry for standard
        publishPaymentLinkRequest(
          leadRecord.Id,
          STANDARD_PAYMENT_EXPIRY_MINUTES
        );
      }
    }
  }

  /**
   * Sends VIP rejection email to attendee.
   */
  private static void sendVIPRejectionEmail(Lead leadRecord) {
    try {
      if (String.isBlank(leadRecord.Email)) {
        return;
      }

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

      // Get event name
      String eventName = 'the event';
      if (String.isNotBlank(leadRecord.Event_Product__c)) {
        List<Product2> products = [
          SELECT Name
          FROM Product2
          WHERE Id = :leadRecord.Event_Product__c
          WITH SYSTEM_MODE
          LIMIT 1
        ];
        if (!products.isEmpty()) {
          eventName = products[0].Name;
        }
      }

      String body =
        'Hi ' +
        greeting +
        ',\n\n' +
        'Thank you for your interest in ' +
        eventName +
        '.\n\n' +
        'Unfortunately, we are unable to accommodate your VIP request at this time due to capacity constraints.\n\n' +
        'You have been added to our outreach list and will be notified about future events that may interest you.\n\n' +
        'We appreciate your understanding and hope to see you at our upcoming events!\n\n' +
        'Best regards,\n' +
        'The Events Team';

      Messaging.SingleEmailMessage mail = new Messaging.SingleEmailMessage();
      mail.setToAddresses(new List<String>{ leadRecord.Email });
      mail.setSubject('VIP Request Update');
      mail.setPlainTextBody(body);

      if (!owes.isEmpty()) {
        mail.setOrgWideEmailAddressId(owes[0].Id);
      }

      PublicRegistrationService.dispatchEmails(
        new List<Messaging.SingleEmailMessage>{ mail }
      );
    } catch (Exception ex) {
      System.debug(
        LoggingLevel.ERROR,
        'VIP rejection email failed: ' + ex.getMessage()
      );
    }
  }
}
