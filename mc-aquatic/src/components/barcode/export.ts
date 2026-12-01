"use client";
import JsBarcode from "jsbarcode";

export interface LabelData {
  code: string;
  title: string;
  subtitle?: string;
  org?: string;
}

export const LABEL_SIZES = {
  "2x1": { w: 2, h: 1, label: '2" × 1" (Dymo / Zebra small)' },
  "3x2": { w: 3, h: 2, label: '3" × 2" (asset tag)' },
  "4x6": { w: 4, h: 6, label: '4" × 6" (shipping)' },
} as const;
export type LabelSize = keyof typeof LABEL_SIZES;

function fit(ctx: CanvasRenderingContext2D, text: string, max: number) {
  if (ctx.measureText(text).width <= max) return text;
  let t = text;
  while (t.length > 3 && ctx.measureText(t + "…").width > max) t = t.slice(0, -1);
  return t + "…";
}

/**
 * Draw one label onto a canvas at the given DPI.
 *
 * Layout is computed top-down so every element is guaranteed to fit inside the
 * label: text rows get fixed fractions of the label height, and the barcode bars
 * fill exactly the space that is left (never more). Bar module width is an integer
 * number of pixels so the barcode stays crisp and scannable.
 */
export function renderLabelCanvas(data: LabelData, size: LabelSize = "2x1", dpi = 300): HTMLCanvasElement {
  const { w, h } = LABEL_SIZES[size];
  const W = Math.round(w * dpi);
  const H = Math.round(h * dpi);
  const canvas = document.createElement("canvas");
  canvas.width = W;
  canvas.height = H;
  const ctx = canvas.getContext("2d")!;
  ctx.fillStyle = "#fff";
  ctx.fillRect(0, 0, W, H);

  // Safe margin: 0.08" on every side (printers rarely print to the very edge)
  const pad = Math.round(dpi * 0.08);
  const innerW = W - pad * 2;
  const innerH = H - pad * 2;

  // Row heights scale with the smaller label dimension so 2x1 and 4x6 both look right
  const unit = Math.min(w, h * 2) * dpi; // 2x1 → 600, 3x2 → 900, 4x6 → 1200
  const titlePx = Math.max(18, Math.round(unit * 0.05));
  const subPx = Math.max(14, Math.round(titlePx * 0.78));
  const codePx = Math.max(16, Math.round(titlePx * 0.9));
  const orgPx = Math.max(12, Math.round(subPx * 0.85));
  const gap = Math.max(3, Math.round(titlePx * 0.25));

  let y = pad;
  ctx.fillStyle = "#111";
  ctx.textBaseline = "top";

  ctx.font = `bold ${titlePx}px Arial, sans-serif`;
  ctx.fillText(fit(ctx, data.title, innerW), pad, y);
  y += titlePx + gap;

  if (data.subtitle) {
    ctx.font = `${subPx}px Arial, sans-serif`;
    ctx.fillStyle = "#333";
    ctx.fillText(fit(ctx, data.subtitle, innerW), pad, y);
    y += subPx + gap;
  }

  // Reserve the bottom rows: human-readable code, then optional organization line
  const bottomReserve = codePx + gap + (data.org ? orgPx + gap : 0);
  const barTop = y + gap;
  const barH = Math.max(10, pad + innerH - bottomReserve - barTop);

  // Measure modules at 1px per module, then choose the largest integer width that fits
  const probe = document.createElement("canvas");
  JsBarcode(probe, data.code, { format: "CODE128", width: 1, height: 10, displayValue: false, margin: 0 });
  const modules = probe.width;
  const moduleW = Math.max(1, Math.floor(innerW / modules));
  const bars = document.createElement("canvas");
  JsBarcode(bars, data.code, { format: "CODE128", width: moduleW, height: barH, displayValue: false, margin: 0, background: "#ffffff", lineColor: "#000000" });
  const drawW = Math.min(bars.width, innerW); // only shrinks if one module per px still doesn't fit
  ctx.imageSmoothingEnabled = false;
  ctx.drawImage(bars, pad + (innerW - drawW) / 2, barTop, drawW, barH);

  // Human-readable code under the bars
  let ty = barTop + barH + gap;
  ctx.fillStyle = "#000";
  ctx.font = `bold ${codePx}px "Courier New", monospace`;
  ctx.textAlign = "center";
  ctx.fillText(fit(ctx, data.code, innerW), W / 2, ty);
  ty += codePx + gap;

  if (data.org) {
    ctx.font = `${orgPx}px Arial, sans-serif`;
    ctx.fillStyle = "#555";
    ctx.fillText(fit(ctx, data.org, innerW), W / 2, ty);
  }
  ctx.textAlign = "left";
  return canvas;
}

export function downloadPNG(data: LabelData, size: LabelSize = "2x1") {
  const canvas = renderLabelCanvas(data, size);
  const a = document.createElement("a");
  a.href = canvas.toDataURL("image/png");
  a.download = `${data.code}.png`;
  a.click();
}

/** Build the label PDF: one label per page sized exactly to the stock (thermal), or a Letter sheet grid. */
export async function buildLabelsPDF(labels: LabelData[], size: LabelSize = "2x1", layout: "roll" | "sheet" = "roll") {
  const { jsPDF } = await import("jspdf");
  const { w, h } = LABEL_SIZES[size];
  const orientation = w > h ? "landscape" : "portrait";
  if (layout === "roll") {
    const doc = new jsPDF({ unit: "in", format: [w, h], orientation });
    labels.forEach((l, i) => {
      if (i > 0) doc.addPage([w, h], orientation);
      doc.addImage(renderLabelCanvas(l, size).toDataURL("image/png"), "PNG", 0, 0, w, h);
    });
    return doc;
  }
  // Letter sheet grid with 0.5" margins and 0.125" gutters; labels never cross a page edge
  const doc = new jsPDF({ unit: "in", format: "letter" });
  const margin = 0.5;
  const gap = 0.125;
  const cols = Math.max(1, Math.floor((8.5 - margin * 2 + gap) / (w + gap)));
  const rows = Math.max(1, Math.floor((11 - margin * 2 + gap) / (h + gap)));
  labels.forEach((l, i) => {
    const idx = i % (cols * rows);
    if (i > 0 && idx === 0) doc.addPage();
    const x = margin + (idx % cols) * (w + gap);
    const y = margin + Math.floor(idx / cols) * (h + gap);
    doc.addImage(renderLabelCanvas(l, size).toDataURL("image/png"), "PNG", x, y, w, h);
    doc.setDrawColor(200);
    doc.setLineWidth(0.005);
    doc.rect(x, y, w, h);
  });
  return doc;
}

export async function downloadPDF(labels: LabelData[], size: LabelSize = "2x1", layout: "roll" | "sheet" = "roll", filename = "labels.pdf") {
  const doc = await buildLabelsPDF(labels, size, layout);
  doc.save(filename);
}

/** Open the exact label PDF in a new tab so the browser prints it at true size. */
export async function printLabelsPDF(labels: LabelData[], size: LabelSize = "2x1", layout: "roll" | "sheet" = "roll") {
  const win = window.open("", "_blank"); // open synchronously so pop-up blockers allow it
  const doc = await buildLabelsPDF(labels, size, layout);
  const url = URL.createObjectURL(doc.output("blob"));
  if (win) {
    win.location.href = url;
  } else {
    window.location.href = url;
  }
  return url;
}
