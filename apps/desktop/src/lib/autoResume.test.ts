import { describe, expect, it } from "vitest";
import { resumesAutomatically, resumesDueChats } from "./autoResume";

describe("resumesDueChats", () => {
  it("resumes due chats when only Orca is on", () => {
    expect(resumesDueChats({ resumeChats: true, herdrOn: false, orcaOn: true })).toBe(true);
  });

  it("resumes due chats when only Herdr is on", () => {
    expect(resumesDueChats({ resumeChats: true, herdrOn: true, orcaOn: false })).toBe(true);
  });

  it("leaves due chats alone with neither Herdr nor Orca on", () => {
    expect(resumesDueChats({ resumeChats: true, herdrOn: false, orcaOn: false })).toBe(false);
  });

  it("leaves due chats alone when resuming is off", () => {
    expect(resumesDueChats({ resumeChats: false, herdrOn: true, orcaOn: true })).toBe(false);
  });

  it("agrees with the setting the app offers on Linux", () => {
    for (const herdrOn of [false, true]) for (const orcaOn of [false, true]) for (const resumeChats of [false, true]) {
      const h = { resumeChats, herdrOn, orcaOn };
      expect(resumesDueChats(h)).toBe(resumesAutomatically({ ...h, linux: true }));
    }
  });
});

describe("resumesAutomatically", () => {
  it("is on outside Linux whenever resuming is on", () => {
    expect(resumesAutomatically({ resumeChats: true, herdrOn: false, orcaOn: false, linux: false })).toBe(true);
    expect(resumesAutomatically({ resumeChats: false, herdrOn: true, orcaOn: true, linux: false })).toBe(false);
  });
});
