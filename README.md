<p align="left">
  <img src="force-app/main/default/staticresources/cloudmeetBrand/images/logo-light.svg" alt="CloudMeet" height="44" />
</p>

# CloudMeet — Event Management & Registration (Salesforce DX)

**Discover. Register. Connect.**

A production-quality Salesforce **Event Management, Registration, Payment & Check-In** platform built on **Experience Cloud (LWR)**, **Lightning Web Components (LWC)**, **Standard CRM Objects (`Product2`, `Lead`, `Opportunity`, `Contact`, `Account`)**, **Apex**, **Platform Events**, **Flows**, **Approval Processes**, **Razorpay Payment Links & Webhooks**, **Email-to-Lead**, **Web-to-Lead**, and **Google reCAPTCHA v2** (API v68.0).

---

## Live Preview — Calm UI (Light & Dark Themes)

Built with **semantic CSS design tokens** (`--cm-*`), self-hosted **Manrope**, **DM Sans**, and **JetBrains Mono** variable WOFF2 fonts (`cloudmeetBrand`), and persistent **Light / Dark / System** theme switching.

### Light Theme — Soft Neutral Blue

![CloudMeet Light Theme](docs/screenshots/cloudmeet-light.png)

### Dark Theme — Neutral Graphite

![CloudMeet Dark Theme](docs/screenshots/cloudmeet-dark.png)

### Web-to-Lead Event Inquiry — Light & Dark Themes

![CloudMeet Inquiry Light Theme](docs/screenshots/cloudmeet-inquiry-light.png)
![CloudMeet Inquiry Dark Theme](docs/screenshots/cloudmeet-inquiry-dark.png)

---

## Architecture Overview

| Domain                      | Salesforce / Platform Layer                                       | Key Components                                                                                                                                                                                                                                                           |
| --------------------------- | ----------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| **Brand & Design System**   | Static Resource + LWR CSS                                         | `cloudmeetBrand` (logos, favicon, WOFF2 fonts), `styles.css`, `mainAppPage`                                                                                                                                                                                              |
| **Portal Shell**            | Experience Cloud LWR (`scopedHeaderAndFooter`)                    | `cmHeader` (Light/Dark/System switcher), `cmFooter`, cleaned `home` view                                                                                                                                                                                                 |
| **Events**                  | `Product2` (`Event` RecordType) + `Event_Settings__mdt`           | `Family`, `Description`, `Max_Seats__c`, `Remaining_Seats__c`, `Ticket_Price__c`, `Start_DateTime__c`, `Allow_Special_Requests__c`, `Event_Settings.Default` (`Discovery_Window_Months__c`, `Max_Group_Size__c`, `Max_Registrations_Per_Email__c`, `Portal_Base_URL__c`) |
| **Registration & Tracking** | `Lead` & `Opportunity` (`Event_Registration` RecordType)          | `registrationWizard` (Hero, Event-first 3-step flow, Track Registration lookup), `PublicRegistrationService`, `EventController`, `LeadHandler`, `OpportunityHandler`                                                                                                     |
| **Payments & Refunds**      | `Payment__c`, `Payment_Link_Request__e`, `Razorpay_Settings__mdt` | `RazorpayService`, `RazorpayWebhookResource`, `Refund_and_Cancel_Registration` Flow                                                                                                                                                                                      |
| **VIP Approvals**           | `Lead.VIP_Lead_Approval`                                          | Post-approval Razorpay Payment Link + `VIP_Rejected_Leads` outreach                                                                                                                                                                                                      |
| **Bot Protection**          | `reCAPTCHA_Settings__mdt`, `RecaptchaWidget.page`                 | `RecaptchaService`, Google reCAPTCHA v2 (`610px` modal + `siteverify`)                                                                                                                                                                                                   |
| **Inbound Leads**           | Email Service + Public VF Form                                    | `InboundEmailToLeadHandler`, `EventInquiry.page`, `web-to-lead/event-inquiry.html`                                                                                                                                                                                       |
| **Check-In & Analytics**    | `Opportunity.Checked_In__c`, `Checked_In_At__c`                   | `eventCheckIn`, `eventAnalyticsDashboard`, `EventCheckInService`, `EventAnalyticsService`                                                                                                                                                                                |

---

## Core Features

### 1. CloudMeet Portal Experience (`cmHeader`, `cmFooter`, `registrationWizard`)

