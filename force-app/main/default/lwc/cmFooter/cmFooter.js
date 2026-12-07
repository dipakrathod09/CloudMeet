import { LightningElement } from 'lwc';
import cloudmeetBrand from '@salesforce/resourceUrl/cloudmeetBrand';

export default class CmFooter extends LightningElement {
    resolvedTheme = 'light';

    connectedCallback() {
        this.resolvedTheme = document.documentElement?.dataset?.cmTheme || 'light';
        this._boundTheme = (e) => {
            if (e?.detail?.theme) {
                this.resolvedTheme = e.detail.theme;
            }
        };
        window.addEventListener('cmthemechange', this._boundTheme);
    }

    disconnectedCallback() {
        if (this._boundTheme) {
            window.removeEventListener('cmthemechange', this._boundTheme);
        }
    }

    get logoUrl() {
        return this.resolvedTheme === 'dark'
            ? `${cloudmeetBrand}/images/logo-mark-dark-provisional.svg`
            : `${cloudmeetBrand}/images/logo-mark-provisional.svg`;
    }

    get currentYear() {
        return new Date().getFullYear();
    }

    handleNavClick(event) {
        const target = event.currentTarget.dataset.target;
        if (!target) return;
        event.preventDefault();
        window.dispatchEvent(new CustomEvent('cmnavigate', { detail: { view: target } }));
    }
}
