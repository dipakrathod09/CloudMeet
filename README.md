# Event Registration System (Salesforce DX)

A Salesforce Event Management & Registration application built with **Lightning Web Components (LWC)**, **Apex**, **Record-Triggered Flows**, and **Approval Processes** (API v68.0). It supports both public Experience Cloud portal guests and internal Lightning users while maintaining real-time seat capacity, CRM pipeline tracking, VIP approval routing, hybrid waitlist Lead management, and automated email notifications.

---

## Core Features

- **3-Step Registration Wizard (`registrationWizard` LWC):**
  - **Step 1 (Personal):** First Name, Last Name, Email (validated), and optional Phone.
  - **Step 2 (Professional):** Job Title / Role, Highest Qualification, Years of Experience, and optional Company / College.
  - **Step 3 (Event Selection):** Displays published upcoming events (next 4 months) with live remaining seat counts, disables already-registered events (`Confirmed`, `Pending Approval`, `Approved`), supports **Submit VIP Request** when `Allow_Special_Requests__c` is enabled, and supports **Join Future Event List** when full without VIP access.
  - **Consecutive Bookings:** Clicking *Register for Another Event* keeps attendee details populated and returns directly to Step 3 with updated seat availability.
- **Concurrency-Safe Seat Engine:**
  - Locks `Event__c` records (`FOR UPDATE`) during submission and recalculates `Remaining_Seats__c` inside `RegistrationTrigger` / `RegistrationHandler` (`insert`, `update`, `delete`, `undelete`) to prevent overbooking.
  - Approved VIP guests do not consume regular seats (`consumesSeat('Approved') == false`) and roll up separately into `Total_VIP_Registrations__c` and `Total_Confirmed_Attendees__c`.
- **VIP Approval Process (`VIP_Registration_Approval`):**
  - Automatically routes over-capacity VIP requests (`Pending Approval`) to the dedicated **Event Approver** (`Event_Approver__c`) via `Assign_Registration_Status` and `Submit_VIP_Registration` (`RegistrationHandler.submitVIPApprovalRequests`).
  - Workflow Field Updates set `Status__c` to `Approved` or `Rejected`, and `Handle_VIP_Approval_Outcome` updates the linked `Opportunity` to `Closed Won` or `Closed Lost`.
- **Hybrid Waitlist & Rejected-VIP Outreach:**
  - **Full Non-VIP Events:** New visitors are stored as unconverted `Lead` records (`LeadSource = 'Event Waitlist'`) owned by an active Event Organizer; existing `Contact`s record a `Closed Lost` Opportunity and join the `Future Event Outreach` Campaign.
  - **Rejected VIP Requests:** First-time attendees (no prior `Confirmed`/`Approved` bookings) also receive an unconverted `Lead` (`LeadSource = 'VIP Rejected'`), while all rejected VIP `Contact`s join the `Future Event Outreach` Campaign.
  - **Automatic Lead Cleanup:** Open portal follow-up Leads (`Event Waitlist` / `VIP Rejected`) convert automatically into the attendee's `Contact` when a future `Confirmed` or `Approved` booking occurs (while external non-portal Leads remain protected).
- **Automated Emails & 24-Hour Reminders:**
  - **Confirmation Emails:** Sent via `PublicRegistrationService.sendConfirmationEmail` (`Asia/Kolkata` timezone + AutoNumber Booking Reference).
  - **VIP Outcome Emails:** Sent via `RegistrationHandler.sendVIPOutcomeEmails` on `Pending Approval` → `Approved` / `Rejected`.
  - **24-Hour Reminder Batch Job:** `EventReminderScheduler` + `EventReminderService` runs hourly (`0 0 * * * ?`) to email `Confirmed` and `Approved` attendees within 24 hours of event start and marks `Registration__c.Reminder_Sent__c = true`.
- **Role-Based Access Governance:**
  - **Event Organizer (`Event_Organizer` profile, `Salesforce` license):** Full CRM, Event, Registration, Report/Dashboard, and Campaign access (with `Registration__c.Status__c` and `Event_Approver__c` read-only).
  - **Event Approver (`Event_Approver` profile, `Salesforce Platform` license):** Minimal review workspace; read-only on `Event__c`, `Contact`, and `Account`, with edit access restricted to `Registration__c.Status__c`.

---

## Project Structure

```text
force-app/main/default/
├── applications/        # Event_Organizer & Event_Approver Lightning apps
├── approvalProcesses/   # Registration__c.VIP_Registration_Approval
├── classes/             # EventController, PublicRegistrationService, RegistrationHandler,
│                        # EventReminderService, EventReminderScheduler + test classes
├── dashboards/          # Event_Management_Dashboards folder sharing
├── flows/               # Initialize_Event_Seats, Assign_Registration_Status,
│                        # Registration_Seat_Engine, Submit_VIP_Registration,
│                        # Handle_VIP_Approval_Outcome
├── lwc/                 # registrationWizard (Personal -> Professional -> Event)
├── objects/             # Event__c & Registration__c fields, roll-ups, formulas, validation rules
├── profiles/            # Event_Organizer, Event_Approver, Event Registration Portal Profile
├── reports/             # Event_Management_Reports folder sharing
├── roles/               # Event_Organizer & Event_Approver roles
├── settings/            # EmailAdministration settings
├── triggers/            # RegistrationTrigger
└── workflows/           # Set_Registration_Approved & Set_Registration_Rejected field updates
```

---

## Key Workflows & Automation

1. **Event Creation:** `Initialize_Event_Seats` sets `Remaining_Seats__c = Max_Seats__c` (guarded by `Invalid_Max_Seats` and `Invalid_Remaining_Seats`).
2. **Registration Submission (`EventController.registerCandidate`):**
   - Guest visitors (`UserInfo.getUserType() == 'Guest'`) execute via `PublicRegistrationService` (`without sharing` / `SYSTEM_MODE`) and receive a privacy-safe `'REQUEST_RECEIVED'` response.
   - Internal users execute in `USER_MODE` via `EventController`.
   - New attendees create & convert a `Lead` into `Account` + `Contact` (with `setDoNotCreateOpportunity(true)`) and insert a custom `Opportunity` (`Event Interest - <Event Name>`).
3. **Post-Insert / Post-Update (`RegistrationTrigger` & Flows):**
   - `Assign_Registration_Status` assigns initial `Status__c` and `Event_Approver__c`.
   - `RegistrationHandler` adjusts `Remaining_Seats__c`, submits VIP requests, sends VIP outcome emails, syncs rejected VIPs to `Future Event Outreach` / `'VIP Rejected'` Leads, and closes open follow-up Leads upon confirmed bookings.

---

## Local Development & Deployment

### Prerequisites
- [Salesforce CLI (`sf`)](https://developer.salesforce.com/tools/salesforcecli)
- Node.js (optional, for Prettier / ESLint / LWC Jest formatting & linting scripts in `package.json`)

### Common Commands
```bash
# Authenticate an org
sf org login web -a EventOrg

# Deploy metadata and run Apex tests
sf project deploy start -o EventOrg --test-level RunLocalTests

# Run Apex unit tests
sf apex run test -o EventOrg -t EventControllerTest -t RegistrationHandlerTest -t EventReminderServiceTest -r human

# Schedule the hourly 24-hour reminder job (run in Anonymous Apex)
# EventReminderScheduler.scheduleHourly();
```