- **Calm UI Brand Shell:** Sticky 72px desktop / 64px mobile header with automatic Light/Dark CloudMeet logos, navigation (`Explore Events`, `Track Registration`, `Contact Us`), theme switcher, and minimal footer.
- **Event-First 3-Step Registration (Single, Group & Repeat):**
  - **Hero & Discovery:** Highlights the _Discover · Register · Connect_ flow alongside live upcoming events, category pills (`Product2.Family`), search, filter chips (**All**, **Free**, **Paid**, **Open Seats**), capacity meters, and an attendee-count selector (`1` up to `Max_Group_Size__c`, capped by remaining seats).
  - **Step 2 (`Your Details` & Additional Attendees):** Collects Primary Buyer details plus co-attendee rows (`First Name`, `Last Name`, `Email`) when booking multiple seats, and supports repeat bookings per email up to `Max_Registrations_Per_Email__c`.
  - **Step 3 (`Background & Pay`):** Registration Summary Card showing total group pricing, repeat-booking notice when applicable, professional fields, dynamic pricing/VIP/waitlist CTA buttons, and a **`610px` Google reCAPTCHA v2 Security Modal** that auto-submits once verified.
- **Razorpay Checkout & Callback UX:** Dedicated full-card transition screens hide the Hero/Step 1 during Razorpay redirect (`Preparing Your Secure Checkout`) and return verification (`Payment Received — Issuing Your Pass`), paired with instant synchronous checkout creation (`PublicRegistrationService.createCheckoutPaymentLink`) plus automatic Platform Event fallback and adaptive polling (`350ms → 2000ms`).
- **Track Registration & Calendar Invite:** Privacy-safe status lookup (`PublicRegistrationService.lookupRegistration`) requiring **Email** + **Booking Reference or Last Name**; confirmed bookings include **Add to Google Calendar** on the confirmation screen plus `.ics` calendar attachments on confirmation emails.
- **Waitlist Seat-Reopened Alerts:** When a cancellation/refund frees a seat on a previously full upcoming event, open `Event Waitlist` Leads are automatically notified via email and transitioned to `Working - Contacted`.

### 2. Lead-First Conversion & Soft Duplicate Handling

