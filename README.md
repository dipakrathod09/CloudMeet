<p align="left">
  <img src="force-app/main/default/staticresources/cloudmeetBrand/images/logo-light.svg" alt="CloudMeet" height="44" />
</p>

# CloudMeet — Event Management, Registration & Service Cloud (Salesforce DX)

**Discover. Register. Connect.**

An end-to-end Salesforce **Event Management, Registration, Payment, Check-In & Service Cloud** platform built on **Experience Cloud (LWR)**, **Lightning Web Components (LWC)**, **Standard CRM & Service Objects (`Product2`, `Lead`, `Opportunity`, `Contact`, `Account`, `Case`, `Entitlement`, `Knowledge__kav`)**, **Apex**, **Platform Events**, **Flows**, **Approval Processes**, **Omni-Channel**, **In-Page Razorpay Orders Checkout & Webhooks**, **Gmail SMTP Email Relay**, **Email-to-Lead / Web-to-Lead**, and **Google reCAPTCHA v2** (API `v68.0`).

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

| Domain                      | Salesforce / Platform Layer                                     | Key Components                                                                                                                                                                |
| --------------------------- | --------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **Brand & Design System**   | Static Resource + LWR CSS                                       | `cloudmeetBrand` (logos, favicon, WOFF2 fonts), `styles.css`, `mainAppPage`                                                                                                   |
| **Portal Shell**            | Experience Cloud LWR (`scopedHeaderAndFooter`)                  | `cmHeader` (Light/Dark/System switcher), `cmFooter`, `home` view                                                                                                              |
| **Events**                  | `Product2` (`Event` RecordType) + `Event_Settings__mdt`         | `Max_Seats__c`, `Remaining_Seats__c`, `Ticket_Price__c`, `Start_DateTime__c`, `Allow_Special_Requests__c`, `Event_Settings.Default`                                           |
| **Registration & Tracking** | `Lead` & `Opportunity` (`Event_Registration` RecordType)        | `registrationWizard` (Hero, 3-step registration, Track Registration + Support Drawer), `PublicRegistrationService`, `EventController`, `LeadHandler`, `OpportunityHandler`    |
| **Payments & Refunds**      | `Payment__c`, `RazorpayCheckout.page`, `Razorpay_Settings__mdt` | `RazorpayService`, `RazorpayWebhookResource`, `CreatePaymentLinkQueueable`, `RefundPaymentQueueable`, `Refund_and_Cancel_Registration` Flow                                   |
| **Outbound Email Pipeline** | Gmail SMTP Relay (`smtp.gmail.com:587`) + Flows                 | `PublicRegistrationService.dispatchEmails`, `Send_CloudMeet_Email`, `Case_Attendee_Email_Notification`                                                                        |
| **VIP Approvals & Roles**   | 3-Tier Role Hierarchy + Approval Processes                      | `CloudMeet_Admin` → `Service_and_Approval_Agent` & `Event_Organizer`; `VIP_Lead_Approval`, `VIP_Opportunity_Approval`, `VIP_Registration_Approval`                            |
| **Bot Protection**          | `reCAPTCHA_Settings__mdt`, `RecaptchaWidget.page`               | `RecaptchaService`, Google reCAPTCHA v2 (`610px` modal + `siteverify`)                                                                                                        |
| **Inbound Leads**           | Email Service + Public VF Form                                  | `InboundEmailToLeadHandler`, `EventInquiry.page`, `web-to-lead/event-inquiry.html`                                                                                            |
| **Check-In & Analytics**    | `Opportunity.Checked_In__c`, `Checked_In_At__c`                 | `eventCheckIn`, `eventAnalyticsDashboard`, `EventCheckInService`, `EventAnalyticsService`                                                                                     |
| **Service Cloud & Support** | `Case`, `Entitlement`, Omni-Channel, `Knowledge__kav`           | `CloudMeet_Service_Console`, `EventSupport.page` (FAQs + Web-to-Case), `CaseSupportService`, `CaseHandler`, `caseKnowledgeSidebar`, Queues, Escalations, Reports & Dashboards |

