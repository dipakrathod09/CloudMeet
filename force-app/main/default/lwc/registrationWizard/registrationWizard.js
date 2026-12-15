import { LightningElement, wire, track } from "lwc";

import getOpenEvents from "@salesforce/apex/PublicRegistrationService.getOpenEvents";
import getPortalConfig from "@salesforce/apex/PublicRegistrationService.getPortalConfig";
import registerCandidate from "@salesforce/apex/EventController.registerCandidate";
import getRegisteredEventIds from "@salesforce/apex/PublicRegistrationService.getRegisteredEventIds";
import getPendingPaymentByGroup from "@salesforce/apex/PublicRegistrationService.getPendingPaymentByGroup";
import createCheckoutOrder from "@salesforce/apex/PublicRegistrationService.createCheckoutOrder";
import confirmOrderPayment from "@salesforce/apex/PublicRegistrationService.confirmOrderPayment";
import getPaymentStatus from "@salesforce/apex/EventController.getPaymentStatus";
import lookupRegistration from "@salesforce/apex/PublicRegistrationService.lookupRegistration";
import createSupportCase from "@salesforce/apex/CaseSupportService.createSupportCase";
import getSupportCases from "@salesforce/apex/CaseSupportService.getSupportCases";
import searchPublicFaqs from "@salesforce/apex/CaseSupportService.searchPublicFaqs";
import { refreshApex } from "@salesforce/apex";

const SUPPORT_CATEGORY_OPTIONS = [
  { label: "Payment / Refund", value: "Payment / Refund" },
  { label: "QR Pass / Technical", value: "QR Pass / Technical" },
  { label: "Registration / VIP", value: "Registration / VIP" },
  { label: "General Inquiry", value: "General Inquiry" }
];
import isGuest from "@salesforce/user/isGuest";

// ─── DROPDOWN OPTIONS ────────────────────────────────────────────────────────

const JOB_TITLE_OPTIONS = [
  { label: "Student", value: "Student" },
  { label: "Software Developer / Engineer", value: "Software Developer" },
  { label: "Data Scientist / Analyst", value: "Data Scientist" },
  { label: "Product Manager", value: "Product Manager" },
  { label: "UX / UI Designer", value: "UX Designer" },
  { label: "DevOps / Cloud Engineer", value: "DevOps Engineer" },
  { label: "Business Analyst", value: "Business Analyst" },
  { label: "Consultant", value: "Consultant" },
  { label: "Architect", value: "Architect" },
  { label: "Manager / Team Lead", value: "Manager" },
  { label: "Entrepreneur / Founder", value: "Entrepreneur" },
  { label: "Educator / Researcher", value: "Educator" },
  { label: "Other", value: "Other" }
];

const QUALIFICATION_OPTIONS = [
  { label: "High School / 12th", value: "High School" },
  { label: "Diploma", value: "Diploma" },
  {
    label: "Bachelor's (B.E. / B.Tech / B.Sc / BCA / BBA)",
    value: "Bachelor's"
  },
  { label: "Master's (M.E. / M.Tech / M.Sc / MCA / MBA)", value: "Master's" },
  { label: "Ph.D. / Doctorate", value: "PhD" },
  { label: "Professional Certification", value: "Certification" },
  { label: "Other", value: "Other" }
];

const EXPERIENCE_OPTIONS = [
  { label: "Less than 1 year", value: "0" },
  { label: "1 – 3 years", value: "2" },
  { label: "3 – 5 years", value: "4" },
  { label: "5 – 10 years", value: "7" },
  { label: "More than 10 years", value: "11" }
];

const FILTER_TABS = [
  { label: "All", value: "ALL" },
  { label: "Free", value: "FREE" },
  { label: "Paid", value: "PAID" },
  { label: "Open Seats", value: "OPEN" }
];

// ─── INITIAL STATE ───────────────────────────────────────────────────────────

const POLL_DELAYS_MS = [350, 500, 750, 1000, 1500, 2000];

const INITIAL_FORM = {
  firstName: "",
  lastName: "",
  email: "",
  phone: "",
  jobTitle: "",
  qualification: "",
  company: "",
  yearsOfExperience: "",
  eventId: ""
};

// ─── COMPONENT ───────────────────────────────────────────────────────────────

export default class RegistrationWizard extends LightningElement {
  // ── State ─────────────────────────────────────────────────────────────────

  mode = "register"; // 'register' | 'track'
  step = 1;

  @track form = { ...INITIAL_FORM };
  @track additionalAttendees = [];
  seatCount = 1;
  maxGroupSize = 5;
  maxPerEmail = 5;
  activeGroupKey = "";
  repeatBookingWarning = "";

  events = [];
  wiredEventsResult = null;
  eventError = null;
  isLoadingEvents = true;
  isSubmitting = false;
  isCheckingDuplicate = false;
  isComplete = false;
  resultStatus = "";
  submittedRequestType = "";
  submittedIsPaidEvent = false;
  message = "";
  messageType = "error";
  checkoutUrl = "";
  showNoEventWarning = false;
  showCaptchaModal = false;
  captchaToken = "";
  showCheckoutOverlay = false;
  checkoutFrameReady = false;
  pendingOrderContext = null;
  registeredEventIds = [];
  pollingPaymentStatus = false;
  isPreparingCheckout = false;
  isVerifyingPayment = false;
  paymentCallbackStatus = "";
  activePaymentLinkId = "";
  pollCount = 0;
  maxPollCount = 18;
  _pollSessionId = 0;
  _pollTimerId = null;
  _statusTimerId = null;

  eventSearchTerm = "";
  eventFilter = "ALL";

  successEventName = "";
  successEventDate = "";
  successEventStartIso = "";
  successEventDescription = "";
  successBookingRef = "";
  successGroupAttendees = [];

  // Track registration lookup state
  lookupEmail = "";
  lookupToken = "";
  lookupError = "";
  isLookingUp = false;
  hasLookupSubmitted = false;
  lookupResults = [];

  // Portal Support Case intake state (inside Track Registration)
  supportOpen = false;
  supportBookingRef = "";
  supportEventName = "";
  supportCategory = "QR Pass / Technical";
  supportSubject = "";
  supportDescription = "";
  supportError = "";
  isSubmittingSupport = false;
  supportCreatedCase = null;
  supportCases = [];
  supportFaqs = [];
  supportFaqSearch = "";
  _categoryFaqs = [];

  // ── Dropdown option lists ──────────────────────────────────────────────────

  get supportCategoryOptions() {
    return SUPPORT_CATEGORY_OPTIONS;
  }
  get supportPageUrl() {
    return "/eventsvforcesite/apex/EventSupport";
  }

  get jobTitleOptions() {
    return JOB_TITLE_OPTIONS;
  }
  get qualificationOptions() {
    return QUALIFICATION_OPTIONS;
  }
  get experienceOptions() {
    return EXPERIENCE_OPTIONS;
  }

  // ── Lifecycle hooks ───────────────────────────────────────────────────────

