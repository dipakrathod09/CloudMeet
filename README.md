# Event Registration System (Salesforce DX)

A full-stack Salesforce **Event Management, Registration, Payment & Check-In** platform built with **Standard Objects (`Product2`, `Lead`, `Opportunity`, `Contact`, `Account`)**, **Lightning Web Components (LWC)**, **Apex**, **Platform Events**, **Flows**, **Approval Processes**, **Razorpay Payment Links & Webhooks**, **Email-to-Lead**, **Web-to-Lead**, and **Google reCAPTCHA v2** (API v68.0).

---

## Architecture Overview

| Domain | Standard / Custom Metadata | Key Components |
| --- | --- | --- |
| **Events** | `Product2` (`Event` RecordType) | `Max_Seats__c`, `Remaining_Seats__c`, `Ticket_Price__c`, `Start_DateTime__c`, `Allow_Special_Requests__c` |
| **Registration & Funnel** | `Lead` & `Opportunity` (`Event_Registration` RecordType) | `PublicRegistrationService`, `EventController`, `LeadHandler`, `OpportunityHandler` |
| **Payments & Refunds** | `Payment__c`, `Payment_Link_Request__e`, `Razorpay_Settings__mdt` | `RazorpayService`, `RazorpayWebhookResource`, `Refund_and_Cancel_Registration` Flow |
| **VIP Approvals** | `Lead.VIP_Lead_Approval` | Post-approval Razorpay Payment Link + `VIP_Rejected_Leads` outreach |
| **Bot Protection** | `reCAPTCHA_Settings__mdt`, `RecaptchaWidget.page` | `RecaptchaService`, Google reCAPTCHA v2 (`siteverify`) |
| **Inbound Leads** | Email Service + Public VF Form | `InboundEmailToLeadHandler`, `EventInquiry.page`, `web-to-lead/event-inquiry.html` |
| **Check-In & Analytics** | `Opportunity.Checked_In__c`, `Checked_In_At__c` | `eventCheckIn`, `eventAnalyticsDashboard`, `EventCheckInService`, `EventAnalyticsService` |

---

## Core Features

### 1. Public Registration Portal (`registrationWizard` LWC)
- **Step 1 (Personal):** First Name, Last Name, Email (validated), optional Phone.
- **Step 2 (Professional):** Job Title / Role, Qualification, Years of Experience, optional Company / College.
- **Step 3 (Event Selection & CAPTCHA):**
  - Displays published upcoming events (next 4 months) with live remaining seat counts and INR ticket prices (`Free` or `₹...`).
  - Disables events the email already has an active registration for.
  - Supports **Regular Registration**, **VIP Request** (when full & `Allow_Special_Requests__c = true`), and **Waitlist** (`Event Waitlist`).
  - Protects Guest submissions with **Google reCAPTCHA v2** (`RecaptchaWidget` Visualforce iframe + server-side `RecaptchaService.verifyToken` before `Database.setSavepoint()`).

### 2. Lead-First Conversion & Soft Duplicate Handling
- **One Lead per Registration:** Guest registrations create a `Lead` first; paid registrations convert the `Lead` into `Account`, `Contact`, and `Opportunity` **only after payment succeeds** (preventing orphan Opportunities or premature seat deduction).
- **Soft Duplicate Warnings:** Active `DuplicateRule`s across `Lead`, `Contact`, and `Account` use `Allow` + `Alert` + `Report`, paired with `Potential_Duplicate__c` and `Duplicate_Warning__c` flags on `Lead` and `Opportunity`.

### 3. Razorpay Payments, Webhooks & Refunds
- **Async Payment Link Creation:** `PublicRegistrationService` publishes `Payment_Link_Request__e` → `PaymentLinkRequestTrigger` → `RazorpayService.createPaymentLinkAsync` (`callout:Razorpay_API`), creates a `Payment__c` record, emails the customized payment link, and updates `Lead.Payment_URL__c` so the portal redirects straight to Razorpay checkout.
- **Signed Webhook Processing:** `RazorpayWebhookResource` (`@RestResource` at `/services/apexrest/razorpay/webhook`) verifies `X-Razorpay-Signature` (HMAC-SHA256), updates `Payment__c`, converts the `Lead` in `SYSTEM_MODE`, marks the `Opportunity` as `Confirmed` / `Approved` + `Paid`, and sends the confirmation email with a **QR Entry Pass**.
- **Refund & Cancel:** Quick Action `Opportunity.Refund_and_Cancel` triggers `Refund_and_Cancel_Registration` → `RazorpayService.refundAndCancelOpportunities` to issue a Razorpay refund, update `Payment__c` and `Opportunity` (`Rejected` / `Refunded`), and restore the seat.