```mermaid
flowchart TD
    Visitor["Portal Visitor (Guest or Logged-In User)"] --> Wizard["LWC: registrationWizard + cmHeader + cmFooter"]
    Visitor --> SupportVF["VF: EventSupport.page (Knowledge FAQs + Web-to-Case)"]
    Wizard --> CaptchaFrame["VF Iframe: RecaptchaWidget.page"]
    Wizard --> CheckoutFrame["VF Iframe: RazorpayCheckout.page"]
    Wizard --> Controller["Apex: EventController & CaseSupportService"]
    Controller --> Service["Apex: PublicRegistrationService (without sharing)"]
    CaptchaFrame -->|postMessage token| Wizard
    Service -->|Verify token| Recaptcha["RecaptchaService -> Google siteverify"]
    Service -->|Lock Event Row FOR UPDATE| Product["Product2 (Event) + PricebookEntry"]
    Service -->|Free / Approved| OppFlow["Lead -> Contact + Opportunity + OLI + OCR"]
    Service -->|Paid Order| OrdersAPI["RazorpayService -> Razorpay_API (/v1/orders)"]
    OrdersAPI --> CheckoutFrame
    CheckoutFrame -->|PAYMENT_SUCCESS| Confirm["confirmOrderPayment -> fetchPayment -> settleConfirmedPayment"]
    RazorpayWH["RazorpayWebhookResource (/services/apexrest/razorpay/webhook)"] --> Confirm
    Service -->|Booking / VIP / Refund Emails| Dispatcher["PublicRegistrationService.dispatchEmails -> Gmail Email Relay"]
    SupportVF --> CaseRules["Case Assignment + Entitlement (CloudMeet_Event_SLA)"]
    Wizard -->|Need Help? + FAQs| CaseSvc["CaseSupportService (createSupportCase / searchPublicFaqs)"]
    CaseSvc --> CaseRules
    CaseRules --> Omni["Omni-Channel Queues (Payment / Technical / Registration)"]
    Omni --> Console["CloudMeet Service Console (caseKnowledgeSidebar + Resend QR Pass)"]
    CaseRules --> CaseMail["Flow: Case_Attendee_Email_Notification (Received / Resolved)"]
```

### Key Technical Decisions

- **In-Page Razorpay Orders Modal (`RazorpayCheckout.page`) over Payment Links:** Runs Razorpay `checkout.js` cleanly outside Lightning Web Security (LWS) in an isolated iframe, avoids test-mode payment-link quotas, eliminates external redirect round-trips, and backs VIP approved Leads with HMAC-SHA256 signed `?checkoutLeadId=` checkout URLs.
- **Concurrency Safety (`FOR UPDATE` + Auto-Refund):** `PublicRegistrationService` locks the `Product2` event row during settlement; if concurrent buyers claim the last seat mid-checkout, `settleConfirmedPayment` rolls back seat allocation, waitlists the buyer, and triggers `RefundPaymentQueueable` automatically.
- **Enterprise Case Isolation (`Private` OWD + Role Hierarchy):** Setting `Case` OWD to `Private` (`DefaultCaseAccess = None`) with `Share_Non_Payment_Cases_With_Service_Agent` keeps financial `Payment / Refund` tickets restricted to `CloudMeet_Admin` while giving `Service_and_Approval_Agent` full access to `Technical Support` and `Registration Support` queues.
- **Resilient Email Delivery:** Outbound booking, VIP, QR pass, refund, and Case notification emails route through verified `OrgWideEmailAddress` + Gmail SMTP Email Relay (`smtp.gmail.com:587`) with fault paths on Flows so transient mail errors never roll back bookings or support tickets.

---

## Core Features

### 1. CloudMeet Portal Experience (`cmHeader`, `cmFooter`, `registrationWizard`)

- **Calm UI Brand Shell:** Sticky header with automatic Light/Dark CloudMeet logos, navigation (`Explore Events`, `Track Registration`, `Contact Us`), theme switcher, and minimal footer.
- **Event-First 3-Step Registration (Single, Group & Repeat):**
  - **Discovery:** Live upcoming events, category pills (`Product2.Family`), search, filter chips (**All**, **Free**, **Paid**, **Open Seats**), capacity meters, and group seat selector (`1` up to `Max_Group_Size__c`, capped by remaining seats).
  - **Your Details & Additional Attendees:** Primary Buyer + co-attendees (`First Name`, `Last Name`, `Email`) with repeat-booking enforcement (`Max_Registrations_Per_Email__c`).
  - **Background & Pay:** Summary card with dark-mode-safe `lightning-combobox` overlays (`dropdown-alignment="auto"`), dynamic pricing/VIP/waitlist CTAs, and **Google reCAPTCHA v2 Security Modal**.
- **Track Registration & Calendar Invite:** Privacy-safe lookup (`Email` + `Booking Reference` or `Last Name`) showing booking status, **Complete Payment** checkout links, **Add to Google Calendar**, `.ics` attachments, and an integrated **Need Help?** ticket drawer.
- **Waitlist Seat-Reopened Alerts:** Automatically emails open `Event Waitlist` Leads when a refund/cancellation opens seats and transitions them to `Working - Contacted`.

### 2. In-Page Razorpay Orders Checkout, Webhooks & Refunds

