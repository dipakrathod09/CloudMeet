import { LightningElement, wire, track } from 'lwc';

import getOpenEvents            from '@salesforce/apex/PublicRegistrationService.getOpenEvents';
import registerCandidate        from '@salesforce/apex/EventController.registerCandidate';
import getRegisteredEventIds    from '@salesforce/apex/PublicRegistrationService.getRegisteredEventIds';
import getPendingPaymentByEmail from '@salesforce/apex/PublicRegistrationService.getPendingPaymentByEmail';
import getPaymentStatus         from '@salesforce/apex/EventController.getPaymentStatus';
import lookupRegistration       from '@salesforce/apex/PublicRegistrationService.lookupRegistration';
import cloudmeetBrand           from '@salesforce/resourceUrl/cloudmeetBrand';
import { refreshApex }          from '@salesforce/apex';
import isGuest                  from '@salesforce/user/isGuest';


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

const FILTER_TABS = [
    { label: 'All',        value: 'ALL' },
    { label: 'Free',       value: 'FREE' },
    { label: 'Paid',       value: 'PAID' },
    { label: 'Open Seats', value: 'OPEN' }
];

const STEP_META = [
    { num: 1, label: 'Choose Event' },
    { num: 2, label: 'Your Details' },
    { num: 3, label: 'Review & Submit' }
];


// ─── INITIAL STATE ───────────────────────────────────────────────────────────

const INITIAL_FORM = {
    firstName:         '',
    lastName:          '',
    email:             '',
    phone:             '',
    jobTitle:          '',
    qualification:     '',
    company:           '',
    yearsOfExperience: '',
    eventId:           '',
};


// ─── COMPONENT ───────────────────────────────────────────────────────────────

export default class RegistrationWizard extends LightningElement {

    mode = 'register'; // 'register' | 'track'
    step = 1;

    @track form = { ...INITIAL_FORM };

    events            = [];
    wiredEventsResult = null;
    eventError        = null;
    isLoadingEvents   = true;
    isSubmitting      = false;
    isCheckingDuplicate = false;
    isComplete        = false;
    resultStatus      = '';
    submittedRequestType = '';
    submittedIsPaidEvent = false;
    message           = '';
    messageType       = 'error';
    checkoutUrl       = '';
    showNoEventWarning = false;
    showCaptchaModal = false;
    captchaToken = '';
    recaptchaIframeUrl = '/eventsvforcesite/apex/RecaptchaWidget';
    registeredEventIds = [];
    pollingPaymentStatus = false;
    pollCount = 0;
    maxPollCount = 15;

    eventSearchTerm = '';
    eventFilter = 'ALL';

    successEventName = '';
    successEventDate = '';
    successBookingRef = '';

    lookupEmail = '';
    lookupToken = '';
    lookupError = '';
    isLookingUp = false;
    hasLookupSubmitted = false;
    lookupResults = [];

    get heroImageUrl() {
        return `${cloudmeetBrand}/images/hero-event.jpg`;
    }

    get jobTitleOptions()      { return JOB_TITLE_OPTIONS; }
    get qualificationOptions() { return QUALIFICATION_OPTIONS; }
    get experienceOptions()    { return EXPERIENCE_OPTIONS; }


    // ── Lifecycle hooks ───────────────────────────────────────────────────────

    connectedCallback() {
        this._boundCaptchaHandler = this.handleCaptchaMessage.bind(this);
        window.addEventListener('message', this._boundCaptchaHandler);

        this._boundNavHandler = this.handleExternalNavigation.bind(this);
        window.addEventListener('cmnavigate', this._boundNavHandler);

        const params = new URLSearchParams(window.location.search);
        const razorpayLinkId = params.get('razorpay_payment_link_id');

        if (razorpayLinkId) {
            this.checkPaymentStatus(razorpayLinkId);
            const cleanUrl = window.location.origin + window.location.pathname;
            window.history.replaceState({}, document.title, cleanUrl);
        }
    }

