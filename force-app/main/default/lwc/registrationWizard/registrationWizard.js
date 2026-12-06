
import { LightningElement, wire, track } from 'lwc';

import getOpenEvents           from '@salesforce/apex/PublicRegistrationService.getOpenEvents';
import registerCandidate       from '@salesforce/apex/EventController.registerCandidate';
import getRegisteredEventIds   from '@salesforce/apex/PublicRegistrationService.getRegisteredEventIds';
import getPendingPaymentByEmail from '@salesforce/apex/PublicRegistrationService.getPendingPaymentByEmail';
import getPaymentStatus        from '@salesforce/apex/EventController.getPaymentStatus';
import { refreshApex }         from '@salesforce/apex';
import isGuest                 from '@salesforce/user/isGuest';


// ─── DROPDOWN OPTIONS ────────────────────────────────────────────────────────

const JOB_TITLE_OPTIONS = [
    { label: 'Student',                   value: 'Student' },
    { label: 'Software Developer / Engineer', value: 'Software Developer' },
    { label: 'Data Scientist / Analyst',  value: 'Data Scientist' },
    { label: 'Product Manager',           value: 'Product Manager' },
    { label: 'UX / UI Designer',          value: 'UX Designer' },
    { label: 'DevOps / Cloud Engineer',   value: 'DevOps Engineer' },
    { label: 'Business Analyst',          value: 'Business Analyst' },
    { label: 'Consultant',                value: 'Consultant' },
    { label: 'Architect',                 value: 'Architect' },
    { label: 'Manager / Team Lead',       value: 'Manager' },
    { label: 'Entrepreneur / Founder',    value: 'Entrepreneur' },
    { label: 'Educator / Researcher',     value: 'Educator' },
    { label: 'Other',                     value: 'Other' },
];

const QUALIFICATION_OPTIONS = [
    { label: 'High School / 12th',        value: 'High School' },
    { label: 'Diploma',                   value: 'Diploma' },
    { label: "Bachelor's (B.E. / B.Tech / B.Sc / BCA / BBA)", value: "Bachelor's" },
    { label: "Master's (M.E. / M.Tech / M.Sc / MCA / MBA)",   value: "Master's" },
    { label: 'Ph.D. / Doctorate',         value: 'PhD' },
    { label: 'Professional Certification', value: 'Certification' },
    { label: 'Other',                     value: 'Other' },
];

const EXPERIENCE_OPTIONS = [
    { label: 'Less than 1 year',   value: '0' },
    { label: '1 – 3 years',        value: '2' },
    { label: '3 – 5 years',        value: '4' },
    { label: '5 – 10 years',       value: '7' },
    { label: 'More than 10 years', value: '11' },
];


// ─── INITIAL STATE ───────────────────────────────────────────────────────────

const INITIAL_FORM = {
    firstName:         '',
    lastName:          '',
    email:             '',
    phone:             '',           // optional
    jobTitle:          '',
    qualification:     '',
    company:           '',           // optional
    yearsOfExperience: '',
    eventId:           '',
};


// ─── COMPONENT ───────────────────────────────────────────────────────────────

export default class RegistrationWizard extends LightningElement {

    // ── State ─────────────────────────────────────────────────────────────────

    step = 1;

    @track form = { ...INITIAL_FORM };

    events            = [];
    wiredEventsResult = null;
    eventError        = null;
    isLoadingEvents   = true;
    isSubmitting      = false;
    isComplete        = false;
    resultStatus      = '';
    submittedRequestType = '';
    submittedIsPaidEvent = false;
    message           = '';
    messageType       = 'error';
    showNoEventWarning = false;
    showCaptchaWarning = false;
    captchaToken = '';
    recaptchaIframeUrl = '/eventsvforcesite/apex/RecaptchaWidget';
    registeredEventIds = [];   // Event IDs this email is already registered for
    pollingPaymentStatus = false;
    pollCount = 0;
    maxPollCount = 15; // Poll for up to 30 seconds (15 * 2 seconds)


    // ── Dropdown option lists ──────────────────────────────────────────────────

    get jobTitleOptions()      { return JOB_TITLE_OPTIONS; }
    get qualificationOptions() { return QUALIFICATION_OPTIONS; }
    get experienceOptions()    { return EXPERIENCE_OPTIONS; }


    // ── Lifecycle hooks ───────────────────────────────────────────────────────