  connectedCallback() {
    this._boundCaptchaHandler = this.handleCaptchaMessage.bind(this);
    window.addEventListener("message", this._boundCaptchaHandler);

    this._boundNavHandler = this.handleExternalNavigation.bind(this);
    window.addEventListener("cmnavigate", this._boundNavHandler);

    const params = new URLSearchParams(window.location.search);
    const checkoutLeadId = params.get("checkoutLeadId");
    const checkoutGroupKey = params.get("groupKey");
    const checkoutToken = params.get("token");
    const razorpayLinkId = params.get("razorpay_payment_link_id");
    const razorpayStatus = params.get("razorpay_payment_link_status") || "";

    if (checkoutLeadId && checkoutGroupKey && checkoutToken) {
      this.stripQueryParams();
      this.resumePortalCheckout(
        checkoutLeadId,
        checkoutGroupKey,
        checkoutToken
      );
    } else if (razorpayLinkId) {
      this.mode = "register";
      this.isVerifyingPayment = true;
      this.paymentCallbackStatus = razorpayStatus.toLowerCase();
      this.activePaymentLinkId = razorpayLinkId;
      this.checkPaymentStatus(razorpayLinkId);
      this.stripQueryParams();
    }
  }

  stripQueryParams() {
    const cleanUrl = window.location.origin + window.location.pathname;
    window.history.replaceState({}, document.title, cleanUrl);
  }

  async resumePortalCheckout(leadId, groupKey, checkoutToken) {
    this.mode = "register";
    this.step = 3;
    this.isSubmitting = true;
    this.isPreparingCheckout = true;
    this.message = "";
    try {
      const orderRes = await createCheckoutOrder({
        leadId,
        groupKey,
        checkoutToken
      });
      if (
        this.openModalFromOrderResponse(
          leadId,
          groupKey,
          checkoutToken,
          orderRes,
          ""
        )
      ) {
        return;
      }
      this.message =
        "This payment session has already been completed or expired. Use Track Registration to check your booking.";
      this.messageType = "warning";
    } catch (err) {
      this.message =
        err?.body?.message ||
        "Unable to initialize payment checkout. Please try again.";
      this.messageType = "error";
    } finally {
      if (!this.showCheckoutOverlay) {
        this.isPreparingCheckout = false;
        this.isSubmitting = false;
      }
    }
  }

  openModalFromOrderResponse(
    leadId,
    groupKey,
    checkoutToken,
    orderRes,
    fallbackEmail
  ) {
    if (
      !orderRes ||
      orderRes.status !== "OPEN_MODAL" ||
      !orderRes.orderId ||
      !orderRes.keyId
    ) {
      return false;
    }
    if (orderRes.eventName && !this.successEventName) {
      this.successEventName = orderRes.eventName;
    }
    const options = {
      key: orderRes.keyId,
      amount: orderRes.amountInPaise,
      currency: orderRes.currency || "INR",
      name: "CloudMeet",
      description: orderRes.eventName || this.successEventName,
      order_id: orderRes.orderId,
      prefill: {
        name: orderRes.name || "",
        email: orderRes.email || fallbackEmail || "",
        contact: orderRes.phone || ""
      }
    };
    this.pendingOrderContext = {
      leadId,
      groupKey,
      checkoutToken,
      options
    };
    this.launchCheckoutOverlay(options);
    return true;
  }

  disconnectedCallback() {
    this.clearPaymentTimers();
    this.showCheckoutOverlay = false;
    this.showCaptchaModal = false;
    this.syncOverlayState();
    if (this._boundCaptchaHandler) {
      window.removeEventListener("message", this._boundCaptchaHandler);
    }
    if (this._boundNavHandler) {
      window.removeEventListener("cmnavigate", this._boundNavHandler);
    }
  }

  syncOverlayState() {
    const open = Boolean(this.showCheckoutOverlay || this.showCaptchaModal);
    document.documentElement.style.overflow = open ? "hidden" : "";
    window.dispatchEvent(
      new CustomEvent("cmoverlaychange", { detail: { open } })
    );
  }

  clearPaymentTimers() {
    this._pollSessionId += 1;
    if (this._pollTimerId) {
      clearTimeout(this._pollTimerId);
      this._pollTimerId = null;
    }
    if (this._statusTimerId) {
      clearTimeout(this._statusTimerId);
      this._statusTimerId = null;
    }
  }

  handleExternalNavigation(event) {
    const target = event?.detail?.view;
    if (target === "track") {
      this.openTrackMode();
    } else if (target === "events") {
      this.openRegisterMode();
      this.scrollToEvents();
    }
  }

  scrollToEvents() {
    this.mode = "register";
    const el = this.template.querySelector("#events-top");
    if (el) {
      el.scrollIntoView({ behavior: "smooth", block: "start" });
    }
  }

  openTrackMode() {
    this.clearPaymentTimers();
    this.isPreparingCheckout = false;
    this.isVerifyingPayment = false;
    this.mode = "track";
    this.lookupError = "";
    if (this.form.email && !this.lookupEmail) {
      this.lookupEmail = this.form.email;
    }
    window.scrollTo({ top: 0, behavior: "smooth" });
  }

  openRegisterMode() {
    this.mode = "register";
    window.scrollTo({ top: 0, behavior: "smooth" });
  }

  get vfBasePath() {
    return window.location.pathname.startsWith("/events")
      ? "/eventsvforcesite/apex"
      : "/apex";
  }
  get recaptchaIframeUrl() {
    return `${this.vfBasePath}/RecaptchaWidget`;
  }
  get razorpayIframeUrl() {
    return `${this.vfBasePath}/RazorpayCheckout`;
  }
  get showRecaptcha() {
    return true;
  }

  handleCaptchaMessage(event) {
    if (event.origin !== window.location.origin) return;
    const payload = event.data;
    if (!payload) return;

    if (payload.source === "razorpay-checkout") {
      this.handleCheckoutModalMessage(payload);
      return;
    }

    if (payload.source !== "recaptcha-widget") return;

    if (payload.type === "CAPTCHA_SUCCESS") {
      this.captchaToken = payload.token || "";
      this.showCaptchaModal = false;
      this.syncOverlayState();
      if (this.isStepThree && !this.isSubmitting && !this.isComplete) {
        this.handleSubmit();
      }
    } else if (
      payload.type === "CAPTCHA_EXPIRED" ||
      payload.type === "CAPTCHA_ERROR"
    ) {
      this.captchaToken = "";
    }
  }

  launchCheckoutOverlay(options) {
    this.isPreparingCheckout = false;
    this.checkoutFrameReady = false;
    this.showCheckoutOverlay = true;
    this.syncOverlayState();
    const iframe = this.template.querySelector(
      "iframe.razorpay-checkout-frame"
    );
    if (iframe && iframe.contentWindow) {
      iframe.contentWindow.postMessage(
        { source: "cloudmeet-wizard", type: "OPEN_CHECKOUT", options },
        window.location.origin
      );
    }
  }

