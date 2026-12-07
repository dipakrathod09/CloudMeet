import { createElement } from "@lwc/engine-dom";
import RegistrationWizard from "c/registrationWizard";
import getOpenEvents from "@salesforce/apex/PublicRegistrationService.getOpenEvents";
import registerCandidate from "@salesforce/apex/EventController.registerCandidate";
import getRegisteredEventIds from "@salesforce/apex/PublicRegistrationService.getRegisteredEventIds";
import lookupRegistration from "@salesforce/apex/PublicRegistrationService.lookupRegistration";

jest.mock(
  "@salesforce/apex/PublicRegistrationService.getOpenEvents",
  () => {
    const { createApexTestWireAdapter } = require("@salesforce/sfdx-lwc-jest");
    return { default: createApexTestWireAdapter(jest.fn()) };
  },
  { virtual: true }
);

jest.mock(
  "@salesforce/apex/EventController.registerCandidate",
  () => ({ default: jest.fn() }),
  { virtual: true }
);

jest.mock(
  "@salesforce/apex/PublicRegistrationService.getRegisteredEventIds",
  () => ({ default: jest.fn() }),
  { virtual: true }
);

jest.mock(
  "@salesforce/apex/PublicRegistrationService.lookupRegistration",
  () => ({ default: jest.fn() }),
  { virtual: true }
);

jest.mock(
  "@salesforce/apex/PublicRegistrationService.getPendingPaymentByEmail",
  () => ({ default: jest.fn() }),
  { virtual: true }
);

jest.mock(
  "@salesforce/apex/EventController.getPaymentStatus",
  () => ({ default: jest.fn() }),
  { virtual: true }
);

jest.mock("@salesforce/user/isGuest", () => ({ default: false }), {
  virtual: true
});

const MOCK_EVENTS = [
  {
    Id: "01td20000000001AAA",
    Name: "CloudMeet AI Summit",
    Family: "Tech",
    Description: "Hands-on AI workshops",
    Start_DateTime__c: "2027-02-15T10:00:00.000Z",
    Max_Seats__c: 50,
    Remaining_Seats__c: 12,
    Allow_Special_Requests__c: false,
    Ticket_Price__c: 0
  },
  {
    Id: "01td20000000002AAA",
    Name: "CloudMeet Product Gala",
    Family: "Business",
    Description: "Executive networking evening",
    Start_DateTime__c: "2027-03-01T14:00:00.000Z",
    Max_Seats__c: 30,
    Remaining_Seats__c: 0,
    Allow_Special_Requests__c: true,
    Ticket_Price__c: 999
  }
];

async function flushMicrotasks() {
  await Promise.resolve();
  await Promise.resolve();
  await Promise.resolve();
}

function setFieldValue(cmp, value) {
  cmp.value = value;
  cmp.setCustomValidity = jest.fn();
  cmp.reportValidity = jest.fn();
  cmp.checkValidity = () => true;
  cmp.dispatchEvent(new CustomEvent("change", { detail: { value } }));
}

