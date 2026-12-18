import { describe, expect, test } from "bun:test";
import { formatBytesPair, formatShanghaiTime, resourceAvailabilityFor, setsFromPayload, snapshotFromPayload } from "./resource_panel.ts";

describe("resource panel mapping", () => {
  test("only a single consistent ready entry enables its own submission", () => {
    const ready = { set: "protenix.v1", available: true, runtime_state: "ready", resource_state: "ready", message: "检查通过" };
    const blocked = { set: "pxdesign.preview", available: false, message: "缺少资源", confirmation_token: "private", detail: "/private/path" };
    const payload = { sets: [ready, blocked] };
    expect(resourceAvailabilityFor(payload, ready.set).available).toBe(true);
    expect(resourceAvailabilityFor(payload, blocked.set)).toEqual({ available: false, message: "缺少资源" });
    for (const sets of [null, [], [blocked], [ready, ready], [{ ...ready, available: "true" }], [{ ...ready, runtime_state: "unknown" }], [{ ...ready, resource_state: "invalid" }]]) {
      expect(resourceAvailabilityFor({ sets }, ready.set).available).toBe(false);
    }
  });

  test("setsFromPayload only keeps enabled id strings", () => {
    expect(setsFromPayload({ sets: ["protenix", "pxdesign", 1, ""] })).toEqual(["protenix", "pxdesign"]);
    expect(setsFromPayload({})).toEqual([]);
  });

  test("snapshot is compact and never leaks the confirmation token", () => {
    const view = snapshotFromPayload({
      set: "protenix",
      state: "awaiting_confirmation",
      file: 0,
      downloaded_bytes: 1536,
      total_bytes: 1048576,
      updated_at: "2026-12-02T02:53:59Z",
      confirmation_token: "should-not-appear",
    });
    expect(view.set).toBe("protenix");
    expect(view.state).toBe("awaiting_confirmation");
    expect(view.file).toBe("0");
    expect(view.bytes).toBe("1.5 KiB / 1 MiB");
    expect(view.updatedAt).toBe("2026-12-02 10:53:59");
    expect(view.needsPrepare).toBe(true);
    expect(JSON.stringify(view)).not.toContain("should-not-appear");
  });

  test("format helpers stay readable", () => {
    expect(formatBytesPair(null, null)).toBe("—");
    expect(formatShanghaiTime("not-a-date")).toBe("not-a-date");
  });
});
