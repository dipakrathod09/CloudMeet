import { LightningElement } from 'lwc';

const STORAGE_KEY = 'cloudmeet-theme';

export default class CmHeader extends LightningElement {
    themePref = 'system';
    resolvedTheme = 'light';
    mobileMenuOpen = false;
    activeView = 'events';

    connectedCallback() {
        this.initTheme();
        this._mq = window.matchMedia('(prefers-color-scheme: dark)');
        this._boundMedia = () => {
            if (this.themePref === 'system') {
                this.applyTheme('system');
            }
        };
        if (this._mq.addEventListener) {
            this._mq.addEventListener('change', this._boundMedia);
        }

        this._boundNav = (event) => {
            const view = event?.detail?.view;
            if (view === 'events' || view === 'track') {
                this.activeView = view;
            }
        };
        window.addEventListener('cmnavigate', this._boundNav);
    }

    disconnectedCallback() {
        if (this._mq && this._mq.removeEventListener && this._boundMedia) {
            this._mq.removeEventListener('change', this._boundMedia);
        }
        if (this._boundNav) {
            window.removeEventListener('cmnavigate', this._boundNav);
        }
    }

    initTheme() {
        let saved = 'system';
        try {
            saved = localStorage.getItem(STORAGE_KEY) || 'system';
        } catch (_) {
            saved = 'system';
        }
        this.applyTheme(saved);
    }

    applyTheme(pref) {
        const validPref = pref === 'light' || pref === 'dark' ? pref : 'system';
        const prefersDark = window.matchMedia && window.matchMedia('(prefers-color-scheme: dark)').matches;
        const resolved = validPref === 'system' ? (prefersDark ? 'dark' : 'light') : validPref;

        this.themePref = validPref;
        this.resolvedTheme = resolved;

        document.documentElement.dataset.cmTheme = resolved;
        document.documentElement.dataset.cmThemePref = validPref;

        try {
            localStorage.setItem(STORAGE_KEY, validPref);
        } catch (_) {
            // ignore storage block
        }

        window.dispatchEvent(
            new CustomEvent('cmthemechange', {
                detail: { theme: resolved, preference: validPref }
            })
        );
    }

    get isLight()  { return this.themePref === 'light'; }
    get isDark()   { return this.themePref === 'dark'; }
    get isSystem() { return this.themePref === 'system'; }

    get lightBtnClass()  { return `cm-theme-btn ${this.isLight ? 'active' : ''}`; }
    get darkBtnClass()   { return `cm-theme-btn ${this.isDark ? 'active' : ''}`; }
    get systemBtnClass() { return `cm-theme-btn ${this.isSystem ? 'active' : ''}`; }

    get eventsLinkClass()  { return `cm-nav-link ${this.activeView === 'events' ? 'active' : ''}`; }
    get trackLinkClass()   { return `cm-nav-link ${this.activeView === 'track' ? 'active' : ''}`; }
    get mobileEventsClass() { return `cm-mobile-link ${this.activeView === 'events' ? 'active' : ''}`; }
    get mobileTrackClass()  { return `cm-mobile-link ${this.activeView === 'track' ? 'active' : ''}`; }
    get eventsAriaCurrent() { return this.activeView === 'events' ? 'page' : null; }
    get trackAriaCurrent()  { return this.activeView === 'track' ? 'page' : null; }

    handleThemeSelect(event) {
        const chosen = event.currentTarget.dataset.theme;
        this.applyTheme(chosen);
    }

    toggleMobileMenu() {
        this.mobileMenuOpen = !this.mobileMenuOpen;
    }

    handleBrandClick(event) {
        event.preventDefault();
        this.mobileMenuOpen = false;
        this.activeView = 'events';
        window.dispatchEvent(new CustomEvent('cmnavigate', { detail: { view: 'events' } }));
        window.scrollTo({ top: 0, behavior: 'smooth' });
    }

    handleNavClick(event) {
        const target = event.currentTarget.dataset.target;
        if (!target) {
            this.mobileMenuOpen = false;
            return;
        }
        event.preventDefault();
        this.mobileMenuOpen = false;
        this.activeView = target;
        window.dispatchEvent(new CustomEvent('cmnavigate', { detail: { view: target } }));
    }
}