    connectedCallback() {
        this._boundCaptchaHandler = this.handleCaptchaMessage.bind(this);
        window.addEventListener('message', this._boundCaptchaHandler);

        // Check if returning from payment gateway
        const params = new URLSearchParams(window.location.search);
        const razorpayLinkId = params.get('razorpay_payment_link_id');
        const razorpayLinkStatus = params.get('razorpay_payment_link_status');
        
        if (razorpayLinkId) {
            this.checkPaymentStatus(razorpayLinkId);
            
            // Clean URL
            const cleanUrl = window.location.origin + window.location.pathname;
            window.history.replaceState({}, document.title, cleanUrl);
        }
    }

    disconnectedCallback() {
        if (this._boundCaptchaHandler) {
            window.removeEventListener('message', this._boundCaptchaHandler);
        }
    }

    get showRecaptcha() {
        return this.isGuestUser;
    }

    handleCaptchaMessage(event) {
        if (event.origin !== window.location.origin) return;
        const payload = event.data;
        if (!payload || payload.source !== 'recaptcha-widget') return;

        if (payload.type === 'CAPTCHA_SUCCESS') {
            this.captchaToken = payload.token || '';
            this.showCaptchaWarning = false;
        } else if (payload.type === 'CAPTCHA_EXPIRED' || payload.type === 'CAPTCHA_ERROR') {
            this.captchaToken = '';
        }
    }

    resetCaptcha() {
        this.captchaToken = '';
        this.showCaptchaWarning = false;
        const iframe = this.template.querySelector('iframe.recaptcha-frame');
        if (iframe && iframe.contentWindow) {
            iframe.contentWindow.postMessage({ type: 'RESET_CAPTCHA' }, window.location.origin);
        }
    }


    // ── Payment status polling ────────────────────────────────────────────────

    async checkPaymentStatus(paymentLinkId) {
        this.pollingPaymentStatus = true;
        this.message = 'Verifying payment...';
        this.messageType = 'info';

        try {
            const response = await getPaymentStatus({ paymentLinkId });

            if (response.status === 'CONFIRMED') {
                this.resultStatus = 'Confirmed';
                this.isComplete = true;
                this.message = '';
            } else if (response.status === 'REFUNDED') {
                this.resultStatus = 'WAITLIST_ADDED';
                this.message = response.message || 'Event sold out - Refund has been initiated';
                this.messageType = 'warning';
                this.isComplete = true;
            } else if (response.status === 'PENDING' && this.pollCount < this.maxPollCount) {
                // Continue polling
                this.pollCount++;
                setTimeout(() => {
                    this.checkPaymentStatus(paymentLinkId);
                }, 2000); // Poll every 2 seconds
            } else if (response.status === 'EXPIRED') {
                this.message = 'Payment link has expired. Please register again.';
                this.messageType = 'error';
            } else if (response.status === 'FAILED') {
                this.message = 'Payment failed. Please try again.';
                this.messageType = 'error';
            } else {
                this.message = response.message || 'Payment verification in progress. Please check your email.';
                this.messageType = 'info';
                this.resultStatus = 'REQUEST_RECEIVED';
                this.isComplete = true;
            }
        } catch (error) {
            console.error('Payment status check error:', error);
            this.message = 'Unable to verify payment status. Please check your email or contact support.';
            this.messageType = 'warning';
            this.resultStatus = 'REQUEST_RECEIVED';
            this.isComplete = true;
        } finally {
            this.pollingPaymentStatus = false;
        }
    }


    // ── Wire: Upcoming Events ─────────────────────────────────────────────────

    @wire(getOpenEvents)
    wiredEvents(result) {
        this.wiredEventsResult = result;
        const { data, error } = result;
        if (data) {
            this.events         = data;
            this.eventError     = null;
            this.isLoadingEvents = false;
        } else if (error) {
            this.events         = [];
            this.eventError     = error;
            this.isLoadingEvents = false;
        }
    }


    // ── Computed getters ──────────────────────────────────────────────────────

    get isGuestUser()  { return isGuest; }
    get showForm()     { return !this.isComplete; }
    get currentStep()  { return String(this.step); }
    get isStepOne()    { return this.showForm && this.step === 1; }
    get isStepTwo()    { return this.showForm && this.step === 2; }
    get isStepThree()  { return this.showForm && this.step === 3; }
    get showEvents()   { return this.isStepThree; }
    get disableBack()  { return this.step === 1 || this.isSubmitting; }
    get hasEvents()    { return this.events.length > 0; }

    get showEmptyEvents() {
        return !this.isLoadingEvents && !this.eventError && !this.hasEvents;
    }

    get selectedEvent() {
        return this.events.find(e => e.Id === this.form.eventId);
    }

    get isVIPRequest() {
        const ev = this.selectedEvent;
        return Boolean(
            ev &&
            Number(ev.Remaining_Seats__c) <= 0 &&
            ev.Allow_Special_Requests__c
        );
    }

