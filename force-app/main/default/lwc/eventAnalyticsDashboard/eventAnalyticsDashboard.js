import { LightningElement, wire } from 'lwc';
import { refreshApex } from '@salesforce/apex';
import getDashboardData from '@salesforce/apex/EventAnalyticsService.getDashboardData';

export default class EventAnalyticsDashboard extends LightningElement {
    dash;
    error;
    wiredResult;

    @wire(getDashboardData)
    wiredDashboard(result) {
        this.wiredResult = result;
        if (result.data) {
            this.dash = result.data;
            this.error = undefined;
        } else if (result.error) {
            this.error = result.error;
            this.dash = undefined;
        }
    }

    get formattedRevenue() {
        const amt = this.dash?.totalRevenue || 0;
        return `₹${Number(amt).toLocaleString('en-IN')}`;
    }

    get formattedRefunded() {
        const amt = this.dash?.totalRefunded || 0;
        return `₹${Number(amt).toLocaleString('en-IN')}`;
    }

    get eventRows() {
        return (this.dash?.events || []).map(ev => ({
            ...ev,
            priceLabel: ev.ticketPrice > 0 ? `₹${Number(ev.ticketPrice).toLocaleString('en-IN')}` : 'Free'
        }));
    }

    get sourceRows() {
        return (this.dash?.leadSources || []).map(src => ({
            ...src,
            conversionRate: src.leadCount > 0
                ? Math.round((src.convertedCount / src.leadCount) * 100)
                : 0
        }));
    }

    async handleRefresh() {
        if (this.wiredResult) {
            await refreshApex(this.wiredResult);
        }
    }
}