- **In-Page Checkout Modal (`RazorpayCheckout.page`):** `PublicRegistrationService.createCheckoutOrder` creates a Razorpay Order (`POST /v1/orders`) and opens the Razorpay modal inside a Visualforce iframe overlay with Test Mode ribbon — verifying payment server-side via `confirmOrderPayment` (`GET /v1/payments/{id}`) without redirect latency.
- **Idempotent Webhooks & Auto-Refunds:** `RazorpayWebhookResource` (`/services/apexrest/razorpay/webhook`) validates `X-Razorpay-Signature` (HMAC-SHA256), settles confirmed bookings (`FOR UPDATE` seat lock), and queues automatic Razorpay refunds if concurrent buyers claim the last seat mid-checkout.
- **Manual Refunds (`Opportunity.Refund_and_Cancel`):** Runs `Refund_and_Cancel_Registration` → `RazorpayService.refundAndCancelOpportunities` (supporting both full refunds and partial single-seat group refunds), restores capacity, triggers waitlist alerts, and emails the attendee their `rfnd_...` confirmation.

### 3. VIP Approvals & 3-Tier Role Hierarchy

- **Role Hierarchy:** `CloudMeet_Admin` (`System Administrator`) sits above `Service_and_Approval_Agent` (`Event_Organizer` profile with Support, Knowledge & `Event_Management_Access` permissions) and `Event_Organizer`.
- **Signed VIP Checkout Flow:** Paid VIP requests submit to `Lead.VIP_Lead_Approval`; once approved, `LeadHandler` generates an HMAC-signed `?checkoutLeadId=...` portal checkout URL and emails the VIP attendee so payment opens the in-page Razorpay Checkout modal and converts to an `Approved` Opportunity.

### 4. Multi-Agent Service Cloud, Public Knowledge FAQs & SLAs

- **Dual Attendee Intake + Public FAQs (Case Deflection):**
  - **Attendee Support Page (`EventSupport.page`):** Pairs a searchable, expandable FAQ accordion powered by published `Knowledge__kav` articles (`CaseSupportService.getPublicFaqsJson()`) with a reCAPTCHA-protected Web-to-Case form.
  - **Track Registration Support Drawer (`registrationWizard`):** Auto-suggests category-matched published FAQs (`CaseSupportService.searchPublicFaqs`) before submitting a Case and lists existing tickets inline.
  - **Email-to-Case & Auto-Linking (`CaseHandler`):** Auto-links `Booking_Reference__c` / `Opportunity__c` / `Product2` / `Contact`, infers `Case_Category__c`, and attaches `CloudMeet_Event_SLA`.
- **Queues, Omni-Channel & `Private` Case Isolation:**
  - `Case.assignmentRules` routes tickets into **`Payment Support`** (`DIPAK RATHOD`), **`Technical Support`** (`Service & Approval Agent`), and **`Registration Support`** (shared), with **`120s` Omni-Channel push timeouts** (`Payment_Case_Routing`, `Technical_Case_Routing`, `Registration_Case_Routing`).
  - `Case` OWD is **`Private`** (`DefaultCaseAccess = None`) with `Share_Non_Payment_Cases_With_Service_Agent` sharing non-payment tickets while keeping **`Payment / Refund`** financial cases isolated to `CloudMeet_Admin`.
- **SLA Milestones, Escalations, Console Tools & Notifications:**
  - `CloudMeet_Event_SLA` tracks **First Response to Customer** (`60 min`) and **Case Resolution** (`1440 min`), auto-completed by `CaseHandler` on status transitions.
  - `Case.escalationRules` escalates unclosed `High` (`30 min`) and `Medium` (`120 min`) tickets to `CloudMeet_Admin`.
  - `CloudMeet_Service_Console` includes `caseKnowledgeSidebar` (`CloudMeet_Support_Topics`), **`Resend_QR_Pass`** Quick Action, and **Event Service Reports & Dashboards**.
  - **`Case_Attendee_Email_Notification` Flow** emails attendees via `OrgWideEmailAddress` when a Case is created and again when it is closed/resolved.

### 5. Event Day Check-In, QR Pass & Organizer Analytics

- **QR Entry Pass & `.ics` Calendar Invite (`EventCheckInService`):** Embedded HTML QR passes in confirmation, VIP approval, resent-pass, and 24-hour reminder emails.
- **Check-In & Analytics (`eventCheckIn`, `eventAnalyticsDashboard`):** One-click check-in scanner, live net revenue KPIs (reflecting partial refunds), seat utilization, and lead conversion breakdown.
- **24-Hour Reminder Job:** `EventReminderScheduler` (`0 0 * * * ?`) + `EventReminderService` sends reminders with `Reminder_Sent__c` idempotency.

---

## Project Structure