    get isWaitlistRequest() {
        const ev = this.selectedEvent;
        return Boolean(
            ev &&
            Number(ev.Remaining_Seats__c) <= 0 &&
            !ev.Allow_Special_Requests__c
        );
    }

    get disableSubmit() {
        return this.isSubmitting || this.isLoadingEvents;
    }

    get submitLabel() {
        if (this.isSubmitting)      return 'Processing…';
        if (this.isVIPRequest)      return 'Submit VIP Request';
        if (this.isWaitlistRequest) return 'Join Future Event List';
        return 'Confirm Registration';
    }

    get messageClass() {
        return `message ${this.messageType}`;
    }


    // ── Event cards ───────────────────────────────────────────────────────────

    get displayEvents() {
        return this.events.map(event => {
            const seats            = Number(event.Remaining_Seats__c ?? 0);
            const isFull           = seats <= 0;
            const specialAllowed   = event.Allow_Special_Requests__c;
            const unavailable      = isFull && !specialAllowed;
            const alreadyRegistered = this.registeredEventIds.includes(event.Id);
            const selected         = this.form.eventId === event.Id;
            
            // Price display
            const ticketPrice = event.Ticket_Price__c;
            const isFreeEvent = !ticketPrice || ticketPrice === 0;
            const priceLabel = isFreeEvent ? 'Free' : `₹${ticketPrice.toLocaleString('en-IN')}`;

            let statusLabel, statusClass;

            if (alreadyRegistered) {
                statusLabel = 'Already Registered';
                statusClass = 'status registered';
            } else if (!isFull) {
                statusLabel = `${seats} ${seats === 1 ? 'seat' : 'seats'} available`;
                statusClass = 'status available';
            } else if (specialAllowed) {
                statusLabel = 'VIP Request Available';
                statusClass = 'status vip';
            } else {
                statusLabel = 'Full — Join Waitlist';
                statusClass = 'status full';
            }

            let cardClass = 'event-card';
            if (selected)          cardClass += ' selected';
            if (unavailable)       cardClass += ' unavailable';
            if (alreadyRegistered) cardClass += ' registered';

            return {
                ...event,
                selected,
                alreadyRegistered,
                statusLabel,
                statusClass,
                cardClass,
                priceLabel,
                isFreeEvent,
                disabled: alreadyRegistered || this.isSubmitting,
            };
        });
    }


    // ── Input handler ─────────────────────────────────────────────────────────

    handleInput(event) {
        const field = event.target.dataset.field;
        const value = event.target.value;
        this.form = { ...this.form, [field]: value };
        this.message = '';
        this.showNoEventWarning = false;
        // Clear inline validation as the user corrects the field
        event.target.setCustomValidity('');
        event.target.reportValidity();
    }


    // ── Step validation ───────────────────────────────────────────────────────

    validateCurrentStep() {

        // Validate lightning-input elements
        const inputs = [
            ...this.template.querySelectorAll('lightning-input')
        ];

        let valid = true;

        inputs.forEach(input => {
            input.setCustomValidity('');

            const val = typeof input.value === 'string'
                ? input.value.trim()
                : String(input.value ?? '').trim();

            const isRequired = input.required;

            // Required fields must not be empty
            if (isRequired && !val) {
                input.setCustomValidity('Please complete this field.');
            }

            // Extra: basic email format check
            if (input.dataset.field === 'email' && val) {
                const emailRe = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;
                if (!emailRe.test(val)) {
                    input.setCustomValidity('Please enter a valid email address.');
                }
            }

            input.reportValidity();
            if (!input.checkValidity()) valid = false;
        });


        // Validate lightning-combobox elements
        const combos = [
            ...this.template.querySelectorAll('lightning-combobox')
        ];

        combos.forEach(combo => {
            combo.setCustomValidity('');
            if (combo.required && !combo.value) {
                combo.setCustomValidity('Please make a selection.');
            }
            combo.reportValidity();
            if (!combo.checkValidity()) valid = false;
        });

        return valid;
    }


    // ── Navigation ────────────────────────────────────────────────────────────

    async handleNext() {
        if (this.isSubmitting || !this.validateCurrentStep()) return;

        this.message = '';
        this.showNoEventWarning = false;

        if (this.step < 3) {
            this.step += 1;

            if (this.step === 3) {
                // 1. Refresh event list — this controls the event display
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

                // 2. Check which events this email is already registered for.
                //    Runs independently — a failure here just means no blocking
                //    (backend still prevents duplicates).
                try {
                    const regIds = await getRegisteredEventIds({
                        email: this.form.email.trim().toLowerCase()
                    });
                    this.registeredEventIds = regIds || [];
                } catch (_) {
                    this.registeredEventIds = [];
                }
            }
        }
    }

