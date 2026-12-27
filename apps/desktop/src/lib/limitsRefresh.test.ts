import { describe, expect, it } from "vitest";
import { CADENCE_MS, refreshedElsewhere, refreshSentence } from "./limitsRefresh";

const now = Date.parse("2026-12-28T10:00:00Z");
const ago = (ms: number) => new Date(now - ms).toISOString();

describe("refreshedElsewhere", () => {
  it("skips the app's check when the background refresher checked within the cadence", () => {
    expect(refreshedElsewhere({ at: ago(60_000), by: "background" }, now)).toBe(true);
    expect(refreshedElsewhere({ at: ago(60_000), by: "command" }, now)).toBe(true);
  });

  it("checks again once the cadence has passed", () => {
    expect(refreshedElsewhere({ at: ago(CADENCE_MS), by: "background" }, now)).toBe(false);
    expect(refreshedElsewhere({ at: ago(CADENCE_MS + 1), by: "background" }, now)).toBe(false);
  });

  it("never skips for its own refresh, a missing record or a time in the future", () => {
    expect(refreshedElsewhere({ at: ago(10_000), by: "app" }, now)).toBe(false);
    expect(refreshedElsewhere(undefined, now)).toBe(false);
    expect(refreshedElsewhere({ at: ago(-60_000), by: "background" }, now)).toBe(false);
    expect(refreshedElsewhere({ at: "not a date", by: "background" }, now)).toBe(false);
  });
});

describe("refreshSentence", () => {
  const rel = () => "2m ago";
  it("says when and by what, and names accounts that did not refresh", () => {
    expect(refreshSentence({ at: ago(120_000), by: "background", problems: { w: "signed-out", p: "rate-limited" } }, { w: "Work", p: "Personal" }, rel))
      .toBe("Limits refreshed 2m ago by the background refresher. Rate limited: Personal. Signed out: Work.");
    expect(refreshSentence({ at: ago(120_000), by: "app" }, {}, rel)).toBe("Limits refreshed 2m ago by this app.");
  });

  it("says when limits were never refreshed", () => {
    expect(refreshSentence(undefined, {}, rel)).toBe("Limits have not been refreshed on this computer yet.");
  });
});
