import { describe, expect, it } from "vitest";
import { orcaChangeResult } from "./orca";

const report = (outcome: string, message: string) => JSON.stringify({ outcome, message, installed: true, on: false });

describe("orcaChangeResult", () => {
  it("is done when the change ran", () => {
    const r = orcaChangeResult({ ok: true, code: 0, stdout: report("on", "Orca's chats now start through Spillover's claude"), stderr: "" });
    expect(r.kind).toBe("done");
  });

  it("asks before forcing when agents work (exit 3)", () => {
    const r = orcaChangeResult({ ok: false, code: 3, stdout: report("busy", "An Orca agent is working"), stderr: "" });
    expect(r).toEqual({ kind: "needsForce", message: "An Orca agent is working" });
  });

  it("shows other refusals (exit 4) as refusals, not crashes", () => {
    const r = orcaChangeResult({ ok: false, code: 4, stdout: report("refused", "Another spillover orca on or off is running."), stderr: "" });
    expect(r).toEqual({ kind: "refused", message: "Another spillover orca on or off is running." });
  });

  it("reports a real failure from stderr", () => {
    const r = orcaChangeResult({ ok: false, code: 1, stdout: "", stderr: "error: The change could not be undone" });
    expect(r).toEqual({ kind: "failed", message: "The change could not be undone" });
  });

  it("never reads a refusal exit without a report as success", () => {
    const r = orcaChangeResult({ ok: false, code: 3, stdout: "", stderr: "" });
    expect(r.kind).toBe("failed");
  });
});
