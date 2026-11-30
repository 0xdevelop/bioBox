import { expect, test } from "bun:test";
import { planSubmit, withOfficialRuntimeArgs } from "./submit_args.ts";

test("json object or array is submitted as input_data", () => {
  expect(planSubmit('{"name":"ten_alanine"}')).toEqual({
    kind: "input_data",
    args: { input_data: { name: "ten_alanine" } },
  });
  const planned = planSubmit('[{"name":"ten_alanine"}]');
  expect(planned.kind).toBe("input_data");
  if (planned.kind === "input_data") {
    expect(planned.args.input_data).toEqual([{ name: "ten_alanine" }]);
  }
});

test("yaml or invalid json is rejected instead of uploading a server path", () => {
  expect(planSubmit("name: src\n").kind).toBe("invalid");
  expect(planSubmit("").kind).toBe("invalid");
});

test("official runtime args default use_msa to false without overriding a provided value", () => {
  expect(withOfficialRuntimeArgs({ input_data: { name: "ten_alanine" } })).toEqual({
    input_data: { name: "ten_alanine" },
    use_msa: false,
  });
  expect(withOfficialRuntimeArgs({ input_data: { name: "x" }, use_msa: true })).toEqual({
    input_data: { name: "x" },
    use_msa: true,
  });
});