  handleCheckoutModalMessage(msg) {
    if (msg.type === "CHECKOUT_READY") {
      this.checkoutFrameReady = true;
      const options = this.pendingOrderContext?.options;
      const iframe = this.template.querySelector(
        "iframe.razorpay-checkout-frame"
      );
      if (options && iframe && iframe.contentWindow) {
        iframe.contentWindow.postMessage(
          { source: "cloudmeet-wizard", type: "OPEN_CHECKOUT", options },
          window.location.origin
        );
      }
    } else if (msg.type === "PAYMENT_SUCCESS") {
      this.showCheckoutOverlay = false;
      this.checkoutFrameReady = false;
      this.syncOverlayState();
      this.completeModalOrderPayment(msg.payload);
    } else if (msg.type === "PAYMENT_DISMISSED") {
      this.showCheckoutOverlay = false;
      this.checkoutFrameReady = false;
      this.syncOverlayState();
      this.isPreparingCheckout = false;
      this.isSubmitting = false;
      if (!this.message) {
        this.message =
          "Payment was closed before completion. Click Proceed to reopen Razorpay checkout.";
        this.messageType = "warning";
      }
    } else if (msg.type === "PAYMENT_FAILED") {
      this.message =
        msg.payload?.description ||
        "Payment failed inside Razorpay. You can retry with another method.";
      this.messageType = "error";
    } else if (msg.type === "CHECKOUT_ERROR") {
      this.showCheckoutOverlay = false;
      this.checkoutFrameReady = false;
      this.syncOverlayState();
      this.isPreparingCheckout = false;
      this.isSubmitting = false;
      this.message =
        msg.payload?.message || "Unable to open Razorpay checkout modal.";
      this.messageType = "error";
    }
  }

  async completeModalOrderPayment(paymentPayload) {
    const ctx = this.pendingOrderContext;
    if (!ctx || !paymentPayload?.razorpay_payment_id) {
      this.isSubmitting = false;
      return;
    }

    this.mode = "register";
    this.isVerifyingPayment = true;
    this.paymentCallbackStatus = "paid";
    this.message = "";

    try {
      const response = await confirmOrderPayment({
        leadId: ctx.leadId,
        groupKey: ctx.groupKey,
        checkoutToken: ctx.checkoutToken,
        orderId: paymentPayload.razorpay_order_id || ctx.options?.order_id,
        paymentId: paymentPayload.razorpay_payment_id
      });

      this.pendingOrderContext = null;
      this.isVerifyingPayment = false;

      if (response?.status === "REFUNDED") {
        this.resultStatus = "WAITLIST_ADDED";
        this.message =
          response.message || "Event sold out - Refund has been initiated";
        this.messageType = "warning";
        this.isComplete = true;
      } else {
        this.resultStatus = "Confirmed";
        this.successEventName =
          response?.eventName || this.successEventName || "";
        this.successEventDate =
          response?.eventDate || this.successEventDate || "";
        this.successEventStartIso =
          response?.eventStartIso || this.successEventStartIso || "";
        this.successBookingRef = response?.bookingReference || "";
        this.successGroupAttendees = Array.isArray(response?.attendees)
          ? response.attendees
          : [];
        this.isComplete = true;
      }
      if (this.wiredEventsResult) {
        try {
          await refreshApex(this.wiredEventsResult);
        } catch {
          // non-fatal
        }
      }
    } catch (error) {
      this.isVerifyingPayment = false;
      this.message =
        error?.body?.message ||
        "Payment verification failed. Please check Track Registration or contact support.";
      this.messageType = "error";
    } finally {
      this.isSubmitting = false;
    }
  }

  closeCaptchaModal() {
    this.showCaptchaModal = false;
    this.syncOverlayState();
  }

  resetCaptcha() {
    this.captchaToken = "";
    this.showCaptchaModal = false;
    this.syncOverlayState();
    const iframe = this.template.querySelector("iframe.recaptcha-frame");
    if (iframe && iframe.contentWindow) {
      iframe.contentWindow.postMessage(
        { type: "RESET_CAPTCHA" },
        window.location.origin
      );
    }
  }

  // ── Track Registration Lookup ─────────────────────────────────────────────

  handleLookupEmailChange(event) {
    this.lookupEmail = event.detail.value;
    this.lookupError = "";
  }

  handleLookupTokenChange(event) {
    this.lookupToken = event.detail.value;
    this.lookupError = "";
  }

  async handleLookupSubmit() {
    const email = (this.lookupEmail || "").trim().toLowerCase();
    const token = (this.lookupToken || "").trim();
    if (!email || !token) {
      this.lookupError =
        "Please enter both your Email Address and Booking Reference (or Last Name).";
      return;
    }

    this.isLookingUp = true;
    this.lookupError = "";
    this.hasLookupSubmitted = false;
    this.supportOpen = false;
    this.supportCreatedCase = null;
    try {
      const rows = await lookupRegistration({ email, verification: token });
      this.lookupResults = (rows || []).map((row) => ({
        ...row,
        badgeClass: `status ${this.mapToneToClass(row.statusTone)}`
      }));
      this.hasLookupSubmitted = true;
      if (this.lookupResults.length) {
        try {
          const cases = await getSupportCases({ email, verification: token });
          this.supportCases = cases || [];
        } catch {
          this.supportCases = [];
        }
      } else {
        this.supportCases = [];
      }
    } catch (err) {
      this.lookupError =
        err?.body?.message || "Unable to check registration status right now.";
      this.lookupResults = [];
      this.supportCases = [];
    } finally {
      this.isLookingUp = false;
    }
  }

  handleOpenSupportForm(event) {
    const ref = event.currentTarget.dataset.ref || "";
    const eventName = event.currentTarget.dataset.event || "";
    this.supportBookingRef = ref;
    this.supportEventName = eventName;
    this.supportCategory = "QR Pass / Technical";
    this.supportSubject = ref
      ? `Support request for ${ref}`
      : `Support request for ${eventName || "CloudMeet Event"}`;
    this.supportDescription = "";
    this.supportFaqSearch = "";
    this.supportError = "";
    this.supportCreatedCase = null;
    this.supportOpen = true;
    this.loadSupportFaqs();
  }

  handleCloseSupportForm() {
    this.supportOpen = false;
    this.supportError = "";
  }

  handleSupportCategoryChange(event) {
    this.supportCategory = event.detail.value;
    this.supportError = "";
    this.loadSupportFaqs();
  }

  handleSupportFaqSearchChange(event) {
    this.supportFaqSearch = event.detail.value || "";
    this.filterSupportFaqs();
  }

  async loadSupportFaqs() {
    try {
      const faqs = await searchPublicFaqs({
        searchKey: null,
        caseCategory: this.supportCategory || null
      });
      this._categoryFaqs = faqs || [];
      this.filterSupportFaqs();
    } catch {
      this._categoryFaqs = [];
      this.supportFaqs = [];
    }
  }

