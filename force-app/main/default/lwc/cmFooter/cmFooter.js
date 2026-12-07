import { LightningElement } from 'lwc';

export default class CmFooter extends LightningElement {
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
