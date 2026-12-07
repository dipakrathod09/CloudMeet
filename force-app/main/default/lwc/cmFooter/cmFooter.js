import { LightningElement } from 'lwc';

const STORAGE_KEY = 'cloudmeet-theme';

export default class CmFooter extends LightningElement {
    resolvedTheme = 'light';

    connectedCallback() {
        this.syncResolvedTheme();
        this._boundThemeChange = (event) => {
            const nextTheme = event?.detail?.theme;
            if (nextTheme === 'light' || nextTheme === 'dark') {
                this.resolvedTheme = nextTheme;
            }
        };
        window.addEventListener('cmthemechange', this._boundThemeChange);
    }

    disconnectedCallback() {
        if (this._boundThemeChange) {
            window.removeEventListener('cmthemechange', this._boundThemeChange);
        }
    }

    syncResolvedTheme() {
        let pref = 'system';
        try {
            pref = localStorage.getItem(STORAGE_KEY) || 'system';
        } catch (_) {
            pref = 'system';
        }
        const prefersDark = window.matchMedia && window.matchMedia('(prefers-color-scheme: dark)').matches;
        this.resolvedTheme = pref === 'dark' || (pref !== 'light' && prefersDark) ? 'dark' : 'light';
    }

    get currentYear() {
        return new Date().getFullYear();
    }

    get inquiryUrl() {
        return `/eventsvforcesite/apex/EventInquiry?theme=${this.resolvedTheme}`;
    }

    handleNavClick(event) {
        const target = event.currentTarget.dataset.target;
        if (!target) return;
        event.preventDefault();
        window.dispatchEvent(new CustomEvent('cmnavigate', { detail: { view: target } }));
    }
}