  filterSupportFaqs() {
    const q = (this.supportFaqSearch || "").trim().toLowerCase();
    if (!q) {
      this.supportFaqs = this._categoryFaqs;
      return;
    }
    this.supportFaqs = this._categoryFaqs.filter((faq) => {
      const hay = [faq.title, faq.question, faq.summary]
        .filter(Boolean)
        .join(" ")
        .toLowerCase();
      return hay.includes(q);
    });
  }

  handleSupportSubjectChange(event) {
    this.supportSubject = event.detail.value;
    this.supportError = "";
  }

  handleSupportDescriptionChange(event) {
    this.supportDescription = event.detail.value;
  }

  async handleSubmitSupportCase() {
    const email = (this.lookupEmail || "").trim().toLowerCase();
    const token = (this.lookupToken || "").trim();
    const subject = (this.supportSubject || "").trim();
    if (!subject) {
      this.supportError = "Please enter a short summary of your issue.";
      return;
    }
    this.isSubmittingSupport = true;
    this.supportError = "";
    try {
      const created = await createSupportCase({
        email,
        verification: token,
        bookingReference: this.supportBookingRef || null,
        category: this.supportCategory,
        subject,
        description: (this.supportDescription || "").trim()
      });
      this.supportCreatedCase = created;
      this.supportCases = [created, ...(this.supportCases || [])];
      this.supportOpen = false;
    } catch (err) {
      this.supportError =
        err?.body?.message || "Unable to submit support ticket right now.";
    } finally {
      this.isSubmittingSupport = false;
    }
  }

  mapToneToClass(tone) {
    if (tone === "success") return "available";
    if (tone === "vip") return "vip";
    if (tone === "error") return "full";
    if (tone === "warning") return "vip";
    return "registered";
  }

  // ── Payment status polling ────────────────────────────────────────────────

  getPollDelayMs(attempt) {
    const idx = Math.min(Math.max(0, attempt), POLL_DELAYS_MS.length - 1);
    return POLL_DELAYS_MS[idx];
  }

  handleManualStatusCheck() {
    if (this.activePaymentLinkId && !this.pollingPaymentStatus) {
      this.pollCount = 0;
      this.checkPaymentStatus(this.activePaymentLinkId);
    }
  }

  async checkPaymentStatus(paymentLinkId, sessionId = this._pollSessionId) {
    if (sessionId !== this._pollSessionId) return;
    this.mode = "register";
    this.isVerifyingPayment = true;
    this.activePaymentLinkId = paymentLinkId;
    this.pollingPaymentStatus = true;

    try {
      const response = await getPaymentStatus({ paymentLinkId });
      if (sessionId !== this._pollSessionId) return;

      if (response.status === "CONFIRMED") {
        this.resultStatus = "Confirmed";
        this.successEventName = response.eventName || "";
        this.successEventDate = response.eventDate || "";
        this.successEventStartIso = response.eventStartIso || "";
        this.successBookingRef = response.bookingReference || "";
        this.successGroupAttendees = Array.isArray(response.attendees)
          ? response.attendees
          : [];
        this.isVerifyingPayment = false;
        this.isComplete = true;
        this.message = "";
      } else if (response.status === "REFUNDED") {
        this.resultStatus = "WAITLIST_ADDED";
        this.message =
          response.message || "Event sold out - Refund has been initiated";
        this.messageType = "warning";
        this.isVerifyingPayment = false;
        this.isComplete = true;
      } else if (
        response.status === "PENDING" &&
        this.pollCount < this.maxPollCount
      ) {
        const delay = this.getPollDelayMs(this.pollCount);
        this.pollCount++;
        // eslint-disable-next-line @lwc/lwc/no-async-operation
        this._statusTimerId = setTimeout(() => {
          this.checkPaymentStatus(paymentLinkId, sessionId);
        }, delay);
      } else if (response.status === "EXPIRED") {
        this.isVerifyingPayment = false;
        this.message = "Payment link has expired. Please register again.";
        this.messageType = "error";
      } else if (response.status === "FAILED") {
        this.isVerifyingPayment = false;
        this.message = "Payment failed. Please try again.";
        this.messageType = "error";
      } else {
        this.isVerifyingPayment = false;
        this.message =
          response.message ||
          "Payment verification in progress. Please check your email.";
        this.messageType = "info";
        this.resultStatus = "REQUEST_RECEIVED";
        this.isComplete = true;
      }
    } catch (error) {
      if (sessionId !== this._pollSessionId) return;
      console.error("Payment status check error:", error);
      this.isVerifyingPayment = false;
      this.message =
        "Unable to verify payment status. Please check your email or contact support.";
      this.messageType = "warning";
      this.resultStatus = "REQUEST_RECEIVED";
      this.isComplete = true;
    } finally {
      if (sessionId === this._pollSessionId) {
        this.pollingPaymentStatus = false;
      }
    }
  }

  // ── Wire: Upcoming Events ─────────────────────────────────────────────────

  @wire(getPortalConfig)
  wiredPortalConfig({ data }) {
    if (data) {
      if (data.maxGroupSize > 0) {
        this.maxGroupSize = Number(data.maxGroupSize);
      }
      if (data.maxPerEmail > 0) {
        this.maxPerEmail = Number(data.maxPerEmail);
      }
    }
  }

  @wire(getOpenEvents)
  wiredEvents(result) {
    this.wiredEventsResult = result;
    this.isLoadingEvents = false;
    if (result.data) {
      this.events = result.data;
      this.eventError = null;
    } else if (result.error) {
      this.events = [];
      this.eventError = result.error;
    }
  }

  // ── Computed getters ──────────────────────────────────────────────────────

  get isGuestUser() {
    return isGuest;
  }
  get isTrackMode() {
    return this.mode === "track";
  }
  get isPaymentTransition() {
    return this.isPreparingCheckout || this.isVerifyingPayment;
  }
  get showSubmittingSpinner() {
    return (
      this.isSubmitting &&
      !this.isPaymentTransition &&
      !this.showCheckoutOverlay
    );
  }

  get paymentTransitionTitle() {
    if (this.isPreparingCheckout) {
      return this.checkoutUrl
        ? "Redirecting to Razorpay..."
        : "Preparing Secure Checkout";
    }
    if (this.paymentCallbackStatus === "paid") {
      return "Payment Received — Issuing Your Pass";
    }
    return "Confirming Your Payment";
  }

  get paymentTransitionSubtitle() {
    if (this.isPreparingCheckout) {
      return this.checkoutUrl
        ? "Taking you to Razorpay to complete payment. Click below if you aren't redirected automatically."
        : "Locking your seats and generating your encrypted Razorpay checkout link…";
    }
    if (this.paymentCallbackStatus === "paid") {
      return "Finalizing your CloudMeet booking and sending your QR Entry Pass email…";
    }
    return "Checking your payment status with Razorpay and reserving your seats…";
  }

