import { createElement } from "@lwc/engine-dom";
import EventCheckIn from "c/eventCheckIn";
import getEventsForCheckIn from "@salesforce/apex/EventCheckInService.getEventsForCheckIn";
import getAttendeesForEvent from "@salesforce/apex/EventCheckInService.getAttendeesForEvent";
import checkInByBookingRef from "@salesforce/apex/EventCheckInService.checkInByBookingRef";
import toggleCheckIn from "@salesforce/apex/EventCheckInService.toggleCheckIn";

jest.mock(
  "@salesforce/apex/EventCheckInService.getEventsForCheckIn",
  () => {
    const { createApexTestWireAdapter } = require("@salesforce/sfdx-lwc-jest");
    return { default: createApexTestWireAdapter(jest.fn()) };
  },
  { virtual: true }
);

jest.mock(
  "@salesforce/apex/EventCheckInService.getAttendeesForEvent",
  () => ({ default: jest.fn() }),
  { virtual: true }
);

jest.mock(
  "@salesforce/apex/EventCheckInService.checkInByBookingRef",
  () => ({ default: jest.fn() }),
  { virtual: true }
);

jest.mock(
  "@salesforce/apex/EventCheckInService.toggleCheckIn",
  () => ({ default: jest.fn() }),
  { virtual: true }
);

const MOCK_EVENTS = [
  { Id: "01td20000000010AAA", Name: "CloudMeet Tech Summit" }
];

const INITIAL_ATTENDEES = [
  {
    opportunityId: "006d20000000001AAA",
    attendeeName: "Asha Patel",
    attendeeEmail: "asha@example.com",
    bookingReference: "EVT-1001",
    checkedIn: false
  },
  {
    opportunityId: "006d20000000002AAA",
    attendeeName: "Rohan Mehta",
    attendeeEmail: "rohan@example.com",
    bookingReference: "EVT-1002",
    checkedIn: true
  }
];

async function flushMicrotasks() {
  await Promise.resolve();
  await Promise.resolve();
  await Promise.resolve();
}

describe("c-event-check-in", () => {
  afterEach(() => {
    while (document.body.firstChild) {
      document.body.removeChild(document.body.firstChild);
    }
    jest.clearAllMocks();
  });

  it("loads event attendees, filters rows, and checks in by booking reference", async () => {
    getAttendeesForEvent.mockResolvedValue(INITIAL_ATTENDEES);
    checkInByBookingRef.mockResolvedValue({
      status: "CHECKED_IN",
      message: "Checked in Asha Patel (EVT-1001)."
    });

    const element = createElement("c-event-check-in", {
      is: EventCheckIn
    });
    document.body.appendChild(element);

    getEventsForCheckIn.emit(MOCK_EVENTS);
    await flushMicrotasks();

    expect(getAttendeesForEvent).toHaveBeenCalledWith({
      eventId: "01td20000000010AAA"
    });
    expect(element.shadowRoot.querySelectorAll("tbody tr")).toHaveLength(2);

    const [refInput, searchInput] =
      element.shadowRoot.querySelectorAll("lightning-input");
    searchInput.dispatchEvent(
      new CustomEvent("change", { detail: { value: "EVT-1001" } })
    );
    await flushMicrotasks();
    expect(element.shadowRoot.querySelectorAll("tbody tr")).toHaveLength(1);

    refInput.dispatchEvent(
      new CustomEvent("change", { detail: { value: "EVT-1001" } })
    );
    await flushMicrotasks();

    const updatedAttendees = INITIAL_ATTENDEES.map((row) => {
      return row.opportunityId === "006d20000000001AAA"
        ? { ...row, checkedIn: true }
        : row;
    });
    getAttendeesForEvent.mockResolvedValue(updatedAttendees);

    element.shadowRoot.querySelector(".scan-btn").click();
    await flushMicrotasks();

    expect(checkInByBookingRef).toHaveBeenCalledWith({
      bookingRef: "EVT-1001",
      eventId: "01td20000000010AAA"
    });
    const alert = element.shadowRoot.querySelector('[role="alert"]');
    expect(alert.textContent).toBe("Checked in Asha Patel (EVT-1001).");
  });

  it("toggles attendee check-in state via row action button", async () => {
    getAttendeesForEvent.mockResolvedValue(INITIAL_ATTENDEES);
    toggleCheckIn.mockResolvedValue();

    const element = createElement("c-event-check-in", {
      is: EventCheckIn
    });
    document.body.appendChild(element);

    getEventsForCheckIn.emit(MOCK_EVENTS);
    await flushMicrotasks();

    const undoButton = element.shadowRoot.querySelectorAll(
      "tbody lightning-button"
    )[1];
    undoButton.click();
    await flushMicrotasks();

    expect(toggleCheckIn).toHaveBeenCalledWith({
      opportunityId: "006d20000000002AAA",
      checkedIn: false
    });
  });
});
