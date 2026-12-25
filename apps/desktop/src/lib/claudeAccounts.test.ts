import { describe, expect, it } from "vitest";
import { accountLine, accountsSummary, nextAccount } from "./claudeAccounts";
import type { DelegateClaudeAccount } from "./types";

const acct = (o: Partial<DelegateClaudeAccount>): DelegateClaudeAccount => ({
  id: "a", name: "A", on: false, cap: 70, available: false, why: "Off", runs7Days: 0, failures7Days: 0, ...o,
});

describe("Claude accounts list", () => {
  it("says an account is off, and how much it used, until it is switched on", () => {
    expect(accountLine(acct({ used: 12.4 }))).toBe("Off · 12% used · no runs this week");
    expect(accountLine(acct({}))).toBe("Off · Limit not known · no runs this week");
  });

  it("says why a switched-on account is skipped", () => {
    expect(accountLine(acct({ on: true, used: 80, why: "At its cap: 80% used of 70%", runs7Days: 1 })))
      .toBe("At its cap: 80% used of 70% · 1 run this week");
    expect(accountLine(acct({ on: true, available: true, used: 10, runs7Days: 3, failures7Days: 1 })))
      .toBe("Available · 3 runs this week (1 failed)");
  });

  it("names the account with the most limit left as next, never one that is off or unknown", () => {
    const list = [
      acct({ id: "x", name: "X", on: true, available: true, used: 40 }),
      acct({ id: "y", name: "Y", on: true, available: true, used: 20 }),
      acct({ id: "z", name: "Z", on: false, available: false, used: 1 }),
      acct({ id: "u", name: "U", on: true, available: false }),
    ];
    expect(nextAccount(list)?.id).toBe("y");
    expect(accountsSummary(list, false)).toBe("The next delegated run goes to Y.");
    expect(accountsSummary(list, true)).toContain("paused");
    expect(accountsSummary([acct({})], false)).toContain("go to the providers");
    expect(accountsSummary([acct({ on: true })], false)).toContain("No switched-on account is under its cap");
  });
});