  get showHero() {
    return (
      this.mode === "register" &&
      this.step === 1 &&
      !this.isComplete &&
      !this.isPaymentTransition
    );
  }
  get showForm() {
    return (
      this.mode === "register" && !this.isComplete && !this.isPaymentTransition
    );
  }
  get currentStep() {
    return String(this.step);
  }
  get isStepOne() {
    return this.showForm && this.step === 1;
  }
  get isStepTwo() {
    return this.showForm && this.step === 2;
  }
  get isStepThree() {
    return this.showForm && this.step === 3;
  }
  get disableBack() {
    return this.step === 1 || this.isSubmitting || this.isCheckingDuplicate;
  }

  get filterOptions() {
    return FILTER_TABS.map((tab) => ({
      ...tab,
      chipClass:
        this.eventFilter === tab.value ? "filter-chip active" : "filter-chip"
    }));
  }

  get selectedEvent() {
    return this.events.find((e) => e.Id === this.form.eventId);
  }

  get selectedEventSummary() {
    const ev = this.selectedEvent;
    if (!ev) return null;
    const price = Number(ev.Ticket_Price__c ?? 0);
    const isPaid = price > 0;
    const seats = this.effectiveSeatCount;
    const totalPrice = price * seats;
    let modeLabel = isPaid
      ? seats > 1
        ? `Instant Checkout (${seats} seats)`
        : "Instant Checkout"
      : seats > 1
        ? `Free Entry (${seats} seats)`
        : "Free Entry";
    if (this.isVIPRequest) {
      modeLabel = isPaid ? "VIP Request (Pay if Approved)" : "VIP Request";
    } else if (this.isWaitlistRequest) {
      modeLabel = "Future Event List";
    }
    return {
      name: ev.Name,
      startDate: ev.Start_DateTime__c,
      isPaid,
      seatCount: seats,
      seatLabel: `${seats} ${seats === 1 ? "seat" : "seats"}`,
      priceLabel: isPaid ? `₹${totalPrice.toLocaleString("en-IN")}` : "Free",
      modeLabel
    };
  }

  get maxSelectableSeats() {
    const ev = this.selectedEvent;
    if (!ev || Number(ev.Remaining_Seats__c ?? 0) <= 0) {
      return 1;
    }
    return Math.max(
      1,
      Math.min(this.maxGroupSize, Math.floor(Number(ev.Remaining_Seats__c)))
    );
  }

  get showGroupSeatSelector() {
    const ev = this.selectedEvent;
    return Boolean(
      ev &&
      Number(ev.Remaining_Seats__c ?? 0) > 0 &&
      this.maxSelectableSeats > 1
    );
  }

  get effectiveSeatCount() {
    return this.showGroupSeatSelector
      ? Math.min(Math.max(1, this.seatCount), this.maxSelectableSeats)
      : 1;
  }

  get disableDecreaseSeats() {
    return this.effectiveSeatCount <= 1 || this.isSubmitting;
  }

  get disableIncreaseSeats() {
    return (
      this.effectiveSeatCount >= this.maxSelectableSeats || this.isSubmitting
    );
  }

  get hasAdditionalAttendees() {
    return this.additionalAttendees.length > 0;
  }

  get successGroupCountLabel() {
    return this.successGroupAttendees.length > 1
      ? `${this.successGroupAttendees.length} passes issued`
      : "";
  }

  get hasGroupAttendeeRefs() {
    return this.successGroupAttendees.length > 1;
  }

  get isVIPRequest() {
    const ev = this.selectedEvent;
    return Boolean(
      ev && Number(ev.Remaining_Seats__c) <= 0 && ev.Allow_Special_Requests__c
    );
  }

  get isWaitlistRequest() {
    const ev = this.selectedEvent;
    return Boolean(
      ev && Number(ev.Remaining_Seats__c) <= 0 && !ev.Allow_Special_Requests__c
    );
  }

  get submitLabel() {
    if (this.isSubmitting) return "Processing…";
    const price = Number(this.selectedEvent?.Ticket_Price__c ?? 0);
    const seats = this.effectiveSeatCount;
    const total = price * seats;
    const formattedPrice = total > 0 ? `₹${total.toLocaleString("en-IN")}` : "";

    if (this.isVIPRequest) {
      return price > 0
        ? `Submit VIP Request (${formattedPrice} if approved)`
        : "Submit VIP Request";
    }
    if (this.isWaitlistRequest) return "Join Future Event List";
    if (total > 0) {
      return seats > 1
        ? `Proceed to Pay ${formattedPrice} (${seats} seats) →`
        : `Proceed to Pay ${formattedPrice} →`;
    }
    return seats > 1 ? `Reserve ${seats} Free Seats ✓` : "Reserve Free Seat ✓";
  }

  get messageClass() {
    return `message ${this.messageType}`;
  }

  get showSuccessDetails() {
    return Boolean(this.successEventName || this.successBookingRef);
  }

  get calendarStartDate() {
    const raw =
      this.successEventStartIso ||
      this.events.find((ev) => ev.Name === this.successEventName)
        ?.Start_DateTime__c ||
      "";
    if (!raw) return null;
    const dt = new Date(raw);
    return Number.isNaN(dt.getTime()) ? null : dt;
  }

  get showCalendarActions() {
    const confirmed =
      this.resultStatus === "Confirmed" ||
      (this.resultStatus === "REQUEST_RECEIVED" && !this.submittedRequestType);
    return Boolean(
      confirmed && this.successEventName && this.calendarStartDate
    );
  }

  get googleCalendarUrl() {
    const start = this.calendarStartDate;
    if (!start) return "#";
    const end = new Date(start.getTime() + 2 * 60 * 60 * 1000);
    const fmt = (dt) =>
      dt
        .toISOString()
        .replace(/[-:]/g, "")
        .replace(/\.\d{3}Z$/, "Z");
    const details = this.successBookingRef
      ? `Booking Reference: ${this.successBookingRef}`
      : this.successEventDescription || "Registered via CloudMeet";
    const params = new URLSearchParams({
      action: "TEMPLATE",
      text: this.successEventName || "CloudMeet Event",
      dates: `${fmt(start)}/${fmt(end)}`,
      details
    });
    return `https://calendar.google.com/calendar/render?${params.toString()}`;
  }

  get successBadgeIconClass() {
    const positive =
      this.resultStatus === "Confirmed" ||
      this.resultStatus === "WAITLIST_ADDED" ||
      (this.resultStatus === "REQUEST_RECEIVED" &&
        this.submittedRequestType === "WAITLIST");
    return positive
      ? "success-icon-ring positive"
      : "success-icon-ring pending";
  }

  // ── Event cards ───────────────────────────────────────────────────────────