```text
docs/
└── screenshots/                # Verified Light & Dark theme screenshots
force-app/main/default/
├── applications/               # CloudMeet_Service_Console, Event_Organizer, Event_Approver
├── approvalProcesses/          # Lead.VIP_Lead_Approval, Opportunity.VIP_Opportunity_Approval,
│                               # Registration__c.VIP_Registration_Approval
├── assignmentRules/            # Case.assignmentRules (Payment / Technical / Registration queues)
├── classes/                    # EventController, PublicRegistrationService, RazorpayService,
│                               # RazorpayWebhookResource, CaseSupportService, CaseHandler,
│                               # LeadHandler, OpportunityHandler, RegistrationHandler,
│                               # InboundEmailToLeadHandler, RecaptchaService,
│                               # EventCheckInService, EventAnalyticsService, EventReminder* + Tests
├── customMetadata/             # Event_Settings.Default, Razorpay_Settings.Default, reCAPTCHA_Settings.Default
├── dashboards/                 # Event_Service_Dashboards
├── datacategorygroups/         # CloudMeet_Support_Topics
├── digitalExperiences/         # LWR site (Event_Registration_Portal1: styles, header/footer, home)
├── duplicateRules/             # Allow + Alert + Report rules for Lead, Contact, Account
├── entitlementProcesses/       # CloudMeet_Event_SLA (First Response 60m, Resolution 1440m)
├── escalationRules/            # Case.escalationRules (High 30m, Medium 120m)
├── externalCredentials/        # Razorpay_External_Credential
├── flexipages/                 # Case_Record_Page (Knowledge sidebar, Milestones, Actions)
├── flows/                      # Case_Attendee_Email_Notification, Resend_QR_Pass_From_Case,
│                               # Refund_and_Cancel_Registration, Send_CloudMeet_Email,
│                               # Assign_Opportunity_Registration_Status, Submit_*_VIP_Registration, etc.
├── layouts/                    # Case, Lead, Opportunity, reCAPTCHA_Settings__mdt Page Layouts
├── lwc/                        # cmHeader, cmFooter, registrationWizard, caseKnowledgeSidebar,
│                               # eventCheckIn, eventAnalyticsDashboard
├── namedCredentials/           # Razorpay_API
├── objects/                    # Product2, Lead, Opportunity, Case, Payment__c, Knowledge__kav, etc.
├── pages/                      # RazorpayCheckout.page, RecaptchaWidget.page,
│                               # EventSupport.page, EventInquiry.page
├── permissionsets/             # Event_Management_Access, Razorpay_API_Access, Razorpay_Event_Publish
├── presenceUserConfigs/        # CloudMeet_Agent_Presence
├── profiles/                   # Event Registration Portal Profile, Event_Organizer, Event_Approver
├── queueRoutingConfigs/        # Payment_Case_Routing, Technical_Case_Routing, Registration_Case_Routing
├── queues/                     # Payment_Support_Queue, Technical_Support_Queue, Registration_Support_Queue
├── quickActions/               # Case.Resend_QR_Pass, Opportunity.Refund_and_Cancel
├── remoteSiteSettings/         # Google_reCAPTCHA
├── reports/                    # Event_Service_Reports
├── roles/                      # CloudMeet_Admin, Service_and_Approval_Agent, Event_Organizer, Event_Approver
├── serviceChannels/            # Case_Channel
├── servicePresenceStatuses/    # Available_Cases, Busy_Break
├── sharingRules/               # Case.sharingRules (Share_Non_Payment_Cases_With_Service_Agent)
├── staticresources/            # cloudmeetBrand (logos, favicon, Manrope/DM Sans/JetBrains Mono WOFF2)
├── tabs/                       # Payment__c, Event_Check_In, Event_Analytics
└── triggers/                   # CaseTrigger, LeadTrigger, OpportunityTrigger, PaymentLinkRequestTrigger
web-to-lead/
└── event-inquiry.html          # Standalone Web-to-Lead HTML form with Google reCAPTCHA v2
```

---

## Local Development & Deployment

### Prerequisites

- [Salesforce CLI (`sf`)](https://developer.salesforce.com/tools/salesforcecli)
- Node.js (for Prettier / ESLint / LWC Jest scripts in `package.json`)

### Common Commands

```powershell
# Authenticate an org
sf org login web -a EventOrg

# If updating Apex classes referenced by the hourly reminder job, abort it first:
"for (CronTrigger ct : [SELECT Id FROM CronTrigger WHERE CronJobDetail.Name = 'Event 24-Hour Reminder Hourly']) { System.abortJob(ct.Id); }" | sf apex run --target-org EventOrg

# Deploy metadata and run all local Apex tests (76/76 passing)
sf project deploy start --source-dir force-app --test-level RunLocalTests --target-org EventOrg

# Run local LWC lint & Jest unit tests (3 suites, 10/10 passing; CI: .github/workflows/ci.yml)
npm run lint
npm run test:unit

# Publish Experience Cloud LWR changes
sf community publish --name "Event Registration Portal" --target-org EventOrg

# Re-schedule the hourly 24-hour reminder job
"EventReminderScheduler.scheduleHourly();" | sf apex run --target-org EventOrg
```
