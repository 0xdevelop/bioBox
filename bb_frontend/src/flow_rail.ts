import type { FlowHub } from "./flow_events.ts";

// Visual language follows bb_test_ui/flow_debug.html hubs/fiber, and the full-window
// stage proportion of show_yeah MainStage. Labels are never scrambled. Packets only
// travel when a real hub newly lights.

export function mountFlowRail(canvas: HTMLCanvasElement, readHubs: () => FlowHub[]): () => void {
  let frame = 0;
  const packets: Array<{ from: number; to: number; start: number }> = [];
  let previous = "";

  const paint = (now: number) => {
    frame = requestAnimationFrame(paint);
    const context = canvas.getContext("2d");
    if (context === null) {
      return;
    }
    const wrap = canvas.parentElement;
    const width = Math.max(320, Math.floor(wrap?.clientWidth || canvas.clientWidth || 1100));
    const height = 150;
    const dpr = Math.min(window.devicePixelRatio || 1, 2);
    if (canvas.width !== Math.round(width * dpr) || canvas.height !== Math.round(height * dpr)) {
      canvas.width = Math.round(width * dpr);
      canvas.height = Math.round(height * dpr);
    }
    canvas.style.width = `${width}px`;
    canvas.style.height = `${height}px`;
    const hubs = readHubs();
    const key = hubs.map((hub) => `${hub.id}:${hub.lit}:${hub.kind}`).join("|");
    if (key !== previous) {
      if (previous !== "") {
        const prevLit = previous.split("|").map((part) => part.endsWith("true:ok") || part.endsWith("true:wait") || part.endsWith("true:err"));
        for (let i = 1; i < hubs.length; i += 1) {
          if (hubs[i].lit && !prevLit[i]) {
            packets.push({ from: Math.max(0, i - 1), to: i, start: now });
          }
        }
      }
      previous = key;
    }
    context.setTransform(dpr, 0, 0, dpr, 0, 0);
    context.clearRect(0, 0, width, height);
    context.fillStyle = "#05080f";
    context.fillRect(0, 0, width, height);
    const pad = 48;
    const pts = hubs.map((_, i) => ({
      x: pad + (i * (width - pad * 2)) / Math.max(hubs.length - 1, 1),
      y: 58,
    }));
    for (let i = 1; i < pts.length; i += 1) {
      const a = pts[i - 1];
      const b = pts[i];
      context.beginPath();
      context.moveTo(a.x, a.y);
      context.quadraticCurveTo((a.x + b.x) / 2, a.y - 24, b.x, b.y);
      const lit = hubs[i - 1].lit && hubs[i].lit;
      context.strokeStyle = lit ? "rgba(94,234,212,0.45)" : "rgba(125,211,252,0.18)";
      context.lineWidth = 2;
      context.stroke();
    }
    const reduce = window.matchMedia("(prefers-reduced-motion: reduce)").matches;
    for (const pkt of packets.filter((item) => now - item.start < 520)) {
      if (reduce) {
        continue;
      }
      const a = pts[pkt.from];
      const b = pts[pkt.to];
      const u = Math.max(0, Math.min(1, (now - pkt.start) / 480));
      const inv = 1 - u;
      const mx = (a.x + b.x) / 2;
      const my = a.y - 24;
      const x = inv * inv * a.x + 2 * inv * u * mx + u * u * b.x;
      const y = inv * inv * a.y + 2 * inv * u * my + u * u * b.y;
      context.beginPath();
      context.fillStyle = "#5eead4";
      context.arc(x, y, 4, 0, Math.PI * 2);
      context.fill();
    }
    hubs.forEach((hub, i) => {
      const p = pts[i];
      const color = hub.kind === "err" ? "#fb7185" : (hub.kind === "wait" ? "#fbbf24" : (hub.lit ? "#34d399" : "rgba(125,211,252,0.35)"));
      context.beginPath();
      context.strokeStyle = color;
      context.lineWidth = hub.lit ? 1.8 : 1;
      context.arc(p.x, p.y, 14, 0, Math.PI * 2);
      context.stroke();
      context.beginPath();
      context.fillStyle = color;
      context.globalAlpha = hub.lit ? 0.9 : 0.35;
      context.arc(p.x, p.y, 3.5, 0, Math.PI * 2);
      context.fill();
      context.globalAlpha = 1;
      context.fillStyle = hub.lit ? "#e7f2ff" : "#8aa0b8";
      context.font = "12px ui-sans-serif, sans-serif";
      context.textAlign = "center";
      context.fillText(hub.title, p.x, p.y + 32);
    });
  };

  frame = requestAnimationFrame(paint);
  return () => cancelAnimationFrame(frame);
}
