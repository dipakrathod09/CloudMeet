import { createElement } from "@lwc/engine-dom";
import RegistrationWizard from "c/registrationWizard";
import getOpenEvents from "@salesforce/apex/PublicRegistrationService.getOpenEvents";
import getPortalConfig from "@salesforce/apex/PublicRegistrationService.getPortalConfig";
import registerCandidate from "@salesforce/apex/EventController.registerCandidate";
import createCheckoutPaymentLink from "@salesforce/apex/PublicRegistrationService.createCheckoutPaymentLink";
import getPendingPaymentByGroup from "@salesforce/apex/PublicRegistrationService.getPendingPaymentByGroup";
import getRegisteredEventIds from "@salesforce/apex/PublicRegistrationService.getRegisteredEventIds";
import getPaymentStatus from "@salesforce/apex/EventController.getPaymentStatus";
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
  "@salesforce/apex/PublicRegistrationService.getPortalConfig",
  () => {
    const { createApexTestWireAdapter } = require("@salesforce/sfdx-lwc-jest");
    return { default: createApexTestWireAdapter(jest.fn()) };
  },
  { virtual: true }
);

jest.mock(
  "@salesforce/apex/PublicRegistrationService.getPendingPaymentByGroup",
  () => ({ default: jest.fn() }),
  { virtual: true }
);

jest.mock(
  "@salesforce/apex/PublicRegistrationService.createCheckoutPaymentLink",
  () => ({ default: jest.fn() }),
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

  it("supports multi-person seat selection and additional attendee inputs", async () => {
    const element = createElement("c-registration-wizard", {
      is: RegistrationWizard
    });
    document.body.appendChild(element);

    getPortalConfig.emit({ maxGroupSize: 5, maxPerEmail: 5 });
    getOpenEvents.emit(MOCK_EVENTS);
    await flushMicrotasks();

    const cards = element.shadowRoot.querySelectorAll("button.event-card");
    cards[0].click();
    await flushMicrotasks();

    const increaseBtn = element.shadowRoot.querySelector(
      'button[aria-label="Increase attendees"]'
    );
    expect(increaseBtn).not.toBeNull();
    increaseBtn.click();
    await flushMicrotasks();

    expect(
      element.shadowRoot.querySelector(".seat-step-value").textContent.trim()
    ).toBe("2");

    element.shadowRoot
      .querySelector("footer.wizard-footer button.cm-btn-primary")
      .click();
    await flushMicrotasks();

    // Primary buyer
    const firstInputs = element.shadowRoot.querySelectorAll(
      'lightning-input[data-field="firstName"]'
    );
    const lastInputs = element.shadowRoot.querySelectorAll(
      'lightning-input[data-field="lastName"]'
    );
    const emailInputs = element.shadowRoot.querySelectorAll(
      'lightning-input[data-field="email"]'
    );
    expect(firstInputs).toHaveLength(2);

    setFieldValue(firstInputs[0], "Asha");
    setFieldValue(lastInputs[0], "Patel");
    setFieldValue(emailInputs[0], "asha@example.com");
    setFieldValue(firstInputs[1], "Rohan");
    setFieldValue(lastInputs[1], "Mehta");
    setFieldValue(emailInputs[1], "rohan@example.com");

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
    const submittedArg = registerCandidate.mock.calls[0][0].data;
    expect(submittedArg.groupKey).toBeTruthy();
    expect(submittedArg.additionalAttendees).toEqual([
      {
        firstName: "Rohan",
        lastName: "Mehta",
        email: "rohan@example.com"
      }
    ]);
  });

  it("shows dedicated payment verification screen without Step 1 or Hero flash on callback", async () => {
    let resolveStatus;
    getPaymentStatus.mockImplementation(
      () =>
        new Promise((resolve) => {
          resolveStatus = resolve;
        })
    );

    const origReplace = window.history.replaceState;
    window.history.replaceState = jest.fn();
    window.history.pushState(
      {},
      "",
      "/?razorpay_payment_link_id=plink_test_cb&razorpay_payment_link_status=paid"
    );

    const element = createElement("c-registration-wizard", {
      is: RegistrationWizard
    });
    document.body.appendChild(element);
    await flushMicrotasks();

    expect(element.shadowRoot.querySelector(".cm-hero")).toBeNull();
    expect(element.shadowRoot.querySelector(".wizard-footer")).toBeNull();
    const transitionCard = element.shadowRoot.querySelector(
      ".payment-transition"
    );
    expect(transitionCard).not.toBeNull();
    expect(transitionCard.querySelector("h2").textContent).toBe(
      "Payment Received — Issuing Your Pass"
    );

    resolveStatus({
      status: "CONFIRMED",
      eventName: "CloudMeet AI Summit",
      eventDate: "Feb 15, 2027",
      bookingReference: "BOOK-888",
      attendees: [
        { name: "Asha Patel", bookingReference: "BOOK-888" },
        { name: "Rohan Mehta", bookingReference: "BOOK-889" }
      ]
    });
    await flushMicrotasks();

    expect(element.shadowRoot.querySelector(".payment-transition")).toBeNull();
    expect(
      element.shadowRoot.querySelector(".success-screen h2").textContent
    ).toBe("Registration Confirmed!");
    expect(
      element.shadowRoot.querySelectorAll(".group-refs .detail-row")
    ).toHaveLength(2);

    window.history.replaceState = origReplace;
    window.history.pushState({}, "", "/");
  });

  it("calls createCheckoutPaymentLink directly on CHECKOUT_READY without polling", async () => {
    const paidOnlyEvents = [
      {
        ...MOCK_EVENTS[1],
        Remaining_Seats__c: 8,
        Ticket_Price__c: 499
      }
    ];
    getRegisteredEventIds.mockResolvedValue([]);
    registerCandidate.mockResolvedValue(
      JSON.stringify({
        status: "CHECKOUT_READY",
        leadId: "00Qd20000000099AAA",
        groupKey: "CM-DIRECT-1",
        checkoutToken: "tok_abc_123"
      })
    );
    createCheckoutPaymentLink.mockResolvedValue({
      status: "PAYMENT_REQUIRED",
      paymentUrl: "https://rzp.io/i/direct001"
    });

    const element = createElement("c-registration-wizard", {
      is: RegistrationWizard
    });
    document.body.appendChild(element);

    getOpenEvents.emit(paidOnlyEvents);
    getPortalConfig.emit({ maxGroupSize: 5, maxPerEmail: 5 });
    await flushMicrotasks();

    element.shadowRoot.querySelector("button.event-card").click();
    await flushMicrotasks();
    element.shadowRoot
      .querySelector("footer.wizard-footer button.cm-btn-primary")
      .click();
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
      "asha.direct@example.com"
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
      "Software Developer"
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

    expect(registerCandidate.mock.calls[0][0].data.directCheckout).toBe(true);
    expect(createCheckoutPaymentLink).toHaveBeenCalledWith({
      leadId: "00Qd20000000099AAA",
      groupKey: "CM-DIRECT-1",
      checkoutToken: "tok_abc_123"
    });
    expect(getPendingPaymentByGroup).not.toHaveBeenCalled();

    const fallbackLink = element.shadowRoot.querySelector(
      ".payment-transition a"
    );
    expect(fallbackLink.getAttribute("href")).toBe(
      "https://rzp.io/i/direct001"
    );
  });
});