  get displayEvents() {
    return this.events.map((event) => {
      const seats = Number(event.Remaining_Seats__c ?? 0);
      const maxSeats = Number(event.Max_Seats__c ?? 0);
      const isFull = seats <= 0;
      const specialAllowed = event.Allow_Special_Requests__c;
      const unavailable = isFull && !specialAllowed;
      const registeredCount = this.registeredEventIds.filter(
        (id) => id === event.Id
      ).length;
      const limitReached = registeredCount >= this.maxPerEmail;
      const alreadyRegistered = registeredCount > 0;
      const selected = this.form.eventId === event.Id;

      const ticketPrice = Number(event.Ticket_Price__c ?? 0);
      const isFreeEvent = ticketPrice <= 0;
      const priceLabel = isFreeEvent
        ? "Free"
        : `₹${ticketPrice.toLocaleString("en-IN")}`;
      const priceClass = isFreeEvent ? "price-pill free" : "price-pill paid";

      let statusLabel, statusClass;

      if (limitReached) {
        statusLabel = "Booking Limit Reached";
        statusClass = "status registered";
      } else if (!isFull) {
        statusLabel = `${seats} ${seats === 1 ? "seat" : "seats"} left`;
        statusClass = "status available";
      } else if (specialAllowed) {
        statusLabel = "VIP Request Open";
        statusClass = "status vip";
      } else {
        statusLabel = "Full — Join Waitlist";
        statusClass = "status full";
      }

      let cardClass = "event-card";
      if (selected) cardClass += " selected";
      if (unavailable) cardClass += " unavailable";
      if (limitReached) cardClass += " registered";

      const showSeatMeter = !isFull && !limitReached && maxSeats > 0;
      const pctFilled =
        maxSeats > 0
          ? Math.min(
              100,
              Math.max(0, Math.round(((maxSeats - seats) / maxSeats) * 100))
            )
          : 0;

      return {
        ...event,
        selected,
        alreadyRegistered,
        registeredBadgeText:
          registeredCount === 1
            ? "1 booking on your email · You can still book another"
            : `${registeredCount} bookings on your email`,
        statusLabel,
        statusClass,
        cardClass,
        priceLabel,
        priceClass,
        isFreeEvent,
        isFull,
        showSeatMeter,
        seatBarStyle: `width: ${pctFilled}%`,
        seatCaption: `${seats} of ${maxSeats} seats available`,
        disabled: limitReached || this.isSubmitting
      };
    });
  }

  get filteredEvents() {
    const q = (this.eventSearchTerm || "").trim().toLowerCase();
    return this.displayEvents.filter((ev) => {
      if (this.eventFilter === "FREE" && !ev.isFreeEvent) return false;
      if (this.eventFilter === "PAID" && ev.isFreeEvent) return false;
      if (this.eventFilter === "OPEN" && ev.isFull) return false;

      if (!q) return true;
      return (
        (ev.Name || "").toLowerCase().includes(q) ||
        (ev.Family || "").toLowerCase().includes(q) ||
        (ev.Description || "").toLowerCase().includes(q)
      );
    });
  }

  get filteredCountLabel() {
    const count = this.filteredEvents.length;
    return `${count} ${count === 1 ? "event" : "events"}`;
  }

  get hasFilteredEvents() {
    return (
      !this.isLoadingEvents &&
      !this.eventError &&
      this.filteredEvents.length > 0
    );
  }

  get showEmptyEvents() {
    return (
      !this.isLoadingEvents &&
      !this.eventError &&
      this.filteredEvents.length === 0
    );
  }

  // ── Input & Filter handlers ───────────────────────────────────────────────

  handleInput(event) {
    const field = event.target.dataset.field;
    const guestIndexRaw = event.target.dataset.guestIndex;
    const value = event.target.value;

    if (guestIndexRaw !== undefined) {
      const idx = Number(guestIndexRaw);
      this.additionalAttendees = this.additionalAttendees.map((guest, i) => {
        return i === idx ? { ...guest, [field]: value } : guest;
      });
    } else {
      this.form = { ...this.form, [field]: value };
    }

    this.message = "";
    this.showNoEventWarning = false;
    this.pendingOrderContext = null;
    event.target.setCustomValidity("");
    event.target.reportValidity();
  }

  decreaseSeats() {
    if (this.seatCount > 1) {
      this.seatCount -= 1;
      this.syncAdditionalAttendees();
    }
  }

  increaseSeats() {
    if (this.seatCount < this.maxSelectableSeats) {
      this.seatCount += 1;
      this.syncAdditionalAttendees();
    }
  }

  syncAdditionalAttendees() {
    const needed = Math.max(0, this.effectiveSeatCount - 1);
    const next = [];
    for (let i = 0; i < needed; i++) {
      const existing = this.additionalAttendees[i] || {};
      next.push({
        key: `guest-${i + 2}`,
        index: i,
        label: `Attendee ${i + 2}`,
        firstName: existing.firstName || "",
        lastName: existing.lastName || "",
        email: existing.email || ""
      });
    }
    this.additionalAttendees = next;
  }

  handleSearchInput(event) {
    this.eventSearchTerm = event.detail.value;
  }

  handleFilterClick(event) {
    this.eventFilter = event.currentTarget.dataset.filter;
  }

  // ── Step validation ───────────────────────────────────────────────────────

  validateCurrentStep() {
    const inputs = [...this.template.querySelectorAll("lightning-input")];
    let valid = true;

    inputs.forEach((input) => {
      if (!input.dataset.field) return;
      input.setCustomValidity("");

      const val =
        typeof input.value === "string"
          ? input.value.trim()
          : String(input.value ?? "").trim();

      if (input.required && !val) {
        input.setCustomValidity("Please complete this field.");
      }

      if (input.dataset.field === "email" && val) {
        const emailRe = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;
        if (!emailRe.test(val)) {
          input.setCustomValidity("Please enter a valid email address.");
        }
      }

      input.reportValidity();
      if (!input.checkValidity()) valid = false;
    });

    const combos = [...this.template.querySelectorAll("lightning-combobox")];
    combos.forEach((combo) => {
      combo.setCustomValidity("");
      if (combo.required && !combo.value) {
        combo.setCustomValidity("Please make a selection.");
      }
      combo.reportValidity();
      if (!combo.checkValidity()) valid = false;
    });

    return valid;
  }

  // ── Navigation ────────────────────────────────────────────────────────────

  async handleNext() {
    if (this.isSubmitting || this.isCheckingDuplicate) return;

    this.message = "";
    this.checkoutUrl = "";
    this.showNoEventWarning = false;

    if (this.step === 1) {
      if (!this.form.eventId) {
        this.showNoEventWarning = true;
        return;
      }
      this.syncAdditionalAttendees();
      this.step = 2;
      return;
    }

    if (this.step === 2) {
      if (!this.validateCurrentStep()) return;

      this.repeatBookingWarning = "";
      this.isCheckingDuplicate = true;
      try {
        const regIds = await getRegisteredEventIds({
          email: this.form.email.trim().toLowerCase()
        });
        this.registeredEventIds = regIds || [];
        const existingCount = this.registeredEventIds.filter(
          (id) => id === this.form.eventId
        ).length;
        const primaryEmail = this.form.email.trim().toLowerCase();
        const buyerSeatsInGroup =
          1 +
          this.additionalAttendees.filter(
            (g) => (g.email || "").trim().toLowerCase() === primaryEmail
          ).length;

        if (existingCount + buyerSeatsInGroup > this.maxPerEmail) {
          const evName = this.selectedEvent?.Name || "this event";
          this.message = `This email has reached the maximum of ${this.maxPerEmail} bookings for ${evName}.`;
          this.messageType = "warning";
          return;
        }
        if (existingCount > 0) {
          this.repeatBookingWarning = `You already hold ${existingCount} active booking${existingCount === 1 ? "" : "s"} for this event on ${primaryEmail}. Submitting will add another reservation.`;
        }
      } catch {
        this.registeredEventIds = [];
      } finally {
        this.isCheckingDuplicate = false;
      }

      this.step = 3;
    }
  }