    disconnectedCallback() {
        if (this._boundCaptchaHandler) {
            window.removeEventListener('message', this._boundCaptchaHandler);
        }
        if (this._boundNavHandler) {
            window.removeEventListener('cmnavigate', this._boundNavHandler);
        }
    }

    handleExternalNavigation(event) {
        const target = event?.detail?.view;
        if (target === 'track') {
            this.openTrackMode();
        } else if (target === 'events') {
            this.openRegisterMode();
            this.scrollToEvents();
        }
    }

    handleOpenTrackClick() {
        this.openTrackMode();
        window.dispatchEvent(new CustomEvent('cmnavigate', { detail: { view: 'track' } }));
    }

    handleOpenRegisterClick() {
        this.openRegisterMode();
        window.dispatchEvent(new CustomEvent('cmnavigate', { detail: { view: 'events' } }));
    }

    scrollToEvents() {
        this.mode = 'register';
        const el = this.template.querySelector('#events-top');
        if (el) {
            el.scrollIntoView({ behavior: 'smooth', block: 'start' });
        }
    }

    openTrackMode() {
        this.mode = 'track';
        this.lookupError = '';
        if (this.form.email && !this.lookupEmail) {
            this.lookupEmail = this.form.email;
        }
        window.scrollTo({ top: 0, behavior: 'smooth' });
    }

