import { parseStructureText, backboneLinks } from "../structure_parse.ts";
import { createStructureStage, parseSecondaryRecords, type StructureSnapshot } from "../structure_stage.ts";
import { DEFAULT_CARTOON_STYLE } from "@biobox/structure-cartoon";
import { mountSceneStage, type StageHandle } from "./stage.ts";
import { fitDomTextBox } from "./wrap_text.ts";
import { scenePalette } from "./theme.ts";
import type { SceneState, SceneThemeName } from "./types.ts";
import { emptySceneState } from "./types.ts";
import { flowDestinationHubId, wiringActive } from "./source_link.ts";

export type DispatchScene = {
  setState: (state: SceneState) => void;
  state: () => SceneState;
  showStructure: (text: string, label: string) => { atomCount: number };
  clearStructure: () => void;
  resetView: () => void;
  fps: () => number;
  dispose: () => void;
};

export function mountDispatchScene(
  root: HTMLElement,
  nucleus: HTMLElement,
  canvas: HTMLCanvasElement,
  hooks: { onSelectSpectrum?: (path: string, taskId: string) => void; onError?: (message: string) => void },
): DispatchScene {
  let current = emptySceneState("dark");
  const titleEl = root.querySelector<HTMLElement>(".scene-title h1");
  const sourceTitle = (titleEl?.textContent ?? "").replace(/\s+/g, " ").trim();
  const fitTitle = () => {
    if (titleEl === null || sourceTitle === "") {
      return;
    }
    const brand = root.querySelector<HTMLElement>(".scene-brand");
    const box = root.getBoundingClientRect();
    const brandW = brand?.getBoundingClientRect().width ?? box.width;
    const aspect = box.width / Math.max(1, box.height);
    const maxFont = Math.min(36, Math.max(20, box.width * 0.022));
    fitDomTextBox(titleEl, sourceTitle, Math.max(80, brandW), {
      maxFont,
      minFont: 16,
      lineHeight: 1.15,
      maxLines: aspect < 1.35 ? 3 : 2,
    });
    void root.offsetHeight;
  };
  const stage: StageHandle = mountSceneStage(canvas, () => current, { syncLayout: fitTitle });
  if (hooks.onSelectSpectrum) {
    stage.setOnSelect(hooks.onSelectSpectrum);
  }
  const onError = hooks.onError ?? (() => undefined);
  let structure = createNucleus(nucleus, current.theme, onError);
  let layoutTimer = 0;
  let lastText = "";
  let lastLabel = "";
  const placeNucleus = () => {
    const box = stage.nucleus();
    const size = Math.max(120, Math.floor(box.r * 2));
    nucleus.style.width = `${size}px`;
    nucleus.style.height = `${size}px`;
    nucleus.style.left = `${Math.round(box.x - size / 2)}px`;
    nucleus.style.top = `${Math.round(box.y - size / 2)}px`;
  };
  const tickPlace = () => {
    placeNucleus();
    layoutTimer = requestAnimationFrame(tickPlace);
  };
  tickPlace();
  fitTitle();
  const titleObs = new ResizeObserver(() => fitTitle());
  titleObs.observe(root);

  const applyStructure = (text: string, label: string): { atomCount: number } => {
    const atoms = parseStructureText(text);
    if (atoms.length === 0) {
      lastText = "";
      lastLabel = "";
      structure.clear();
      nucleus.classList.add("is-empty");
      structure.setVisible(false);
      return { atomCount: 0 };
    }
    const backbone = backboneLinks(atoms);
    const indexes = new Map(atoms.map((atom, index) => [atom, index] as const));
    const snapshot: StructureSnapshot = {
      atoms,
      links: backbone.links.map(([a, b]) => [indexes.get(a) ?? -1, indexes.get(b) ?? -1]),
      colors: atoms.map(() => "#9feaca"),
      traceIndices: backbone.ca.map((atom) => indexes.get(atom) ?? -1),
      label,
      rotating: true,
      representation: "cartoon",
      atomLayerEnabled: false,
      colorMode: "ss",
      secondaryRecords: parseSecondaryRecords(text),
    };
    lastText = text;
    lastLabel = label;
    structure.update(snapshot);
    nucleus.classList.remove("is-empty");
    structure.setVisible(true);
    return { atomCount: atoms.length };
  };

  return {
    setState(state) {
      if (state.theme !== current.theme) {
        structure.dispose();
        structure = createNucleus(nucleus, state.theme, onError);
        if (lastText !== "") {
          applyStructure(lastText, lastLabel);
        }
      }
      current = state;
      const empty = state.structure === null;
      nucleus.classList.toggle("is-empty", empty);
      structure.setVisible(!empty);
      document.documentElement.dataset.sceneTheme = state.theme;
      root.dataset.mode = state.mode;
      root.dataset.wiring = wiringActive(state) ? flowDestinationHubId(state) : "";
      root.dataset.sourceCount = String(state.sources.length);
      root.dataset.sourceLabels = state.sources.map((item) => item.label).join("|");
    },
    state: () => current,
    showStructure: applyStructure,
    clearStructure() {
      lastText = "";
      lastLabel = "";
      structure.clear();
      nucleus.classList.add("is-empty");
      structure.setVisible(false);
    },
    resetView() {
      structure.reset();
    },
    fps: () => stage.fps(),
    dispose() {
      cancelAnimationFrame(layoutTimer);
      titleObs.disconnect();
      stage.dispose();
      structure.dispose();
    },
  };
}

function createNucleus(host: HTMLElement, theme: SceneThemeName, onError: (message: string) => void) {
  const palette = scenePalette(theme);
  const thick = {
    ...DEFAULT_CARTOON_STYLE,
    coilRadius: 0.85,
    helixWidth: 3.1,
    helixThickness: 0.95,
    strandWidth: 3.1,
    strandThickness: 1.05,
    arrowWidth: 4.4,
  };
  return createStructureStage(host, onError, {
    bloom: true,
    decorations: false,
    background: palette.dark ? "#030a0e" : "#eeede8",
    alpha: false,
    cameraDistance: 22,
    displayFill: 0.78,
    cartoonStyle: thick,
    bloomStrength: 1.15,
    ribbonEmissive: palette.dark ? "#145c42" : "#1a6b4e",
  });
}
