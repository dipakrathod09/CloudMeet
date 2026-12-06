import { LightningElement, wire } from 'lwc';
import getEventsForCheckIn from '@salesforce/apex/EventCheckInService.getEventsForCheckIn';
import getAttendeesForEvent from '@salesforce/apex/EventCheckInService.getAttendeesForEvent';
import checkInByBookingRef from '@salesforce/apex/EventCheckInService.checkInByBookingRef';
import toggleCheckIn from '@salesforce/apex/EventCheckInService.toggleCheckIn';

export default class EventCheckIn extends LightningElement {
    events = [];
    selectedEventId = '';
    attendees = [];
    bookingRefInput = '';
    searchTerm = '';
    bannerMessage = '';
    bannerType = 'info';
    isBusy = false;

    @wire(getEventsForCheckIn)
    wiredEvents({ data, error }) {
        if (data) {
            this.events = data;
            if (!this.selectedEventId && data.length > 0) {
                this.selectedEventId = data[0].Id;
                this.loadAttendees();
            }
        } else if (error) {
            this.setBanner('Unable to load events.', 'error');
        }
    }

    get eventOptions() {
        return this.events.map(ev => ({
            label: ev.Name,
            value: ev.Id
        }));
    }

    get totalConfirmed() {
        return this.attendees.length;
    }

    get totalCheckedIn() {
        return this.attendees.filter(a => a.checkedIn).length;
    }

    get totalRemaining() {
        return Math.max(0, this.totalConfirmed - this.totalCheckedIn);
    }

    get turnoutPercent() {
        if (this.totalConfirmed === 0) return 0;
        return Math.round((this.totalCheckedIn / this.totalConfirmed) * 100);
    }

    get filteredAttendees() {
        const q = (this.searchTerm || '').trim().toLowerCase();
        return this.attendees
            .filter(a => {
                if (!q) return true;
                return (
                    (a.attendeeName || '').toLowerCase().includes(q) ||
                    (a.attendeeEmail || '').toLowerCase().includes(q) ||
                    (a.bookingReference || '').toLowerCase().includes(q)
                );
            })
            .map(a => ({
                ...a,
                statusLabel: a.checkedIn ? 'Checked In' : 'Pending',
                badgeClass: a.checkedIn ? 'badge badge-success' : 'badge badge-pending',
                actionLabel: a.checkedIn ? 'Undo' : 'Check In',
                actionVariant: a.checkedIn ? 'neutral' : 'brand'
            }));
    }

    get bannerClass() {
        return `banner banner-${this.bannerType} slds-m-bottom_medium`;
    }

    setBanner(message, type = 'info') {
        this.bannerMessage = message;
        this.bannerType = type;
    }

    async loadAttendees() {
        if (!this.selectedEventId) {
            this.attendees = [];
            return;
        }
        try {
            this.attendees = await getAttendeesForEvent({ eventId: this.selectedEventId });
        } catch (err) {
            this.setBanner(err?.body?.message || 'Error loading attendees.', 'error');
        }
    }

    handleEventChange(event) {
        this.selectedEventId = event.detail.value;
        this.bannerMessage = '';
        this.loadAttendees();
    }

    handleBookingRefChange(event) {
        this.bookingRefInput = event.detail.value;
    }

    handleBookingRefKeyUp(event) {
        if (event.key === 'Enter') {
            this.handleQuickCheckIn();
        }
    }

    handleSearchChange(event) {
        this.searchTerm = event.detail.value;
    }

    async handleQuickCheckIn() {
        if (this.isBusy) return;
        this.isBusy = true;
        try {
            const res = await checkInByBookingRef({
                bookingRef: this.bookingRefInput,
                eventId: this.selectedEventId || null
            });
            if (res.status === 'CHECKED_IN') {
                this.setBanner(res.message, 'success');
                this.bookingRefInput = '';
                await this.loadAttendees();
            } else if (res.status === 'ALREADY_CHECKED_IN') {
                this.setBanner(res.message, 'warning');
            } else {
                this.setBanner(res.message, 'error');
            }
        } catch (err) {
            this.setBanner(err?.body?.message || 'Check-in failed.', 'error');
        } finally {
            this.isBusy = false;
        }
    }

    async handleToggleCheckIn(event) {
        if (this.isBusy) return;
        const opportunityId = event.currentTarget.dataset.id;
        const currentlyChecked = event.currentTarget.dataset.checked === 'true';
        this.isBusy = true;
        try {
            await toggleCheckIn({ opportunityId, checkedIn: !currentlyChecked });
            await this.loadAttendees();
        } catch (err) {
            this.setBanner(err?.body?.message || 'Unable to update check-in.', 'error');
        } finally {
            this.isBusy = false;
        }
    }
}
