/**
 * @description Service for Event Day Check-In (LWC + QR Pass HTML builder).
 */
public with sharing class EventCheckInService {
  public class CheckInResult {
    @AuraEnabled
    public String status; // CHECKED_IN, ALREADY_CHECKED_IN, NOT_FOUND, NOT_CONFIRMED
    @AuraEnabled
    public String message;
    @AuraEnabled
    public Id opportunityId;
    @AuraEnabled
    public String attendeeName;
    @AuraEnabled
    public String bookingReference;
    @AuraEnabled
    public String eventName;
  }

  public class AttendeeRow {
    @AuraEnabled
    public Id opportunityId;
    @AuraEnabled
    public String attendeeName;
    @AuraEnabled
    public String attendeeEmail;
    @AuraEnabled
    public String bookingReference;
    @AuraEnabled
    public String stageName;
    @AuraEnabled
    public Boolean checkedIn;
    @AuraEnabled
    public Datetime checkedInAt;
  }

  @AuraEnabled(cacheable=true)
  public static List<Product2> getEventsForCheckIn() {
    return [
      SELECT Id, Name, Start_DateTime__c, Max_Seats__c, Remaining_Seats__c
      FROM Product2
      WHERE RecordType.DeveloperName = 'Event' AND IsActive = TRUE
      WITH USER_MODE
      ORDER BY Start_DateTime__c DESC
      LIMIT 100
    ];
  }

  @AuraEnabled
  public static List<AttendeeRow> getAttendeesForEvent(Id eventId) {
    if (eventId == null) {
      return new List<AttendeeRow>();
    }
    List<AttendeeRow> rows = new List<AttendeeRow>();
    for (Opportunity opp : [
      SELECT
        Id,
        Booking_Reference__c,
        StageName,
        Checked_In__c,
        Checked_In_At__c,
        Attendee__r.Name,
        Attendee__r.Email
      FROM Opportunity
      WHERE
        Event_Product__c = :eventId
        AND StageName IN ('Confirmed', 'Approved')
      WITH USER_MODE
      ORDER BY Checked_In__c ASC, Attendee__r.Name ASC
      LIMIT 500
    ]) {
      AttendeeRow row = new AttendeeRow();
      row.opportunityId = opp.Id;
      row.attendeeName = opp.Attendee__r != null
        ? opp.Attendee__r.Name
        : 'Attendee';
      row.attendeeEmail = opp.Attendee__r != null ? opp.Attendee__r.Email : '';
      row.bookingReference = opp.Booking_Reference__c;
      row.stageName = opp.StageName;
      row.checkedIn = opp.Checked_In__c == true;
      row.checkedInAt = opp.Checked_In_At__c;
      rows.add(row);
    }
    return rows;
  }

  @AuraEnabled
  public static CheckInResult checkInByBookingRef(
    String bookingRef,
    Id eventId
  ) {
    CheckInResult res = new CheckInResult();
    String trimmedRef = String.isNotBlank(bookingRef) ? bookingRef.trim() : '';
    if (String.isBlank(trimmedRef)) {
      res.status = 'NOT_FOUND';
      res.message = 'Please enter or scan a Booking Reference.';
      return res;
    }

    List<Opportunity> opps = eventId != null
      ? [
          SELECT
            Id,
            StageName,
            Booking_Reference__c,
            Checked_In__c,
            Attendee__r.Name,
            Event_Product__r.Name
          FROM Opportunity
          WHERE
            Booking_Reference__c = :trimmedRef
            AND Event_Product__c = :eventId
          WITH USER_MODE
          LIMIT 1
        ]
      : [
          SELECT
            Id,
            StageName,
            Booking_Reference__c,
            Checked_In__c,
            Attendee__r.Name,
            Event_Product__r.Name
          FROM Opportunity
          WHERE Booking_Reference__c = :trimmedRef
          WITH USER_MODE
          LIMIT 1
        ];

    if (opps.isEmpty()) {
      res.status = 'NOT_FOUND';
      res.message =
        'No registration found for Booking Reference "' +
        trimmedRef +
        '".';
      return res;
    }

    Opportunity opp = opps[0];
    res.opportunityId = opp.Id;
    res.bookingReference = opp.Booking_Reference__c;
    res.attendeeName = opp.Attendee__r != null
      ? opp.Attendee__r.Name
      : 'Attendee';
    res.eventName = opp.Event_Product__r != null
      ? opp.Event_Product__r.Name
      : '';

    if (opp.StageName != 'Confirmed' && opp.StageName != 'Approved') {
      res.status = 'NOT_CONFIRMED';
      res.message =
        res.attendeeName +
        ' is currently in stage "' +
        opp.StageName +
        '" and cannot be checked in.';
      return res;
    }

    if (opp.Checked_In__c == true) {
      res.status = 'ALREADY_CHECKED_IN';
      res.message =
        res.attendeeName +
        ' (' +
        res.bookingReference +
        ') is already checked in.';
      return res;
    }

    opp.Checked_In__c = true;
    opp.Checked_In_At__c = System.now();
    update as user opp;

    res.status = 'CHECKED_IN';
    res.message = res.attendeeName + ' checked in successfully!';
    return res;
  }

  @AuraEnabled
  public static void toggleCheckIn(Id opportunityId, Boolean checkedIn) {
    if (opportunityId == null) {
      throw new AuraHandledException('Opportunity ID is required.');
    }
    Opportunity opp = [
      SELECT Id, Checked_In__c, Checked_In_At__c
      FROM Opportunity
      WHERE Id = :opportunityId
      WITH USER_MODE
      LIMIT 1
    ];
    opp.Checked_In__c = checkedIn == true;
    opp.Checked_In_At__c = checkedIn == true ? System.now() : null;
    update as user opp;
  }

  /**
   * @description Builds a clean HTML E-Ticket card with a scannable QR code for emails.
   */
  public static String buildQrPassHtml(
    String greeting,
    String headline,
    String introLine,
    String eventName,
    String eventDate,
    String bookingRef,
    String closingLine
  ) {
    String safeRef = String.isNotBlank(bookingRef)
      ? bookingRef.escapeHtml4()
      : '';
    String qrUrl = String.isNotBlank(bookingRef)
      ? 'https://api.qrserver.com/v1/create-qr-code/?size=160x160&data=' +
        EncodingUtil.urlEncode(bookingRef, 'UTF-8')
      : '';

    String qrBlock = String.isNotBlank(qrUrl)
      ? '<div style="margin:20px 0;padding:18px;border:1px dashed #4671B7;border-radius:12px;background:#F6F7F9;text-align:center;">' +
        '<p style="margin:0 0 10px;font-size:12px;letter-spacing:0.08em;text-transform:uppercase;color:#4671B7;font-weight:700;">CloudMeet Entry Pass</p>' +
        '<img src="' +
        qrUrl +
        '" alt="QR Check-In Pass" width="160" height="160" style="display:block;margin:0 auto 10px;border-radius:8px;" />' +
        '<p style="margin:0;font-size:14px;color:#333333;"><strong>Booking Reference:</strong> ' +
        safeRef +
        '</p>' +
        '</div>'
      : '';

    return '<div style="font-family:Arial,Helvetica,sans-serif;max-width:560px;margin:0 auto;color:#333333;line-height:1.6;">' +
      '<div style="background:#4671B7;color:#ffffff;padding:22px 24px;border-radius:12px 12px 0 0;">' +
      '<p style="margin:0 0 4px;font-size:11px;letter-spacing:0.12em;text-transform:uppercase;color:#E0F2FE;font-weight:700;">CloudMeet</p>' +
      '<h2 style="margin:0;font-size:20px;">' +
      headline.escapeHtml4() +
      '</h2>' +
      '</div>' +
      '<div style="padding:24px;border:1px solid #E5E7EB;border-top:none;border-radius:0 0 12px 12px;background:#ffffff;">' +
      '<p style="margin:0 0 12px;">Hi ' +
      greeting.escapeHtml4() +
      ',</p>' +
      '<p style="margin:0 0 14px;">' +
      introLine.escapeHtml4() +
      '</p>' +
      '<p style="margin:0 0 6px;"><strong>Event:</strong> ' +
      eventName.escapeHtml4() +
      '</p>' +
      '<p style="margin:0 0 14px;"><strong>Date &amp; Time:</strong> ' +
      eventDate.escapeHtml4() +
      '</p>' +
      qrBlock +
      '<p style="margin:0 0 14px;">' +
      closingLine.escapeHtml4() +
      '</p>' +
      '<p style="margin:0;color:#6B7280;">Warm regards,<br/>The CloudMeet Team</p>' +
      '</div></div>';
  }

  /**
   * @description Builds an RFC 5545 .ics calendar invite attachment for confirmation and VIP approval emails.
   */
  public static Messaging.EmailFileAttachment buildCalendarInviteAttachment(
    String eventName,
    Datetime startDateTime,
    String bookingRef,
    String descriptionText
  ) {
    if (startDateTime == null) {
      return null;
    }
    Datetime endDateTime = startDateTime.addHours(2);
    String uid =
      (String.isNotBlank(bookingRef)
        ? bookingRef.trim()
        : String.valueOf(startDateTime.getTime())) + '@cloudmeet';
    String summary = String.isNotBlank(eventName)
      ? eventName.trim()
      : 'CloudMeet Event';
    String details = String.isNotBlank(descriptionText)
      ? descriptionText.trim()
      : 'Booking Reference: ' +
        (String.isNotBlank(bookingRef) ? bookingRef : 'Confirmed');

    String ics =
      'BEGIN:VCALENDAR\r\n' +
      'VERSION:2.0\r\n' +
      'PRODID:-//CloudMeet//Salesforce Event Portal//EN\r\n' +
      'CALSCALE:GREGORIAN\r\n' +
      'METHOD:REQUEST\r\n' +
      'BEGIN:VEVENT\r\n' +
      'UID:' +
      escapeIcsText(uid) +
      '\r\n' +
      'DTSTAMP:' +
      formatIcsUtc(System.now()) +
      '\r\n' +
      'DTSTART:' +
      formatIcsUtc(startDateTime) +
      '\r\n' +
      'DTEND:' +
      formatIcsUtc(endDateTime) +
      '\r\n' +
      'SUMMARY:' +
      escapeIcsText(summary) +
      '\r\n' +
      'DESCRIPTION:' +
      escapeIcsText(details) +
      '\r\n' +
      'STATUS:CONFIRMED\r\n' +
      'END:VEVENT\r\n' +
      'END:VCALENDAR\r\n';

    Messaging.EmailFileAttachment attachment = new Messaging.EmailFileAttachment();
    attachment.setFileName('CloudMeet-Invite.ics');
    attachment.setContentType('text/calendar; charset=UTF-8; method=REQUEST');
    attachment.setBody(Blob.valueOf(ics));
    return attachment;
  }

  private static String formatIcsUtc(Datetime dt) {
    return dt.formatGmt('yyyyMMdd\'T\'HHmmss\'Z\'');
  }

  private static String escapeIcsText(String raw) {
    if (String.isBlank(raw)) {
      return '';
    }
    return raw
      .replace('\\', '\\\\')
      .replace(';', '\\;')
      .replace(',', '\\,')
      .replace('\r\n', '\\n')
      .replace('\n', '\\n')
      .replace('\r', '');
  }
}