describe("c-registration-wizard", () => {
  beforeEach(() => {
    window.scrollTo = jest.fn();
    getRegisteredEventIds.mockResolvedValue([]);
    registerCandidate.mockResolvedValue("Confirmed");
    lookupRegistration.mockResolvedValue([]);
  });

  afterEach(() => {
    while (document.body.firstChild) {
      document.body.removeChild(document.body.firstChild);
    }
    jest.clearAllMocks();
  });

  it("renders upcoming events and completes confirmation with calendar actions", async () => {
    const element = createElement("c-registration-wizard", {
      is: RegistrationWizard
    });
    document.body.appendChild(element);

    getOpenEvents.emit(MOCK_EVENTS);
    await flushMicrotasks();

    const cards = element.shadowRoot.querySelectorAll("button.event-card");
    expect(cards).toHaveLength(2);

    cards[0].click();
    await flushMicrotasks();

    const nextBtnStep1 = element.shadowRoot.querySelector(
      "footer.wizard-footer button.cm-btn-primary"
    );
    nextBtnStep1.click();
    await flushMicrotasks();

    setFieldValue(
      element.shadowRoot.querySelector(
        'lightning-input[data-field="firstName"]'
      ),
      "Asha"
    );
    setFieldValue(
      element.shadowRoot.querySelector(
        'lightning-input[data-field="lastName"]'
      ),
      "Patel"
    );
    setFieldValue(
      element.shadowRoot.querySelector('lightning-input[data-field="email"]'),
      "asha@example.com"
    );
    const phoneInput = element.shadowRoot.querySelector(
      'lightning-input[data-field="phone"]'
    );
    phoneInput.setCustomValidity = jest.fn();
    phoneInput.reportValidity = jest.fn();
    phoneInput.checkValidity = () => true;

    await flushMicrotasks();

    element.shadowRoot
      .querySelector("footer.wizard-footer button.cm-btn-primary")
      .click();
    await flushMicrotasks();

    setFieldValue(
      element.shadowRoot.querySelector(
        'lightning-combobox[data-field="jobTitle"]'
      ),
      "Architect"
    );
    setFieldValue(
      element.shadowRoot.querySelector(
        'lightning-combobox[data-field="qualification"]'
      ),
      "Bachelor's"
    );
    setFieldValue(
      element.shadowRoot.querySelector(
        'lightning-combobox[data-field="yearsOfExperience"]'
      ),
      "7"
    );
    const companyInput = element.shadowRoot.querySelector(
      'lightning-input[data-field="company"]'
    );
    companyInput.setCustomValidity = jest.fn();
    companyInput.reportValidity = jest.fn();
    companyInput.checkValidity = () => true;

    await flushMicrotasks();

    element.shadowRoot
      .querySelector("footer.wizard-footer button.cm-btn-primary")
      .click();
    await flushMicrotasks();

    expect(registerCandidate).toHaveBeenCalledTimes(1);

    const successHeading =
      element.shadowRoot.querySelector(".success-screen h2");
    expect(successHeading.textContent).toBe("Registration Confirmed!");

    const calendarLink = element.shadowRoot.querySelector(
      '.calendar-actions a[href*="calendar.google.com"]'
    );
    expect(calendarLink).not.toBeNull();
    expect(calendarLink.getAttribute("href")).toContain("CloudMeet+AI+Summit");

    const icsBtn = element.shadowRoot.querySelector(".calendar-actions button");
    expect(icsBtn.textContent.trim()).toBe("Download .ics Invite");

    const origCreateUrl = URL.createObjectURL;
    const origRevokeUrl = URL.revokeObjectURL;
    URL.createObjectURL = jest.fn(() => "blob:mock-ics");
    URL.revokeObjectURL = jest.fn();
    const clickSpy = jest
      .spyOn(HTMLAnchorElement.prototype, "click")
      .mockImplementation(() => {});

    icsBtn.click();

    expect(URL.createObjectURL).toHaveBeenCalledTimes(1);
    expect(clickSpy).toHaveBeenCalledTimes(1);
    expect(URL.revokeObjectURL).toHaveBeenCalledWith("blob:mock-ics");

    clickSpy.mockRestore();
    URL.createObjectURL = origCreateUrl;
    URL.revokeObjectURL = origRevokeUrl;
  });

  it("switches to Track Registration via cmnavigate and queries lookupRegistration", async () => {
    lookupRegistration.mockResolvedValue([
      {
        id: "006d20000000001AAA",
        eventName: "CloudMeet AI Summit",
        eventDate: "Feb 15, 2027",
        statusLabel: "Confirmed",
        statusTone: "success",
        bookingReference: "EVT-1001",
        requestType: "Standard Seat",
        paymentUrl: ""
      }
    ]);

    const element = createElement("c-registration-wizard", {
      is: RegistrationWizard
    });
    document.body.appendChild(element);
    await flushMicrotasks();

    window.dispatchEvent(
      new CustomEvent("cmnavigate", { detail: { view: "track" } })
    );
    await flushMicrotasks();

    const [emailInput, tokenInput] = element.shadowRoot.querySelectorAll(
      "section.wizard .form-grid lightning-input"
    );

    emailInput.dispatchEvent(
      new CustomEvent("change", { detail: { value: "asha@example.com" } })
    );
    tokenInput.dispatchEvent(
      new CustomEvent("change", { detail: { value: "EVT-1001" } })
    );
    await flushMicrotasks();

    element.shadowRoot
      .querySelector(".track-actions button.cm-btn-primary")
      .click();
    await flushMicrotasks();

    expect(lookupRegistration).toHaveBeenCalledWith({
      email: "asha@example.com",
      verification: "EVT-1001"
    });
    const resultCard = element.shadowRoot.querySelector(".lookup-card h3");
    expect(resultCard.textContent).toBe("CloudMeet AI Summit");
  });
});
