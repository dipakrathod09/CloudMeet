// Get the Event record type
Id rtId = Schema.SObjectType.Product2.getRecordTypeInfosByDeveloperName()
              .get('Event').getRecordTypeId();

Datetime base = System.now();

List<Product2> events = new List<Product2>{

    // 1. FREE event — seats available
    new Product2(
        Name               = 'TEST: Free Workshop (Seats Available)',
        RecordTypeId       = rtId,
        Family             = 'Event',
        IsActive           = true,
        Published__c       = true,
        Max_Seats__c       = 10,
        Remaining_Seats__c = 10,
        Ticket_Price__c    = 0,
        Allow_Special_Requests__c = false,
        Start_DateTime__c  = base.addDays(7)
    ),

    // 2. PAID event — seats available (standard payment flow)
    new Product2(
        Name               = 'TEST: Paid Conference Rs.499 (Seats Available)',
        RecordTypeId       = rtId,
        Family             = 'Event',
        IsActive           = true,
        Published__c       = true,
        Max_Seats__c       = 10,
        Remaining_Seats__c = 10,
        Ticket_Price__c    = 499,
        Allow_Special_Requests__c = false,
        Start_DateTime__c  = base.addDays(14)
    ),

    // 3. PAID event — FULL + VIP allowed (VIP approval + payment flow)
    new Product2(
        Name               = 'TEST: Paid Summit Rs.999 (Full - VIP Available)',
        RecordTypeId       = rtId,
        Family             = 'Event',
        IsActive           = true,
        Published__c       = true,
        Max_Seats__c       = 5,
        Remaining_Seats__c = 0,
        Ticket_Price__c    = 999,
        Allow_Special_Requests__c = true,
        Start_DateTime__c  = base.addDays(21)
    ),

    // 4. PAID event — FULL + no VIP (waitlist flow)
    new Product2(
        Name               = 'TEST: Paid Bootcamp Rs.299 (Full - Waitlist Only)',
        RecordTypeId       = rtId,
        Family             = 'Event',
        IsActive           = true,
        Published__c       = true,
        Max_Seats__c       = 3,
        Remaining_Seats__c = 0,
        Ticket_Price__c    = 299,
        Allow_Special_Requests__c = false,
        Start_DateTime__c  = base.addDays(28)
    )
};

insert events;

for (Product2 e : events) {
    System.debug('Created: ' + e.Id + ' - ' + e.Name);
}
System.debug('Done - 4 test events created successfully.');
