export type MeasuredLine = {
  text: string;
  width: number;
};

export type FittedText = {
  fontSize: number;
  lines: MeasuredLine[];
};

export type FitBox = {
  width: number;
  height: number;
};

export type FitTextOptions = {
  maxFont: number;
  minFont: number;
  lineHeight: number;
  maxLines?: number;
};

const BREAK_RE = /[ \t/\\\-_,.;:：、]/;

export function wrapPlainText(measure: (text: string) => number, text: string, maxWidth: number, maxLines: number): MeasuredLine[] {
  const width = Math.max(1, maxWidth);
  const limit = Math.max(1, maxLines);
  const tokens = splitTokens(text);
  const lines: string[] = [];
  let current = "";
  const flush = () => {
    if (current !== "") {
      lines.push(current);
      current = "";
    }
  };
  for (const token of tokens) {
    const next = current + token;
    if (current !== "" && measure(next) > width) {
      flush();
      if (lines.length >= limit) {
        break;
      }
    }
    if (measure(token) > width && token.trim() !== "") {
      flush();
      const pieces = breakLongToken(measure, token, width);
      for (let i = 0; i < pieces.length; i += 1) {
        if (lines.length >= limit) {
          break;
        }
        if (i < pieces.length - 1) {
          lines.push(pieces[i]);
        } else if (lines.length < limit) {
          current = pieces[i];
        }
      }
      continue;
    }
    if (lines.length >= limit) {
      break;
    }
    current = current === "" ? token.replace(/^\s+/, "") : current + token;
  }
  flush();
  if (lines.length === 0 && text !== "") {
    lines.push(text);
  }
  if (lines.length > limit) {
    lines.length = limit;
  }
  if (lines.length === limit) {
    const last = lines[limit - 1];
    if (measure(last) > width || leftoverTokens(tokens, lines)) {
      lines[limit - 1] = ellipsize(measure, last, width);
    }
  }
  return lines.map((line) => ({ text: line, width: measure(line) }));
}

export function fitWrappedText(measureAt: (fontSize: number, text: string) => number, text: string, box: FitBox, options: FitTextOptions): FittedText {
  const raw = text.replace(/\s+/g, " ").trim();
  if (raw === "") {
    return { fontSize: options.minFont, lines: [] };
  }
  const maxFont = Math.max(options.minFont, options.maxFont);
  const minFont = Math.min(options.minFont, maxFont);
  const lineHeight = Math.max(1, options.lineHeight);
  const byHeight = Math.max(1, Math.floor(box.height / Math.max(8, minFont * lineHeight)));
  const maxLines = Math.max(1, Math.min(options.maxLines ?? byHeight, byHeight));
  for (let size = maxFont; size >= minFont; size -= 1) {
    const measure = (value: string) => measureAt(size, value);
    const lines = wrapPlainText(measure, raw, box.width, maxLines);
    const fitsWidth = lines.every((line) => line.width <= box.width + 0.5);
    const fitsHeight = lines.length * size * lineHeight <= box.height + 0.5;
    if (fitsWidth && fitsHeight) {
      return { fontSize: size, lines };
    }
  }
  const measure = (value: string) => measureAt(minFont, value);
  const lines = wrapPlainText(measure, raw, box.width, maxLines);
  return { fontSize: minFont, lines };
}

export function fitDomTextBox(el: HTMLElement, raw: string, boxWidth: number, options: FitTextOptions): FittedText {
  const source = raw.replace(/\s+/g, " ").trim();
  const canvas = document.createElement("canvas");
  const ctx = canvas.getContext("2d");
  const family = readFontFamily(el);
  const weight = readFontWeight(el);
  const aspectHeight = Math.max(options.minFont * options.lineHeight, options.maxFont * options.lineHeight * (options.maxLines ?? 2));
  const fitted = fitWrappedText(
    (size, value) => {
      if (ctx === null) {
        return value.length * size * 0.62;
      }
      ctx.font = `${weight} ${size}px ${family}`;
      return ctx.measureText(value).width;
    },
    source,
    { width: Math.max(8, boxWidth), height: aspectHeight },
    options,
  );
  el.style.fontSize = `${fitted.fontSize}px`;
  el.style.whiteSpace = "pre-line";
  el.style.lineHeight = String(options.lineHeight);
  el.textContent = fitted.lines.map((line) => line.text).join("\n");
  return fitted;
}

function readFontFamily(el: HTMLElement): string {
  try {
    return getComputedStyle(el).fontFamily || "sans-serif";
  } catch {
    return "sans-serif";
  }
}

function readFontWeight(el: HTMLElement): string {
  try {
    return getComputedStyle(el).fontWeight || "800";
  } catch {
    return "800";
  }
}

function splitTokens(text: string): string[] {
  const tokens: string[] = [];
  let buf = "";
  for (const ch of text) {
    buf += ch;
    if (BREAK_RE.test(ch)) {
      tokens.push(buf);
      buf = "";
    }
  }
  if (buf !== "") {
    tokens.push(buf);
  }
  return tokens;
}

function breakLongToken(measure: (text: string) => number, token: string, maxWidth: number): string[] {
  const pieces: string[] = [];
  let rest = token;
  while (rest.length > 0) {
    if (measure(rest) <= maxWidth) {
      pieces.push(rest);
      break;
    }
    let take = 1;
    while (take < rest.length && measure(rest.slice(0, take + 1)) <= maxWidth) {
      take += 1;
    }
    pieces.push(rest.slice(0, take));
    rest = rest.slice(take);
  }
  return pieces;
}

function leftoverTokens(tokens: string[], lines: string[]): boolean {
  return tokens.join("").trim().length > lines.join("").replace(/…$/u, "").trim().length + 1;
}

function ellipsize(measure: (text: string) => number, text: string, maxWidth: number): string {
  if (measure(text) <= maxWidth) {
    return text;
  }
  const mark = "…";
  let lo = 0;
  let hi = text.length;
  while (lo < hi) {
    const mid = Math.ceil((lo + hi) / 2);
    if (measure(`${text.slice(0, mid).trimEnd()}${mark}`) <= maxWidth) {
      lo = mid;
    } else {
      hi = mid - 1;
    }
  }
  if (lo <= 0) {
    return mark;
  }
  return `${text.slice(0, lo).trimEnd()}${mark}`;
}