    openRegisterMode() {
        this.mode = 'register';
        window.scrollTo({ top: 0, behavior: 'smooth' });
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
            this.showCaptchaModal = false;
            if (this.isStepThree && !this.isSubmitting && !this.isComplete) {
                this.handleSubmit();
            }
        } else if (payload.type === 'CAPTCHA_EXPIRED' || payload.type === 'CAPTCHA_ERROR') {
            this.captchaToken = '';
        }
    }

    closeCaptchaModal() {
        this.showCaptchaModal = false;
    }

    resetCaptcha() {
        this.captchaToken = '';
        this.showCaptchaModal = false;
        const iframe = this.template.querySelector('iframe.recaptcha-frame');
        if (iframe && iframe.contentWindow) {
            iframe.contentWindow.postMessage({ type: 'RESET_CAPTCHA' }, window.location.origin);
        }
    }


    // ── Track Registration Lookup ─────────────────────────────────────────────

    handleLookupEmailChange(event) {
        this.lookupEmail = event.detail.value;
        this.lookupError = '';
    }

    handleLookupTokenChange(event) {
        this.lookupToken = event.detail.value;
        this.lookupError = '';
    }

    async handleLookupSubmit() {
        const email = (this.lookupEmail || '').trim().toLowerCase();
        const token = (this.lookupToken || '').trim();
        if (!email || !token) {
            this.lookupError = 'Please enter both your Email Address and Booking Reference (or Last Name).';
            return;
        }

        this.isLookingUp = true;
        this.lookupError = '';
        this.hasLookupSubmitted = false;
        try {
            const rows = await lookupRegistration({ email, verification: token });
            this.lookupResults = (rows || []).map(row => ({
                ...row,
                badgeClass: `status ${this.mapToneToClass(row.statusTone)}`
            }));
            this.hasLookupSubmitted = true;
        } catch (err) {
            this.lookupError = err?.body?.message || 'Unable to check registration status right now.';
            this.lookupResults = [];
        } finally {
            this.isLookingUp = false;
        }
    }

    mapToneToClass(tone) {
        if (tone === 'success') return 'available';
        if (tone === 'vip')     return 'vip';
        if (tone === 'error')   return 'full';
        if (tone === 'warning') return 'vip';
        return 'registered';
    }


    // ── Payment status polling ────────────────────────────────────────────────

    async checkPaymentStatus(paymentLinkId) {
        this.mode = 'register';
        this.pollingPaymentStatus = true;
        this.message = 'Verifying your payment...';
        this.messageType = 'info';

        try {
            const response = await getPaymentStatus({ paymentLinkId });

            if (response.status === 'CONFIRMED') {
                this.resultStatus = 'Confirmed';
                this.successEventName = response.eventName || '';
                this.successEventDate = response.eventDate || '';
                this.successBookingRef = response.bookingReference || '';
                this.isComplete = true;
                this.message = '';
            } else if (response.status === 'REFUNDED') {
                this.resultStatus = 'WAITLIST_ADDED';
                this.message = response.message || 'Event sold out - Refund has been initiated';
                this.messageType = 'warning';
                this.isComplete = true;
            } else if (response.status === 'PENDING' && this.pollCount < this.maxPollCount) {
                this.pollCount++;
                setTimeout(() => {
                    this.checkPaymentStatus(paymentLinkId);
                }, 2000);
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
        this.isLoadingEvents   = false;
        if (result.data) {
            this.events     = result.data;
            this.eventError = null;
        } else if (result.error) {
            this.events     = [];
            this.eventError = result.error;
        }
    }


    // ── Computed getters ──────────────────────────────────────────────────────

    get isGuestUser() { return isGuest; }
    get isTrackMode() { return this.mode === 'track'; }
    get showHero()    { return this.mode === 'register' && this.step === 1 && !this.isComplete; }
    get showForm()    { return this.mode === 'register' && !this.isComplete; }
    get isStepOne()   { return this.showForm && this.step === 1; }
    get isStepTwo()   { return this.showForm && this.step === 2; }
    get isStepThree() { return this.showForm && this.step === 3; }
    get disableBack() { return this.step === 1 || this.isSubmitting || this.isCheckingDuplicate; }

    get progressSteps() {
        return STEP_META.map((item, idx) => {
            const isCompleted = item.num < this.step;
            const isActive    = item.num === this.step;
            const stateClass  = isCompleted ? 'completed' : (isActive ? 'active' : 'upcoming');
            const stateLabel  = isCompleted ? 'Completed' : (isActive ? 'In progress' : 'Upcoming');
            return {
                num: item.num,
                label: item.label,
                isCompleted,
                ariaCurrent: isActive ? 'step' : null,
                stateLabel,
                itemClass: `cm-step ${stateClass}`,
                showConnector: idx < STEP_META.length - 1,
                connectorClass: isCompleted ? 'cm-step-line filled' : 'cm-step-line'
            };
        });
    }

    get filterOptions() {
        return FILTER_TABS.map(tab => ({
            ...tab,
            chipClass: this.eventFilter === tab.value ? 'filter-chip active' : 'filter-chip'
        }));
    }

    get selectedEvent() {
        return this.events.find(e => e.Id === this.form.eventId);
    }

    get selectedEventSummary() {
        const ev = this.selectedEvent;
        if (!ev) return null;
        const price = Number(ev.Ticket_Price__c ?? 0);
        const isPaid = price > 0;
        let modeLabel = isPaid ? 'Checkout Required' : 'Standard Entry';
        if (this.isVIPRequest) {
            modeLabel = isPaid ? 'VIP Request (Approval + Payment)' : 'VIP Request (Approval Required)';
        } else if (this.isWaitlistRequest) {
            modeLabel = 'Future Event List';
        }
        return {
            name: ev.Name,
            startDate: ev.Start_DateTime__c,
            isPaid,
            priceLabel: isPaid ? `₹${price.toLocaleString('en-IN')}` : 'Free',
            modeLabel
        };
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

    get submitLabel() {
        if (this.isSubmitting) return 'Processing…';
        const price = Number(this.selectedEvent?.Ticket_Price__c ?? 0);
        const formattedPrice = price > 0 ? `₹${price.toLocaleString('en-IN')}` : '';

        if (this.isVIPRequest) {
            return price > 0
                ? `Submit VIP Request (${formattedPrice} upon approval)`
                : 'Submit VIP Request';
        }
        if (this.isWaitlistRequest) return 'Join Future Event List';
        if (price > 0) return `Proceed to Pay ${formattedPrice} →`;
        return 'Complete Registration';
    }

    get messageClass() {
        return `message ${this.messageType}`;
    }

    get showSuccessDetails() {
        return Boolean(this.successEventName || this.successBookingRef);
    }

    get successBadgeIconClass() {
        const positive = this.resultStatus === 'Confirmed' ||
            this.resultStatus === 'WAITLIST_ADDED' ||
            (this.resultStatus === 'REQUEST_RECEIVED' && this.submittedRequestType === 'WAITLIST');
        return positive ? 'success-icon-ring positive' : 'success-icon-ring pending';
    }


    // ── Event cards ───────────────────────────────────────────────────────────

    get displayEvents() {
        return this.events.map(event => {
            const seats             = Number(event.Remaining_Seats__c ?? 0);
            const maxSeats          = Number(event.Max_Seats__c ?? 0);
            const isFull            = seats <= 0;
            const specialAllowed    = event.Allow_Special_Requests__c;
            const unavailable       = isFull && !specialAllowed;
            const alreadyRegistered = this.registeredEventIds.includes(event.Id);
            const selected          = this.form.eventId === event.Id;

            const ticketPrice = Number(event.Ticket_Price__c ?? 0);
            const isFreeEvent = ticketPrice <= 0;
            const priceLabel  = isFreeEvent ? 'Free' : `₹${ticketPrice.toLocaleString('en-IN')}`;
            const priceClass  = isFreeEvent ? 'price-pill free' : 'price-pill paid';

            let statusLabel, statusClass;

            if (alreadyRegistered) {
                statusLabel = 'Already Registered';
                statusClass = 'status registered';
            } else if (!isFull) {
                statusLabel = `${seats} ${seats === 1 ? 'seat' : 'seats'} left`;
                statusClass = 'status available';
            } else if (specialAllowed) {
                statusLabel = 'VIP Request Open';
                statusClass = 'status vip';
            } else {
                statusLabel = 'Full — Join Waitlist';
                statusClass = 'status full';
            }

            let cardClass = 'event-card';
            if (selected)          cardClass += ' selected';
            if (unavailable)       cardClass += ' unavailable';
            if (alreadyRegistered) cardClass += ' registered';

            const showSeatMeter = !isFull && !alreadyRegistered && maxSeats > 0;
            const pctFilled = maxSeats > 0
                ? Math.min(100, Math.max(0, Math.round(((maxSeats - seats) / maxSeats) * 100)))
                : 0;

            return {
                ...event,
                selected,
                alreadyRegistered,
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
                disabled: alreadyRegistered || this.isSubmitting,
            };
        });
    }

    get filteredEvents() {
        const q = (this.eventSearchTerm || '').trim().toLowerCase();
        return this.displayEvents.filter(ev => {
            if (this.eventFilter === 'FREE' && !ev.isFreeEvent) return false;
            if (this.eventFilter === 'PAID' && ev.isFreeEvent) return false;
            if (this.eventFilter === 'OPEN' && ev.isFull) return false;

            if (!q) return true;
            return (
                (ev.Name || '').toLowerCase().includes(q) ||
                (ev.Family || '').toLowerCase().includes(q) ||
                (ev.Description || '').toLowerCase().includes(q)
            );
        });
    }

    get filteredCountLabel() {
        const count = this.filteredEvents.length;
        return `${count} ${count === 1 ? 'event' : 'events'}`;
    }

    get hasFilteredEvents() {
        return !this.isLoadingEvents && !this.eventError && this.filteredEvents.length > 0;
    }

    get showEmptyEvents() {
        return !this.isLoadingEvents && !this.eventError && this.filteredEvents.length === 0;
    }


    // ── Input & Filter handlers ───────────────────────────────────────────────

    handleInput(event) {
        const field = event.target.dataset.field;
        const value = event.target.value;
        this.form = { ...this.form, [field]: value };
        this.message = '';
        this.showNoEventWarning = false;
        event.target.setCustomValidity('');
        event.target.reportValidity();
    }

    handleSearchInput(event) {
        this.eventSearchTerm = event.detail.value;
    }

    handleFilterClick(event) {
        this.eventFilter = event.currentTarget.dataset.filter;
    }


    // ── Step validation ───────────────────────────────────────────────────────

    validateCurrentStep() {
        const inputs = [...this.template.querySelectorAll('lightning-input')];
        let valid = true;

        inputs.forEach(input => {
            if (!input.dataset.field) return;
            input.setCustomValidity('');

            const val = typeof input.value === 'string'
                ? input.value.trim()
                : String(input.value ?? '').trim();

            if (input.required && !val) {
                input.setCustomValidity('Please complete this field.');
            }

            if (input.dataset.field === 'email' && val) {
                const emailRe = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;
                if (!emailRe.test(val)) {
                    input.setCustomValidity('Please enter a valid email address.');
                }
            }

            input.reportValidity();
            if (!input.checkValidity()) valid = false;
        });

        const combos = [...this.template.querySelectorAll('lightning-combobox')];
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
        if (this.isSubmitting || this.isCheckingDuplicate) return;

        this.message = '';
        this.checkoutUrl = '';
        this.showNoEventWarning = false;

        if (this.step === 1) {
            if (!this.form.eventId) {
                this.showNoEventWarning = true;
                return;
            }
            this.step = 2;
            return;
        }

        if (this.step === 2) {
            if (!this.validateCurrentStep()) return;

            this.isCheckingDuplicate = true;
            try {
                const regIds = await getRegisteredEventIds({
                    email: this.form.email.trim().toLowerCase()
                });
                this.registeredEventIds = regIds || [];
                if (this.registeredEventIds.includes(this.form.eventId)) {
                    const evName = this.selectedEvent?.Name || 'this event';
                    this.message = `You already have an active registration for ${evName}. Click Back to choose another event.`;
                    this.messageType = 'warning';
                    return;
                }
            } catch (_) {
                this.registeredEventIds = [];
            } finally {
                this.isCheckingDuplicate = false;
            }

            this.step = 3;
        }
    }

    handleBack() {
        if (this.isSubmitting) return;
        this.message = '';
        this.checkoutUrl = '';
        this.showNoEventWarning = false;
        if (this.step > 1) this.step -= 1;
    }


    // ── Event selection ───────────────────────────────────────────────────────

    handleEventSelect(event) {
        const eventId  = event.currentTarget.dataset.id;
        const selected = this.events.find(item => item.Id === eventId);

        if (this.isSubmitting || this.isLoadingEvents || !selected) return;
        if (this.registeredEventIds.includes(eventId)) return;

        this.form = { ...this.form, eventId };
        this.message = '';
        this.showNoEventWarning = false;
    }


    // ── Submit ────────────────────────────────────────────────────────────────

    async handleSubmit() {
        if (!this.form.eventId) {
            this.showNoEventWarning = true;
            return;
        }

        if (!this.validateCurrentStep()) return;

        if (this.showRecaptcha && !this.captchaToken) {
            this.showCaptchaModal = true;
            return;
        }

        if (this.isSubmitting) return;

        this.isSubmitting = true;
        this.message = '';
        this.checkoutUrl = '';
        this.resultStatus = '';
        this.submittedRequestType = '';
        this.submittedIsPaidEvent = false;
        this.successEventName = '';
        this.successEventDate = '';
        this.successBookingRef = '';
        this.showNoEventWarning = false;
        this.showCaptchaModal = false;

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
            this.successEventName = selectedEv?.Name || '';

            const result = await registerCandidate({ data });

            let paymentResponse = null;
            try {
                paymentResponse = JSON.parse(result);
            } catch (e) {
                // Non-JSON string status
            }

            if (paymentResponse && paymentResponse.status === 'PAYMENT_REQUIRED') {
                this.message = 'Preparing your secure Razorpay checkout...';
                this.messageType = 'info';
                await this.pollForPaymentLink(data.email, data.eventId);
                return;
            }

            this.resultStatus = result;

            switch (result) {
                case 'REQUEST_RECEIVED':
                    if (isPaidEvent && hasAvailableSeats) {
                        this.message = 'Preparing your secure Razorpay checkout...';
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
                    this.step        = 1;
                    break;

                case 'ALREADY_REGISTERED':
                    this.message     = 'You already have an active registration for this event.';
                    this.messageType = 'warning';
                    break;

                case 'CAPTCHA_FAILED':
                    this.message     = 'CAPTCHA verification failed. Please complete the security check and try again.';
                    this.messageType = 'error';
                    this.resetCaptcha();
                    break;

                default:
                    this.message     = 'An unexpected error occurred. Please contact the CloudMeet team.';
                    this.messageType = 'error';
            }

        } catch (error) {
            this.message = this.isGuestUser
                ? 'Registration could not be processed. Please try again or contact the CloudMeet team.'
                : (error?.body?.message || 'Registration could not be processed. Please try again.');
            this.messageType = 'error';

        } finally {
            try {
                if (this.wiredEventsResult) await refreshApex(this.wiredEventsResult);
            } catch (_) {
                // refresh failure doesn't invalidate result
            } finally {
                if (!this.pollingPaymentStatus) {
                    this.isSubmitting = false;
                }
            }
        }
    }


    // ── Payment link polling ──────────────────────────────────────────────────

    async pollForPaymentLink(email, eventId, attemptCount = 0) {
        const maxAttempts = 10;

        try {
            const response = await getPendingPaymentByEmail({ email, eventId });

            if (response.status === 'PAYMENT_REQUIRED' && response.paymentUrl) {
                this.checkoutUrl = response.paymentUrl;
                this.message = 'Redirecting you to Razorpay checkout...';
                this.messageType = 'info';
                window.location.href = response.paymentUrl;
            } else if (response.status === 'PENDING_CREATION' && attemptCount < maxAttempts) {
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
            if (this.submittedRequestType === 'VIP')      return 'VIP Request Submitted';
            if (this.submittedRequestType === 'WAITLIST') return 'Added to Future Event List';
            return 'Registration Received';
        }
        if (this.resultStatus === 'Confirmed')      return 'Registration Confirmed';
        if (this.resultStatus === 'WAITLIST_ADDED') return 'Added to Future Event List';
        return 'VIP Request Submitted';
    }

    get resultDescription() {
        if (this.resultStatus === 'REQUEST_RECEIVED') {
            if (this.submittedRequestType === 'VIP') {
                return this.submittedIsPaidEvent
                    ? 'Your VIP request is pending organiser approval. Your seat is not confirmed yet; if approved, you will receive an email with your payment link.'
                    : 'Your VIP request is pending organiser approval. Your seat is not confirmed until an organiser reviews your request.';
            }
            if (this.submittedRequestType === 'WAITLIST') {
                return 'This event is currently full. Your contact details have been saved for upcoming events.';
            }
            return 'Your registration has been processed. Check your email for your registration details.';
        }
        if (this.resultStatus === 'Confirmed') {
            return 'Your seat is reserved. Confirmation details and your entry pass have been sent to your email.';
        }
        if (this.resultStatus === 'WAITLIST_ADDED') {
            return 'This event is currently full. Your contact details have been saved for upcoming events.';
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

    async resetForm() {
        this.mode                 = 'register';
        this.form                 = { ...this.form, eventId: '' };
        this.step                 = 1;
        this.isComplete           = false;
        this.resultStatus         = '';
        this.submittedRequestType = '';
        this.submittedIsPaidEvent = false;
        this.message              = '';
        this.messageType          = 'error';
        this.checkoutUrl          = '';
        this.successEventName     = '';
        this.successEventDate     = '';
        this.successBookingRef    = '';
        this.eventSearchTerm      = '';
        this.eventFilter          = 'ALL';
        this.showNoEventWarning   = false;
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
            } catch (_) {
                this.registeredEventIds = [];
            }
        }
    }
}