    handleBack() {
        if (this.isSubmitting) return;
        this.message = '';
        this.showNoEventWarning = false;
        if (this.step > 1) this.step -= 1;
    }


    // ── Event selection ───────────────────────────────────────────────────────

    handleEventSelect(event) {
        const eventId  = event.currentTarget.dataset.id;
        const selected = this.events.find(item => item.Id === eventId);

        if (this.isSubmitting || this.isLoadingEvents || !selected) return;

        // Block events already registered for
        if (this.registeredEventIds.includes(eventId)) return;

        this.form = { ...this.form, eventId };
        this.message = '';
        this.showNoEventWarning = false;
    }


    // ── Submit ────────────────────────────────────────────────────────────────

    async handleSubmit() {

        // Guard: must have selected an event
        if (!this.form.eventId) {
            this.showNoEventWarning = true;
            return;
        }

        // Guard: Guest users must complete reCAPTCHA
        if (this.showRecaptcha && !this.captchaToken) {
            this.showCaptchaWarning = true;
            return;
        }

        if (this.isSubmitting) return;

        this.isSubmitting = true;
        this.message = '';
        this.resultStatus = '';
        this.submittedRequestType = '';
        this.submittedIsPaidEvent = false;
        this.showNoEventWarning = false;
        this.showCaptchaWarning = false;

        try {
            const data = {};
            Object.keys(this.form).forEach(key => {
                data[key] = String(this.form[key] ?? '').trim();
            });
            data.email = data.email.toLowerCase();
            if (this.captchaToken) {
                data.captchaToken = this.captchaToken;
            }

            const selectedEv = this.events.find(e => e.Id === data.eventId);
            const hasAvailableSeats = Boolean(selectedEv && Number(selectedEv.Remaining_Seats__c ?? 0) > 0);
            const isPaidEvent = Boolean(selectedEv && Number(selectedEv.Ticket_Price__c ?? 0) > 0);
            const isVip = this.isVIPRequest;
            const isWaitlist = this.isWaitlistRequest;
            this.submittedRequestType = isVip ? 'VIP' : (isWaitlist ? 'WAITLIST' : '');
            this.submittedIsPaidEvent = isPaidEvent;

            const result = await registerCandidate({ data });

            // Check if result is a JSON response (payment required)
            let paymentResponse = null;
            try {
                paymentResponse = JSON.parse(result);
            } catch (e) {
                // Not JSON, handle as normal string response
            }

            if (paymentResponse && paymentResponse.status === 'PAYMENT_REQUIRED') {
                // Start polling for payment link creation
                this.message = 'Creating payment link...';
                this.messageType = 'info';
                await this.pollForPaymentLink(data.email, data.eventId);
                return;
            }

            this.resultStatus = result;

            switch (result) {
                case 'REQUEST_RECEIVED':
                    // Only poll for a payment link when seats are available on a paid event.
                    // VIP requests pay after organiser approval; waitlist requests do not pay now.
                    if (isPaidEvent && hasAvailableSeats) {
                        this.message = 'Processing payment link...';
                        this.messageType = 'info';
                        await this.pollForPaymentLink(data.email, data.eventId);
                    } else {
                        this.isComplete = true;
                    }
                    break;

                case 'Confirmed':
                case 'Pending Approval':
                case 'WAITLIST_ADDED':
                    this.isComplete = true;
                    break;

                case 'Rejected':
                    this.message     = 'This event is now full. Please select a different event.';
                    this.messageType = 'error';
                    this.form        = { ...this.form, eventId: '' };
                    break;

                case 'ALREADY_REGISTERED':
                    this.message     = 'You already have an active registration for this event.';
                    this.messageType = 'warning';
                    break;

                case 'CAPTCHA_FAILED':
                    this.message     = 'CAPTCHA verification failed. Please complete the "I\'m not a robot" check and try again.';
                    this.messageType = 'error';
                    this.resetCaptcha();
                    break;

                default:
                    this.message     = 'An unexpected error occurred. Please contact the event administrator.';
                    this.messageType = 'error';
            }

        } catch (error) {
            this.message = this.isGuestUser
                ? 'Registration could not be processed. Please try again or contact the event organizer.'
                : (error?.body?.message || 'Registration could not be processed. Please try again.');
            this.messageType = 'error';

        } finally {
            try {
                if (this.wiredEventsResult) await refreshApex(this.wiredEventsResult);
            } catch (_) {
                // refresh failure doesn't invalidate the registration result
            } finally {
                if (!this.pollingPaymentStatus) {
                    this.isSubmitting = false;
                }
            }
        }
    }


