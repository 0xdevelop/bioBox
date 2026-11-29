export type JobName = "protenix" | "pxdesign";

export type SubmitPlan =
  | { kind: "input_data"; args: Record<string, unknown> }
  | { kind: "path" };

export function planSubmit(fileText: string): SubmitPlan {
  try {
    const data: unknown = JSON.parse(fileText);
    if (typeof data === "object" && data !== null) {
      return { kind: "input_data", args: { input_data: data } };
    }
  } catch {
    // YAML or invalid JSON keeps the /cli-input path compatibility.
  }
  return { kind: "path" };
}

// Official managed runtime requires an explicit use_msa=false. Do not invent other flags.
export function withOfficialRuntimeArgs(args: Record<string, unknown>): Record<string, unknown> {
  if (!Object.prototype.hasOwnProperty.call(args, "use_msa")) {
    return { ...args, use_msa: false };
  }
  return args;
}
