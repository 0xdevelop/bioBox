import type { SceneThemeName } from "./types.ts";

export type ScenePalette = {
  name: SceneThemeName;
  dark: boolean;
  bg: string;
  panel: string;
  line: string;
  hi: string;
  hot: string;
  text: string;
  dim: string;
  hair: string;
  mute: string;
  wait: string;
  err: string;
  font: string;
};

export const scenePalettes: Record<SceneThemeName, ScenePalette> = {
  dark: {
    name: "dark",
    dark: true,
    bg: "#030605",
    panel: "#06100c",
    line: "#34d996",
    hi: "#e6fff4",
    hot: "#3dffa6",
    text: "#a6efcf",
    dim: "#3d8f6f",
    hair: "#143327",
    mute: "#4c9f7f",
    wait: "#ffc857",
    err: "#ff7a6e",
    font: '"JetBrains Mono", "IBM Plex Mono", "Noto Sans SC", ui-monospace, monospace',
  },
  light: {
    name: "light",
    dark: false,
    bg: "#eeede8",
    panel: "#f6f5f1",
    line: "#151515",
    hi: "#000000",
    hot: "#111111",
    text: "#1a1a1a",
    dim: "#7d7c77",
    hair: "#d2d0c9",
    mute: "#86857f",
    wait: "#8a5a00",
    err: "#9b1c1c",
    font: '"JetBrains Mono", "IBM Plex Mono", "Noto Sans SC", ui-monospace, monospace',
  },
};

export function scenePalette(name: SceneThemeName): ScenePalette {
  return scenePalettes[name];
}
