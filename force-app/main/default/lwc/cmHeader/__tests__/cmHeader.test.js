import { createElement } from "@lwc/engine-dom";
import CmHeader from "c/cmHeader";

function mockMatchMedia(matchesDark = false) {
  Object.defineProperty(window, "matchMedia", {
    writable: true,
    configurable: true,
    value: jest.fn().mockImplementation((query) => ({
      matches: query === "(prefers-color-scheme: dark)" ? matchesDark : false,
      media: query,
      addEventListener: jest.fn(),
      removeEventListener: jest.fn()
    }))
  });
}

async function flushMicrotasks() {
  await Promise.resolve();
}

describe("c-cm-header", () => {
  beforeEach(() => {
    localStorage.clear();
    delete document.documentElement.dataset.cmTheme;
    delete document.documentElement.dataset.cmThemePref;
    mockMatchMedia(false);
  });

  afterEach(() => {
    while (document.body.firstChild) {
      document.body.removeChild(document.body.firstChild);
    }
    jest.clearAllMocks();
  });

  it("updates theme state, localStorage, and support/inquiry ?theme= links when toggling Dark and Light", async () => {
    const element = createElement("c-cm-header", {
      is: CmHeader
    });
    const themeEvents = [];
    const onThemeChange = (evt) => themeEvents.push(evt.detail);
    window.addEventListener("cmthemechange", onThemeChange);

    document.body.appendChild(element);
    await flushMicrotasks();

    const darkBtn = element.shadowRoot.querySelector(
      'button[data-theme="dark"]'
    );
    darkBtn.click();
    await flushMicrotasks();

    expect(document.documentElement.dataset.cmTheme).toBe("dark");
    expect(localStorage.getItem("cloudmeet-theme")).toBe("dark");
    expect(themeEvents[themeEvents.length - 1]).toEqual({
      theme: "dark",
      preference: "dark"
    });

    const supportLink = element.shadowRoot.querySelector(
      'nav.cm-nav a[href*="EventSupport"]'
    );
    const inquiryLink = element.shadowRoot.querySelector(
      'nav.cm-nav a[href*="EventInquiry"]'
    );
    expect(supportLink.getAttribute("href")).toBe(
      "/eventsvforcesite/apex/EventSupport?theme=dark"
    );
    expect(inquiryLink.getAttribute("href")).toBe(
      "/eventsvforcesite/apex/EventInquiry?theme=dark"
    );

    const lightBtn = element.shadowRoot.querySelector(
      'button[data-theme="light"]'
    );
    lightBtn.click();
    await flushMicrotasks();

    expect(document.documentElement.dataset.cmTheme).toBe("light");
    expect(supportLink.getAttribute("href")).toBe(
      "/eventsvforcesite/apex/EventSupport?theme=light"
    );
    expect(inquiryLink.getAttribute("href")).toBe(
      "/eventsvforcesite/apex/EventInquiry?theme=light"
    );

    window.removeEventListener("cmthemechange", onThemeChange);
  });

  it("toggles mobile navigation drawer and dispatches cmnavigate events", async () => {
    const element = createElement("c-cm-header", {
      is: CmHeader
    });
    const navEvents = [];
    const onNav = (evt) => navEvents.push(evt.detail);
    window.addEventListener("cmnavigate", onNav);

    document.body.appendChild(element);
    await flushMicrotasks();

    expect(element.shadowRoot.querySelector(".cm-mobile-nav")).toBeNull();

    const menuBtn = element.shadowRoot.querySelector(".cm-menu-btn");
    menuBtn.click();
    await flushMicrotasks();

    const mobileNav = element.shadowRoot.querySelector(".cm-mobile-nav");
    expect(mobileNav).not.toBeNull();

    const trackLink = mobileNav.querySelector('a[data-target="track"]');
    trackLink.click();
    await flushMicrotasks();

    expect(navEvents).toEqual([{ view: "track" }]);
    expect(element.shadowRoot.querySelector(".cm-mobile-nav")).toBeNull();

    window.removeEventListener("cmnavigate", onNav);
  });
});
