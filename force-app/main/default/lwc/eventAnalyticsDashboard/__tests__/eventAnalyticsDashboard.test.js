import { createElement } from "@lwc/engine-dom";
import EventAnalyticsDashboard from "c/eventAnalyticsDashboard";
import getDashboardData from "@salesforce/apex/EventAnalyticsService.getDashboardData";

jest.mock(
  "@salesforce/apex/EventAnalyticsService.getDashboardData",
  () => {
    const { createApexTestWireAdapter } = require("@salesforce/sfdx-lwc-jest");
    return { default: createApexTestWireAdapter(jest.fn()) };
  },
  { virtual: true }
);

async function flushMicrotasks() {
  await Promise.resolve();
  await Promise.resolve();
}

describe("c-event-analytics-dashboard", () => {
  afterEach(() => {
    while (document.body.firstChild) {
      document.body.removeChild(document.body.firstChild);
    }
    jest.clearAllMocks();
  });

  it("renders KPI totals, event utilization rows, and lead source conversion rates", async () => {
    const element = createElement("c-event-analytics-dashboard", {
      is: EventAnalyticsDashboard
    });
    document.body.appendChild(element);

    getDashboardData.emit({
      totalRevenue: 4500,
      totalRefunded: 500,
      paidRegistrations: 9,
      confirmedSeats: 12,
      checkedInCount: 5,
      pendingPayments: 2,
      pendingVipApprovals: 1,
      events: [
        {
          eventId: "01td20000000020AAA",
          name: "CloudMeet Summit",
          ticketPrice: 500,
          filledPercent: 40,
          remainingSeats: 30,
          maxSeats: 50,
          confirmedCount: 12,
          checkedInCount: 5
        },
        {
          eventId: "01td20000000021AAA",
          name: "Community Meetup",
          ticketPrice: 0,
          filledPercent: 20,
          remainingSeats: 40,
          maxSeats: 50,
          confirmedCount: 10,
          checkedInCount: 4
        }
      ],
      leadSources: [
        { source: "Event Registration", leadCount: 10, convertedCount: 8 }
      ]
    });
    await flushMicrotasks();

    const kpiValues = Array.from(
      element.shadowRoot.querySelectorAll(".kpi-value")
    ).map((node) => node.textContent);
    expect(kpiValues).toEqual(["₹4,500", "12", "2", "1"]);

    const rows = element.shadowRoot.querySelectorAll("tbody tr");
    expect(rows).toHaveLength(3);
    expect(rows[1].textContent).toContain("Free");
    expect(rows[2].textContent).toContain("80%");
  });

  it("shows error banner when dashboard wire fails", async () => {
    const element = createElement("c-event-analytics-dashboard", {
      is: EventAnalyticsDashboard
    });
    document.body.appendChild(element);

    getDashboardData.error({ message: "Access denied" });
    await flushMicrotasks();

    const alert = element.shadowRoot.querySelector(".slds-alert_error");
    expect(alert).not.toBeNull();
    expect(alert.textContent).toContain("Unable to load analytics data.");
  });
});