- **Multi-Person Group Leads & Manual Merge Ready:** Multi-person and repeat registrations create separate `Lead` records linked via `Group_Key__c` and `Primary_Group_Lead__c` (only Lead #1 triggers one Razorpay link for `N × Ticket_Price__c`), bulk-convert into individual Accounts/Contacts/Opportunities on confirmation (`Group_Payment__c` for per-seat partial refunds), and surface `Allow + Alert + Report` duplicate warnings (`Potential_Duplicate__c`, `Duplicate_Warning__c`) for CRM review and manual merge.

### 3. Razorpay Payments, Webhooks & Refunds

- **Direct Sync Checkout + Async Fallback:** Paid portal checkouts return a server-signed HMAC checkout token after reCAPTCHA verification and call `PublicRegistrationService.createCheckoutPaymentLink` synchronously in a clean `@AuraEnabled` transaction (`callout:Razorpay_API`) to eliminate Platform Event cold-start latency, automatically falling back to `Payment_Link_Request__e` → `PaymentLinkRequestTrigger` → `RazorpayService.createAndPersistPaymentLink` if needed. Every payment link inserts a `Payment__c` record, emails the customized payment link, and updates `Lead.Payment_URL__c`.
- **Signed Webhook Processing:** `RazorpayWebhookResource` (`@RestResource` at `/services/apexrest/razorpay/webhook`) verifies `X-Razorpay-Signature` (HMAC-SHA256), updates `Payment__c`, locks `Product2` (`FOR UPDATE`), converts the `Lead` in `SYSTEM_MODE`, marks the `Opportunity` as `Confirmed` / `Approved` + `Paid`, and emails the **CloudMeet QR Entry Pass** (or auto-refunds if the last seat was taken concurrently).
- **Refund & Cancel:** Quick Action `Opportunity.Refund_and_Cancel` runs `Refund_and_Cancel_Registration` → `RazorpayService.refundAndCancelOpportunities` to issue a Razorpay refund, update `Payment__c` and `Opportunity` (`Rejected` / `Refunded`), and restore the seat.

### 4. VIP Post-Approval Payment Flow

- Paid VIP requests enter `Lead.Status = 'Pending VIP Approval'` and submit to `Lead.VIP_Lead_Approval` without triggering premature payment links.
- Upon approval, `LeadHandler` publishes `Payment_Link_Request__e` and sends a customized **VIP Access Approved** email with the Razorpay payment link. Once paid, the webhook converts the Lead to an `Approved` + `Paid` Opportunity and sends the QR Pass.

### 5. Email-to-Lead & Web-to-Lead

- **Email-to-Lead (`InboundEmailToLeadHandler`):** Converts inbound emails into `Lead` records (`LeadSource = 'Email'`), auto-matches active event names in the subject/body to `Event_Product__c`, flags duplicates, and logs follow-up emails as completed `Task`s on existing open Email Leads.
- **Web-to-Lead (`EventInquiry.page` & `web-to-lead/event-inquiry.html`):** CloudMeet-styled inquiry form (`LeadSource = 'Web'`) protected by Google reCAPTCHA v2, synced across Light/Dark themes via `?theme=` links from `cmHeader` and `cmFooter`, and redirecting cleanly to an in-page `?submitted=1` confirmation view.

### 6. Event Day Check-In, QR Pass & Organizer Analytics

- **QR Entry Pass (`EventCheckInService.buildQrPassHtml`):** CloudMeet-branded HTML pass embedded in confirmation, VIP approval, and 24-hour reminder emails using `Opportunity.Booking_Reference__c`.
- **Event Check-In Tab (`eventCheckIn` LWC):** Scan QR / enter Booking Reference, track live turnout stats, and check in / undo attendees in one click.
- **Event Analytics Tab (`eventAnalyticsDashboard` LWC):** Real-time KPIs for **Total Revenue Collected**, **Refunds**, **Confirmed & Checked-In Seats**, **Pending Payments**, **Pending VIP Approvals**, **Event Capacity Breakdown**, and **Leads by Acquisition Channel**.
- **24-Hour Reminder Job:** `EventReminderScheduler` (`0 0 * * * ?`) + `EventReminderService` emails confirmed/approved attendees within 24 hours of event start.

---

## Project Structure

```text
docs/
└── screenshots/          # Verified Light & Dark theme screenshots (Portal & Web-to-Lead Inquiry)
force-app/main/default/
├── applications/         # Event_Organizer & Event_Approver Lightning apps
├── approvalProcesses/    # Lead.VIP_Lead_Approval, Opportunity.VIP_Opportunity_Approval
├── classes/              # EventController, PublicRegistrationService, RazorpayService,
│                         # RazorpayWebhookResource, LeadHandler, OpportunityHandler,
│                         # InboundEmailToLeadHandler, RecaptchaService,
│                         # EventCheckInService, EventAnalyticsService, EventReminder* + Tests
├── customMetadata/       # Event_Settings.Default, Razorpay_Settings.Default, reCAPTCHA_Settings.Default
├── digitalExperiences/   # LWR site (Event_Registration_Portal1: styles, header/footer, home)
├── duplicateRules/       # Allow + Alert + Report rules for Lead, Contact, Account
├── externalCredentials/  # Razorpay_External_Credential
├── flows/                # Assign_Opportunity_Registration_Status, Initialize_Product_Event_Seats,
│                         # Refund_and_Cancel_Registration, Submit_Opportunity_VIP_Registration
├── layouts/              # reCAPTCHA_Settings__mdt Page Layout
├── lwc/                  # cmHeader, cmFooter, registrationWizard, eventCheckIn, eventAnalyticsDashboard
├── namedCredentials/     # Razorpay_API
├── objects/              # Product2, Lead, Opportunity, Payment__c, Payment_Link_Request__e,
│                         # Event_Settings__mdt, Razorpay_Settings__mdt, reCAPTCHA_Settings__mdt
├── pages/                # RecaptchaWidget.page, EventInquiry.page
├── permissionsets/       # Event_Management_Access, Razorpay_API_Access, Razorpay_Event_Publish
├── quickActions/         # Opportunity.Refund_and_Cancel
├── remoteSiteSettings/   # Google_reCAPTCHA
├── staticresources/      # cloudmeetBrand (logos, favicon, Manrope/DM Sans/JetBrains Mono WOFF2)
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

# Deploy metadata and run all local Apex tests
sf project deploy start --source-dir force-app --test-level RunLocalTests --target-org EventOrg

# Run local LWC lint & Jest unit tests across all 5 LWC components (GitHub Actions CI: .github/workflows/ci.yml)
npm run lint
npm run test:unit

# Publish Experience Cloud LWR changes
sf community publish --name "Event Registration Portal" --target-org EventOrg

# Re-schedule the hourly 24-hour reminder job
"EventReminderScheduler.scheduleHourly();" | sf apex run --target-org EventOrg
```