### 4. VIP Post-Approval Payment Flow
- Paid VIP requests enter `Lead.Status = 'Pending VIP Approval'` and submit to `Lead.VIP_Lead_Approval` (no premature payment link or portal polling timeout).
- Upon approval, `LeadHandler` publishes `Payment_Link_Request__e` and sends a customized **VIP Access Approved** email containing the Razorpay payment link. Once paid, the webhook converts the Lead to an `Approved` + `Paid` Opportunity and sends the QR Pass.

### 5. Email-to-Lead & Web-to-Lead
- **Email-to-Lead (`InboundEmailToLeadHandler`):** Converts inbound emails into `Lead` records (`LeadSource = 'Email'`), auto-matches active event names in the subject/body to `Event_Product__c`, flags duplicates, and logs follow-up emails as completed `Task`s on existing open Email Leads.
- **Web-to-Lead (`EventInquiry.page` & `web-to-lead/event-inquiry.html`):** Styled inquiry form (`LeadSource = 'Web'`) protected by Google reCAPTCHA v2, hosted publicly on the Salesforce Site and linked from the registration portal footer.

### 6. Event Day Check-In, QR Pass & Organizer Analytics
- **QR Entry Pass (`EventCheckInService.buildQrPassHtml`):** Embedded in confirmation, VIP approval, and 24-hour reminder emails using the auto-generated `Opportunity.Booking_Reference__c`.
- **Event Check-In Tab (`eventCheckIn` LWC):** Scan or enter a Booking Reference, view live turnout stats, and check in / undo attendees in one click.
- **Event Analytics Tab (`eventAnalyticsDashboard` LWC):** Real-time KPIs for **Total Revenue Collected**, **Refunds**, **Confirmed & Checked-In Seats**, **Pending Payments**, **Pending VIP Approvals**, **Event Capacity Breakdown**, and **Leads by Acquisition Channel**.
- **24-Hour Reminder Job:** `EventReminderScheduler` (`0 0 * * * ?`) + `EventReminderService` emails confirmed/approved attendees within 24 hours of event start.

---

## Project Structure

```text
force-app/main/default/
├── applications/         # Event_Organizer & Event_Approver Lightning apps
├── approvalProcesses/    # Lead.VIP_Lead_Approval, Opportunity.VIP_Opportunity_Approval
├── classes/              # EventController, PublicRegistrationService, RazorpayService,
│                         # RazorpayWebhookResource, LeadHandler, OpportunityHandler,
│                         # InboundEmailToLeadHandler, RecaptchaService,
│                         # EventCheckInService, EventAnalyticsService, EventReminder* + Tests
├── customMetadata/       # Razorpay_Settings.Default, reCAPTCHA_Settings.Default
├── duplicateRules/       # Allow + Alert + Report rules for Lead, Contact, Account
├── externalCredentials/  # Razorpay_External_Credential
├── flows/                # Assign_Opportunity_Registration_Status, Initialize_Product_Event_Seats,
│                         # Refund_and_Cancel_Registration, Submit_Opportunity_VIP_Registration
├── layouts/              # reCAPTCHA_Settings__mdt Page Layout
├── lwc/                  # registrationWizard, eventCheckIn, eventAnalyticsDashboard
├── namedCredentials/     # Razorpay_API
├── objects/              # Product2, Lead, Opportunity, Payment__c, Payment_Link_Request__e,
│                         # Razorpay_Settings__mdt, reCAPTCHA_Settings__mdt
├── pages/                # RecaptchaWidget.page, EventInquiry.page
├── permissionsets/       # Event_Management_Access, Razorpay_API_Access, Razorpay_Event_Publish
├── quickActions/         # Opportunity.Refund_and_Cancel
├── remoteSiteSettings/   # Google_reCAPTCHA
├── tabs/                 # Payment__c, Event_Check_In, Event_Analytics
└── triggers/             # LeadTrigger, OpportunityTrigger, PaymentLinkRequestTrigger
web-to-lead/
└── event-inquiry.html    # Standalone Web-to-Lead HTML form with Google reCAPTCHA v2
```

---

## Local Development & Deployment

### Prerequisites
- [Salesforce CLI (`sf`)](https://developer.salesforce.com/tools/salesforcecli)
- Node.js (optional, for Prettier / ESLint / LWC Jest scripts in `package.json`)

### Common Commands
```powershell
# Authenticate an org
sf org login web -a EventOrg

# If updating Apex classes referenced by the hourly reminder job, abort it first:
"for (CronTrigger ct : [SELECT Id FROM CronTrigger WHERE CronJobDetail.Name = 'Event 24-Hour Reminder Hourly']) { System.abortJob(ct.Id); }" | sf apex run --target-org EventOrg

# Deploy metadata and run all local Apex tests (54/54 passing)
sf project deploy start --source-dir force-app --test-level RunLocalTests --target-org EventOrg

# Re-schedule the hourly 24-hour reminder job
"EventReminderScheduler.scheduleHourly();" | sf apex run --target-org EventOrg
```