    // ── Payment link polling ──────────────────────────────────────────────────

    async pollForPaymentLink(email, eventId, attemptCount = 0) {
        const maxAttempts = 10; // Poll for up to 20 seconds (10 * 2 seconds)

        try {
            const response = await getPendingPaymentByEmail({ email, eventId });

            if (response.status === 'PAYMENT_REQUIRED' && response.paymentUrl) {
                // Redirect to payment page
                window.location.href = response.paymentUrl;
            } else if (response.status === 'PENDING_CREATION' && attemptCount < maxAttempts) {
                // Continue polling
                await new Promise(resolve => setTimeout(resolve, 2000));
                await this.pollForPaymentLink(email, eventId, attemptCount + 1);
            } else if (response.status === 'ERROR' || attemptCount >= maxAttempts) {
                this.message = 'Payment link creation is taking longer than expected. Please check your email.';
                this.messageType = 'warning';
                this.resultStatus = 'REQUEST_RECEIVED';
                this.isComplete = true;
                this.isSubmitting = false;
            } else {
                this.resultStatus = 'REQUEST_RECEIVED';
                this.isComplete = true;
                this.isSubmitting = false;
            }
        } catch (error) {
            console.error('Payment link polling error:', error);
            this.message = 'Unable to create payment link. Please check your email for payment instructions.';
            this.messageType = 'warning';
            this.resultStatus = 'REQUEST_RECEIVED';
            this.isComplete = true;
            this.isSubmitting = false;
        }
    }


    // ── Success screen getters ────────────────────────────────────────────────

    get resultTitle() {
        if (this.resultStatus === 'REQUEST_RECEIVED') {
            if (this.submittedRequestType === 'VIP')      return 'VIP Request Submitted!';
            if (this.submittedRequestType === 'WAITLIST') return 'Added to Future Event List!';
            return 'Request Received!';
        }
        if (this.resultStatus === 'Confirmed')        return 'Registration Confirmed!';
        if (this.resultStatus === 'WAITLIST_ADDED')   return 'Added to Future Event List!';
        return 'VIP Request Submitted!';
    }

    get resultDescription() {
        if (this.resultStatus === 'REQUEST_RECEIVED') {
            if (this.submittedRequestType === 'VIP') {
                return this.submittedIsPaidEvent
                    ? 'Your VIP request is pending organiser approval. Once approved, you will receive an email with your payment link to confirm your seat.'
                    : 'Your VIP request is pending organiser approval. We will notify you of the decision by email.';
            }
            if (this.submittedRequestType === 'WAITLIST') {
                return 'This event is currently full. We\'ve saved your details and will contact you when new events open.';
            }
            return 'Thank you for your interest. If your seat is confirmed you will receive an email, ' +
                   'or our team will keep your details on file for upcoming events.';
        }
        if (this.resultStatus === 'Confirmed') {
            return 'Your seat has been reserved. A confirmation has been sent to your email.';
        }
        if (this.resultStatus === 'WAITLIST_ADDED') {
            return 'This event is currently full. We\'ve saved your details and will contact you when new events open.';
        }
        return 'Your VIP request is pending organiser approval. We will notify you of the decision by email.';
    }

    get resultIcon() {
        if (
            this.resultStatus === 'Confirmed' ||
            this.resultStatus === 'WAITLIST_ADDED' ||
            (this.resultStatus === 'REQUEST_RECEIVED' && this.submittedRequestType === 'WAITLIST')
        ) {
            return 'utility:success';
        }
        return 'utility:clock';
    }


    // ── Reset ─────────────────────────────────────────────────────────────────

    // Keep personal + professional details — only clear the event choice
    // and drop straight to Step 3 so the user just picks another event.
    async resetForm() {
        this.form              = { ...this.form, eventId: '' };
        this.step              = 3;
        this.isComplete        = false;
        this.resultStatus      = '';
        this.submittedRequestType = '';
        this.submittedIsPaidEvent = false;
        this.message           = '';
        this.messageType       = 'error';
        this.showNoEventWarning = false;
        this.resetCaptcha();

        // 1. Refresh event list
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

        // 2. Re-check registered events independently
        try {
            const regIds = await getRegisteredEventIds({
                email: this.form.email.trim().toLowerCase()
            });
            this.registeredEventIds = regIds || [];
        } catch (_) {
            this.registeredEventIds = [];
        }
    }
}
