import { describe, expect, test } from "bun:test";
import { formatBytesPair, formatShanghaiTime, resourceAdminView, resourceAvailabilityFor, resourcePollDelay, setsFromPayload, snapshotFromPayload } from "./resource_panel.ts";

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
    expect(view.needsPrepare).toBe(false);
    expect(JSON.stringify(view)).not.toContain("should-not-appear");
  });

  test("the server decision, current set and a usable fingerprint are all required", () => {
    const data = {
      set: "fixture", message: "上次准备已中断", can_prepare: true, state: "interrupted",
      confirmation_token: "a".repeat(64), missing: ["fixture.data"], downloaded_bytes: 50, total_bytes: 500,
      partials: [{ path: "fixture.data", state: "pending_verification", bytes: "100", total: "500" }],
    };
    const view = resourceAdminView(data, "fixture");
    expect(view.text).toContain("最近一次记录  50 B / 500 B");
    expect(view.text).toContain("本地分片  100 B / 500 B");
    expect(view.text).not.toContain(data.confirmation_token);
    expect(view.action).toContain("尝试续传");
    expect(snapshotFromPayload(data).needsPrepare).toBe(true);
    expect(resourceAdminView(data, "changed").action).toBe("");
    for (const override of [
      { state: "ready" }, { state: "download_disabled" }, { state: "source_missing" }, { state: "invalid" },
      { state: "downloading" }, { can_prepare: false }, { confirmation_token: "" }, { missing: [] }, { missing_sources: data.missing },
    ]) {
      expect(resourceAdminView({ ...data, ...override }, data.set).action).toBe("");
      expect(snapshotFromPayload({ ...data, ...override }).needsPrepare).toBe(false);
    }
    const restart = resourceAdminView({ ...data, partials: [{ path: "fixture.data", state: "restart" }] }, data.set);
    expect(restart.action).toBe("重新准备");
    expect(restart.text).toContain("需重新开始");

    const disabled = resourceAdminView({
      ...data, set: "protenix.v1", state: "download_disabled", can_prepare: false, missing_sources: [],
      message: "下载已关闭", guidance: "默认策略项为 cli_cfg.protenix.resources.download.download_enabled。修改服务配置后请重启对应的用户服务。",
    }, "protenix.v1");
    expect(disabled.text).toContain("cli_cfg.protenix.resources.download.download_enabled");
    expect(disabled.text).toContain("下载已关闭");
    expect(disabled.action).toBe("");
    expect(disabled.text).toContain("重启对应的用户服务");

    const sourceMissing = resourceAdminView({
      ...data, set: "pxdesign.preview", state: "source_missing", can_prepare: false, missing_sources: ["fixture.data"],
      message: "整组无法下载", guidance: "请发布方核实标记项的可信 URL 与 SHA256。",
    }, "pxdesign.preview");
    expect(sourceMissing.text).toContain("可信 URL 与 SHA256");
    expect(sourceMissing.text).toContain("缺少有效来源");
    expect(sourceMissing.action).toBe("");

    const blocked = resourceAdminView({
      ...data, state: "download_disabled", message: "缺少 2 项资源，其中 1 项没有有效来源，整组无法下载，下载已关闭",
      guidance: "请核对自定义清单", missing: ["first", "second"], missing_sources: ["second"], detail: "private error",
    }, "fixture");
    expect(blocked.text).toContain("整组无法下载");
    expect(blocked.text).toContain("[缺少有效来源] second");
    expect(blocked.text).toContain("请核对自定义清单");
    expect(blocked.text).not.toContain("private error");
    expect(blocked.text).not.toContain("显式开启");
    expect(blocked.action).toBe("");
  });

  test("format helpers stay readable", () => {
    expect(formatBytesPair(null, null)).toBe("—");
    expect(formatShanghaiTime("not-a-date")).toBe("not-a-date");
  });

  test("follows the CLI snapshot until the complete set is ready", () => {
    const payload = { set: "fixture", state: "archive_downloading", message: "准备中", progress_text: "[1/2] 下载归档  1 MiB / 8 MiB  12.5%  1 MiB/s  one.bin" };
    expect(resourceAdminView(payload, "fixture").text).toContain(payload.progress_text);
    expect(snapshotFromPayload(payload).bytes).toBe(payload.progress_text);
    expect(resourcePollDelay(payload)).toBe(1000);
    expect(resourcePollDelay({ ...payload, state: "file_ready" })).toBe(1000);
    expect(resourcePollDelay({ ...payload, state: "awaiting_confirmation", confirmation_token: "a".repeat(64), can_prepare: true, missing: ["one.bin"] })).toBe(5000);
    expect(resourcePollDelay({ ...payload, state: "ready" })).toBe(0);
  });

  test("the administrator sees the failed file without raw internal errors", () => {
    const view = resourceAdminView({
      set: "fixture", state: "invalid", message: "文件校验失败",
      invalid_file: "failed.data", detail: "internal error",
    }, "fixture");
    expect(view.text).toContain("failed.data");
    expect(view.text).not.toContain("internal error");
    expect(view.action).toBe("");
  });
});