  handleBack() {
    if (this.isSubmitting) return;
    this.message = "";
    this.checkoutUrl = "";
    this.showNoEventWarning = false;
    if (this.step > 1) this.step -= 1;
    this.pendingOrderContext = null;
  }

  // ── Event selection ───────────────────────────────────────────────────────

  handleEventSelect(event) {
    const eventId = event.currentTarget.dataset.id;
    const selected = this.events.find((item) => item.Id === eventId);

    if (this.isSubmitting || this.isLoadingEvents || !selected) return;
    const registeredCount = this.registeredEventIds.filter(
      (id) => id === eventId
    ).length;
    if (registeredCount >= this.maxPerEmail) return;

    if (this.form.eventId !== eventId) {
      this.seatCount = 1;
      this.additionalAttendees = [];
      this.repeatBookingWarning = "";
      this.pendingOrderContext = null;
    }
    this.form = { ...this.form, eventId };
    this.message = "";
    this.showNoEventWarning = false;
    this.pendingOrderContext = null;
  }

  // ── Submit ────────────────────────────────────────────────────────────────

  async handleSubmit() {
    if (!this.form.eventId) {
      this.showNoEventWarning = true;
      return;
    }

    if (!this.validateCurrentStep()) return;

    if (this.pendingOrderContext?.options) {
      this.message = "";
      this.isSubmitting = true;
      this.launchCheckoutOverlay(this.pendingOrderContext.options);
      return;
    }

    if (this.showRecaptcha && !this.captchaToken) {
      this.showCaptchaModal = true;
      this.syncOverlayState();
      return;
    }

    if (this.isSubmitting) return;

    this.isSubmitting = true;
    this.message = "";
    this.checkoutUrl = "";
    this.resultStatus = "";
    this.submittedRequestType = "";
    this.submittedIsPaidEvent = false;
    this.successEventName = "";
    this.successEventDate = "";
    this.successEventStartIso = "";
    this.successEventDescription = "";
    this.successBookingRef = "";
    this.successGroupAttendees = [];
    this.showNoEventWarning = false;
    this.showCaptchaModal = false;
    this.syncOverlayState();

    this.activeGroupKey = `CM-${Date.now()}-${Math.floor(Math.random() * 100000)}`;

    try {
      const data = {};
      Object.keys(this.form).forEach((key) => {
        data[key] = String(this.form[key] ?? "").trim();
      });
      data.email = data.email.toLowerCase();
      data.groupKey = this.activeGroupKey;
      data.seatCount = String(this.effectiveSeatCount);
      data.directCheckout = true;
      if (this.additionalAttendees.length > 0) {
        data.additionalAttendees = this.additionalAttendees.map((g) => ({
          firstName: (g.firstName || "").trim(),
          lastName: (g.lastName || "").trim(),
          email: (g.email || "").trim().toLowerCase()
        }));
      }
      if (this.captchaToken) {
        data.captchaToken = this.captchaToken;
      }

      const selectedEv = this.events.find((e) => e.Id === data.eventId);
      const hasAvailableSeats = Boolean(
        selectedEv && Number(selectedEv.Remaining_Seats__c ?? 0) > 0
      );
      const isPaidEvent = Boolean(
        selectedEv && Number(selectedEv.Ticket_Price__c ?? 0) > 0
      );
      const isVip = this.isVIPRequest;
      const isWaitlist = this.isWaitlistRequest;
      this.submittedRequestType = isVip ? "VIP" : isWaitlist ? "WAITLIST" : "";
      this.submittedIsPaidEvent = isPaidEvent;
      this.successEventName = selectedEv?.Name || "";
      this.successEventStartIso = selectedEv?.Start_DateTime__c || "";
      this.successEventDescription = selectedEv?.Description || "";
      if (selectedEv?.Start_DateTime__c) {
        try {
          this.successEventDate =
            new Intl.DateTimeFormat("en-IN", {
              timeZone: "Asia/Kolkata",
              dateStyle: "medium",
              timeStyle: "short"
            }).format(new Date(selectedEv.Start_DateTime__c)) + " IST";
        } catch {
          this.successEventDate = "";
        }
      }

      const result = await registerCandidate({ data });

      let paymentResponse = null;
      try {
        paymentResponse = JSON.parse(result);
      } catch {
        // Non-JSON string status
      }

      if (paymentResponse && paymentResponse.status === "PAYMENT_REQUIRED") {
        this.isPreparingCheckout = true;
        this.checkoutUrl = paymentResponse.paymentUrl || "";
        if (this.checkoutUrl) {
          window.location.assign(this.checkoutUrl);
          return;
        }
        await this.pollForPaymentLink(
          data.email,
          data.eventId,
          this.activeGroupKey
        );
        return;
      }

      if (
        paymentResponse &&
        paymentResponse.status === "CHECKOUT_READY" &&
        paymentResponse.leadId &&
        paymentResponse.checkoutToken
      ) {
        this.captchaToken = "";
        this.isPreparingCheckout = true;
        const resolvedGroupKey =
          paymentResponse.groupKey || this.activeGroupKey;
        try {
          const orderRes = await createCheckoutOrder({
            leadId: paymentResponse.leadId,
            groupKey: resolvedGroupKey,
            checkoutToken: paymentResponse.checkoutToken
          });
          if (
            this.openModalFromOrderResponse(
              paymentResponse.leadId,
              resolvedGroupKey,
              paymentResponse.checkoutToken,
              orderRes,
              data.email
            )
          ) {
            return;
          }
        } catch (orderErr) {
          console.error(
            "Direct Razorpay order creation failed, falling back to link poll:",
            orderErr
          );
        }
        await this.pollForPaymentLink(
          data.email,
          data.eventId,
          resolvedGroupKey
        );
        return;
      }

      this.resultStatus = result;

      switch (result) {
        case "REQUEST_RECEIVED":
          if (isPaidEvent && hasAvailableSeats) {
            this.isPreparingCheckout = true;
            await this.pollForPaymentLink(
              data.email,
              data.eventId,
              this.activeGroupKey
            );
          } else {
            this.isComplete = true;
          }
          break;

        case "Confirmed":
        case "Pending Approval":
        case "WAITLIST_ADDED":
          this.isComplete = true;
          break;

        case "Rejected":
          this.message =
            "This event is now full. Please select a different event.";
          this.messageType = "error";
          this.form = { ...this.form, eventId: "" };
          this.step = 1;
          break;

        case "ALREADY_REGISTERED":
          this.message =
            "You already have an active registration for this event.";
          this.messageType = "warning";
          break;

        case "CAPTCHA_FAILED":
          this.message =
            "CAPTCHA verification failed. Please complete the security check and try again.";
          this.messageType = "error";
          this.resetCaptcha();
          break;

        default:
          this.message =
            "An unexpected error occurred. Please contact the CloudMeet team.";
          this.messageType = "error";
      }
    } catch (error) {
      this.message = this.isGuestUser
        ? "Registration could not be processed. Please try again or contact the CloudMeet team."
        : error?.body?.message ||
          "Registration could not be processed. Please try again.";
      this.messageType = "error";
    } finally {
      try {
        if (this.wiredEventsResult) await refreshApex(this.wiredEventsResult);
      } catch {
        // refresh failure doesn't invalidate result
      } finally {
        if (
          !this.pollingPaymentStatus &&
          !this.isPreparingCheckout &&
          !this.showCheckoutOverlay
        ) {
          this.isSubmitting = false;
        }
      }
    }
  }

