@IsTest
private class EventCheckInServiceTest {
  @IsTest
  static void testCheckInByBookingRefAndToggle() {
    Id eventRtId = Schema.SObjectType.Product2
      .getRecordTypeInfosByDeveloperName()
      .get('Event')
      .getRecordTypeId();

    Product2 ev = new Product2(
      Name = 'CheckIn Summit',
      RecordTypeId = eventRtId,
      IsActive = true,
      Published__c = true,
      Start_DateTime__c = DateTime.now().addDays(2),
      Max_Seats__c = 50,
      Ticket_Price__c = 0
    );
    insert ev;

    Account acc = new Account(Name = 'Test Co');
    insert acc;

    Contact con = new Contact(
      FirstName = 'Asha',
      LastName = 'Patel',
      Email = 'asha.patel@example.com',
      AccountId = acc.Id
    );
    insert con;

    Opportunity opp = new Opportunity(
      Name = 'Asha - CheckIn Summit',
      AccountId = acc.Id,
      Attendee__c = con.Id,
      Event_Product__c = ev.Id,
      StageName = 'Confirmed',
      CloseDate = Date.today()
    );
    insert opp;
    opp = [SELECT Id, Booking_Reference__c FROM Opportunity WHERE Id = :opp.Id];
    String bookingRef = opp.Booking_Reference__c;

    Test.startTest();
    List<Product2> events = EventCheckInService.getEventsForCheckIn();
    System.assert(!events.isEmpty());

    List<EventCheckInService.AttendeeRow> attendees = EventCheckInService.getAttendeesForEvent(
      ev.Id
    );
    System.assertEquals(1, attendees.size());
    System.assertEquals(false, attendees[0].checkedIn);

    EventCheckInService.CheckInResult r1 = EventCheckInService.checkInByBookingRef(
      bookingRef,
      ev.Id
    );
    System.assertEquals('CHECKED_IN', r1.status);

    EventCheckInService.CheckInResult r2 = EventCheckInService.checkInByBookingRef(
      bookingRef,
      ev.Id
    );
    System.assertEquals('ALREADY_CHECKED_IN', r2.status);

    EventCheckInService.CheckInResult rMissing = EventCheckInService.checkInByBookingRef(
      'NO-SUCH-REF',
      ev.Id
    );
    System.assertEquals('NOT_FOUND', rMissing.status);

    EventCheckInService.toggleCheckIn(opp.Id, false);
    Test.stopTest();

    Opportunity updatedOpp = [
      SELECT Checked_In__c, Checked_In_At__c
      FROM Opportunity
      WHERE Id = :opp.Id
    ];
    System.assertEquals(false, updatedOpp.Checked_In__c);
    System.assertEquals(null, updatedOpp.Checked_In_At__c);

    String html = EventCheckInService.buildQrPassHtml(
      'Asha',
      'Confirmed!',
      'Your seat is reserved.',
      'CheckIn Summit',
      'Dec 08, 2026',
      'EVT-CHK-001',
      'Show this at the entrance.'
    );
    System.assert(html.contains('api.qrserver.com'));
    System.assert(html.contains('EVT-CHK-001'));
  }

  @IsTest
  static void testBuildCalendarInviteAttachment() {
    System.assertEquals(
      null,
      EventCheckInService.buildCalendarInviteAttachment(
        'No Date Event',
        null,
        'EVT-0',
        'Desc'
      ),
      'Missing start datetime must safely return null.'
    );

    Datetime eventStart = Datetime.newInstanceGmt(2027, 3, 15, 10, 0, 0);
    Messaging.EmailFileAttachment icsAttachment = EventCheckInService.buildCalendarInviteAttachment(
      'CloudMeet; Summit, 2027',
      eventStart,
      'EVT-ICS-101',
      'Check-in at Gate A'
    );

    System.assertNotEquals(null, icsAttachment);
    System.assertEquals('CloudMeet-Invite.ics', icsAttachment.getFileName());
    String body = icsAttachment.getBody().toString();
    System.assert(body.contains('BEGIN:VCALENDAR'));
    System.assert(body.contains('DTSTART:20270315T100000Z'));
    System.assert(body.contains('DTEND:20270315T120000Z'));
    System.assert(body.contains('SUMMARY:CloudMeet\\; Summit\\, 2027'));
    System.assert(body.contains('UID:EVT-ICS-101@cloudmeet'));
  }
}
