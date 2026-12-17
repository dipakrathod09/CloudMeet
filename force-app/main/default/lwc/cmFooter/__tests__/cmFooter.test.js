import { createElement } from "@lwc/engine-dom";
import CmFooter from "c/cmFooter";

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

describe("c-cm-footer", () => {
  beforeEach(() => {
    localStorage.clear();
    mockMatchMedia(false);
  });

  afterEach(() => {
    while (document.body.firstChild) {
      document.body.removeChild(document.body.firstChild);
    }
    jest.clearAllMocks();
  });

  it("syncs inquiry link ?theme= on cmthemechange and dispatches cmnavigate", async () => {
    const element = createElement("c-cm-footer", {
      is: CmFooter
    });
    const navEvents = [];
    const onNav = (evt) => navEvents.push(evt.detail);
    window.addEventListener("cmnavigate", onNav);

    document.body.appendChild(element);
    await flushMicrotasks();

    const supportLink = element.shadowRoot.querySelector(
      'a[href*="EventSupport"]'
    );
    const inquiryLink = element.shadowRoot.querySelector(
      'a[href*="EventInquiry"]'
    );
    expect(supportLink.getAttribute("href")).toBe(
      "/eventsvforcesite/apex/EventSupport?theme=light"
    );
    expect(inquiryLink.getAttribute("href")).toBe(
      "/eventsvforcesite/apex/EventInquiry?theme=light"
    );

    window.dispatchEvent(
      new CustomEvent("cmthemechange", {
        detail: { theme: "dark", preference: "dark" }
      })
    );
    await flushMicrotasks();

    expect(supportLink.getAttribute("href")).toBe(
      "/eventsvforcesite/apex/EventSupport?theme=dark"
    );
    expect(inquiryLink.getAttribute("href")).toBe(
      "/eventsvforcesite/apex/EventInquiry?theme=dark"
    );

    const mailLink = element.shadowRoot.querySelector('a[href^="mailto:"]');
    expect(mailLink.getAttribute("href")).toBe(
      "mailto:cloudmeet2006@gmail.com"
    );

    const exploreLink = element.shadowRoot.querySelector(
      'a[data-target="events"]'
    );
    exploreLink.click();
    await flushMicrotasks();

    expect(navEvents).toEqual([{ view: "events" }]);

    window.removeEventListener("cmnavigate", onNav);
  });
});