  // ── Payment link polling ──────────────────────────────────────────────────

  async pollForPaymentLink(
    email,
    eventId,
    groupKey = "",
    attemptCount = 0,
    sessionId = this._pollSessionId
  ) {
    if (sessionId !== this._pollSessionId) return;
    const maxAttempts = 14;
    this.isPreparingCheckout = true;

    try {
      const response = await getPendingPaymentByGroup({
        email,
        eventId,
        groupKey
      });
      if (sessionId !== this._pollSessionId) return;

      if (response.status === "PAYMENT_REQUIRED" && response.paymentUrl) {
        this.checkoutUrl = response.paymentUrl;
        window.location.assign(response.paymentUrl);
      } else if (response.status === "FAILED") {
        this.isPreparingCheckout = false;
        this.message =
          response.message ||
          "Payment checkout could not be initialized right now. Please try again shortly.";
        this.messageType = "error";
        this.isSubmitting = false;
      } else if (
        response.status === "PENDING_CREATION" &&
        attemptCount < maxAttempts
      ) {
        const delay = this.getPollDelayMs(attemptCount);
        await new Promise((resolve) => {
          // eslint-disable-next-line @lwc/lwc/no-async-operation
          this._pollTimerId = setTimeout(resolve, delay);
        });
        if (sessionId !== this._pollSessionId) return;
        await this.pollForPaymentLink(
          email,
          eventId,
          groupKey,
          attemptCount + 1,
          sessionId
        );
      } else if (response.status === "ERROR" || attemptCount >= maxAttempts) {
        this.isPreparingCheckout = false;
        this.message =
          "Payment link creation is taking longer than expected. Please check your email.";
        this.messageType = "warning";
        this.resultStatus = "REQUEST_RECEIVED";
        this.isComplete = true;
        this.isSubmitting = false;
      } else {
        this.isPreparingCheckout = false;
        this.resultStatus = "REQUEST_RECEIVED";
        this.isComplete = true;
        this.isSubmitting = false;
      }
    } catch (error) {
      if (sessionId !== this._pollSessionId) return;
      console.error("Payment link polling error:", error);
      this.isPreparingCheckout = false;
      this.message =
        "Unable to create payment link. Please check your email for payment instructions.";
      this.messageType = "warning";
      this.resultStatus = "REQUEST_RECEIVED";
      this.isComplete = true;
      this.isSubmitting = false;
    }
  }

  // ── Success screen getters ────────────────────────────────────────────────

  get resultTitle() {
    if (this.resultStatus === "REQUEST_RECEIVED") {
      if (this.submittedRequestType === "VIP") return "VIP Request Submitted!";
      if (this.submittedRequestType === "WAITLIST")
        return "Added to Future Event List!";
      return "Registration Received!";
    }
    if (this.resultStatus === "Confirmed") return "Registration Confirmed!";
    if (this.resultStatus === "WAITLIST_ADDED")
      return "Added to Future Event List!";
    return "VIP Request Submitted!";
  }

  get resultDescription() {
    if (this.resultStatus === "REQUEST_RECEIVED") {
      if (this.submittedRequestType === "VIP") {
        return this.submittedIsPaidEvent
          ? "Your VIP request is pending organiser approval. Once approved, you will receive an email with your payment link to confirm your seat."
          : "Your VIP request is pending organiser approval. We will notify you of the decision by email.";
      }
      if (this.submittedRequestType === "WAITLIST") {
        return "This event is currently full. We've saved your details and will contact you when new events open.";
      }
      return "Your registration has been received! Check your email for your confirmation and CloudMeet QR Entry Pass.";
    }
    if (this.resultStatus === "Confirmed") {
      return "Your seat has been reserved. Your confirmation and CloudMeet QR Entry Pass have been sent to your email.";
    }
    if (this.resultStatus === "WAITLIST_ADDED") {
      return "This event is currently full. We've saved your details and will contact you when new events open.";
    }
    return "Your VIP request is pending organiser approval. We will notify you of the decision by email.";
  }

  get resultIcon() {
    if (
      this.resultStatus === "Confirmed" ||
      this.resultStatus === "WAITLIST_ADDED" ||
      (this.resultStatus === "REQUEST_RECEIVED" &&
        this.submittedRequestType === "WAITLIST")
    ) {
      return "utility:success";
    }
    return "utility:clock";
  }

  // ── Reset ─────────────────────────────────────────────────────────────────

  async resetForm() {
    this.clearPaymentTimers();
    this.showCheckoutOverlay = false;
    this.checkoutFrameReady = false;
    this.syncOverlayState();
    this.pendingOrderContext = null;
    this.mode = "register";
    this.form = { ...this.form, eventId: "" };
    this.seatCount = 1;
    this.additionalAttendees = [];
    this.activeGroupKey = "";
    this.repeatBookingWarning = "";
    this.step = 1;
    this.isComplete = false;
    this.isPreparingCheckout = false;
    this.isVerifyingPayment = false;
    this.paymentCallbackStatus = "";
    this.activePaymentLinkId = "";
    this.pollCount = 0;
    this.resultStatus = "";
    this.submittedRequestType = "";
    this.submittedIsPaidEvent = false;
    this.message = "";
    this.messageType = "error";
    this.checkoutUrl = "";
    this.successEventName = "";
    this.successEventDate = "";
    this.successEventStartIso = "";
    this.successEventDescription = "";
    this.successBookingRef = "";
    this.successGroupAttendees = [];
    this.eventSearchTerm = "";
    this.eventFilter = "ALL";
    this.showNoEventWarning = false;
    this.resetCaptcha();

    this.isLoadingEvents = true;
    try {
      if (this.wiredEventsResult) {
        await refreshApex(this.wiredEventsResult);
      }
    } catch (err) {
      this.eventError = err;
    } finally {
      this.isLoadingEvents = false;
    }

    if (this.form.email) {
      try {
        const regIds = await getRegisteredEventIds({
          email: this.form.email.trim().toLowerCase()
        });
        this.registeredEventIds = regIds || [];
      } catch {
        this.registeredEventIds = [];
      }
    }
  }
}
