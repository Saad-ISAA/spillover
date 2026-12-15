import { describe, expect, it } from "vitest";
import { span } from "./gateway";

describe("gateway uptime", () => {
  it("reads like the command line's", () => {
    expect([-3, 42, 300, 11_400, 187_200].map(span)).toEqual(["0s", "42s", "5m", "3h 10m", "2d 4h"]);
  });
});
