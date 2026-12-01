"use client";
import { useMemo, useRef, useState } from "react";
import Link from "next/link";
import { AlertTriangle, CheckCircle2, Download, FileSpreadsheet, Loader2, Tag, Upload } from "lucide-react";
import { Badge } from "@/components/ui/Badge";
import { ConfirmDialog } from "@/components/ui/Dialog";
import { useToast } from "@/components/ui/Toast";
import { createClient } from "@/lib/supabase/client";
import { errorMessage } from "@/lib/utils";
import type { Row } from "@/lib/queries";

// Column titles in the template, with accepted alternative spellings
const COLUMNS = [
  { key: "name", title: "Tool Name", required: true, aliases: ["tool name", "name", "tool", "description", "item"] },
  { key: "brand", title: "Brand", required: true, aliases: ["brand", "manufacturer", "make"] },
  { key: "category", title: "Category", required: true, aliases: ["category", "type", "tool type", "category / type"] },
  { key: "model_number", title: "Model Number", aliases: ["model number", "model", "model no", "model #"] },
  { key: "quantity", title: "Quantity", required: true, aliases: ["quantity", "qty", "units", "count"] },
  { key: "purchase_date", title: "Purchase Date", aliases: ["purchase date", "purchased", "date purchased"] },
  { key: "purchase_value", title: "Purchase Value", aliases: ["purchase value", "value", "cost", "price", "unit cost"] },
  { key: "supplier", title: "Supplier", aliases: ["supplier", "vendor"] },
  { key: "project", title: "Project Code", aliases: ["project code", "project", "home project", "jobsite"] },
  { key: "storage_location", title: "Storage Location", aliases: ["storage location", "location", "storage", "bin"] },
  { key: "min_stock_threshold", title: "Min Stock", aliases: ["min stock", "minimum stock", "min stock threshold", "minimum"] },
  { key: "maintenance_interval_days", title: "Maintenance Interval (days)", aliases: ["maintenance interval (days)", "maintenance interval", "maintenance days", "service interval"] },
  { key: "warranty", title: "Warranty Expires", aliases: ["warranty expires", "warranty", "warranty expiration", "warranty end"] },
  { key: "serials", title: "Serial Numbers", aliases: ["serial numbers", "serial number", "serials", "serial no", "serial"] },
  { key: "notes", title: "Notes", aliases: ["notes", "comments", "remarks"] },
] as const;
type Key = (typeof COLUMNS)[number]["key"];

interface Parsed {
  row: number;
  raw: Record<Key, string>;
  payload: Record<string, unknown> | null;
  errors: string[];
}

const norm = (s: unknown) => String(s ?? "").trim().toLowerCase().replace(/[^a-z0-9#() /]/g, "").replace(/\s+/g, " ");

function cellText(v: unknown): string {
  if (v === null || v === undefined) return "";
  if (v instanceof Date) return v.toISOString().slice(0, 10);
  return String(v).trim();
}

/** Excel date cell / serial number / text → YYYY-MM-DD (or "" / null when invalid) */
function toDate(v: unknown): string | null {
  if (v === null || v === undefined || v === "") return "";
  if (v instanceof Date && !Number.isNaN(v.getTime())) return v.toISOString().slice(0, 10);
  if (typeof v === "number" && v > 20000 && v < 80000) {
    const d = new Date(Date.UTC(1899, 11, 30) + v * 864e5);
    return d.toISOString().slice(0, 10);
  }
  const s = String(v).trim();
  let m = s.match(/^(\d{4})[-/.](\d{1,2})[-/.](\d{1,2})$/);
  if (m) return `${m[1]}-${m[2].padStart(2, "0")}-${m[3].padStart(2, "0")}`;
  m = s.match(/^(\d{1,2})[-/.](\d{1,2})[-/.](\d{2,4})$/); // MM/DD/YYYY
  if (m) {
    const y = m[3].length === 2 ? `20${m[3]}` : m[3];
    return `${y}-${m[1].padStart(2, "0")}-${m[2].padStart(2, "0")}`;
  }
  return null;
}

/** Minimal RFC-4180 CSV parser (quotes, escaped quotes, commas/newlines in quotes). */
function parseCSV(text: string): string[][] {
  const rows: string[][] = [];
  let row: string[] = [], cell = "", q = false;
  for (let i = 0; i < text.length; i++) {
    const c = text[i];
    if (q) {
      if (c === '"' && text[i + 1] === '"') { cell += '"'; i++; }
      else if (c === '"') q = false;
      else cell += c;
    } else if (c === '"') q = true;
    else if (c === ",") { row.push(cell); cell = ""; }
    else if (c === "\n" || c === "\r") {
      if (c === "\r" && text[i + 1] === "\n") i++;
      row.push(cell); rows.push(row); row = []; cell = "";
    } else cell += c;
  }
  if (cell !== "" || row.length) { row.push(cell); rows.push(row); }
  return rows.filter((r) => r.some((c) => c.trim() !== ""));
}

export function ImportTools({ categories, projects, existingSerials }: { categories: Row[]; projects: Row[]; existingSerials: string[] }) {
  const toast = useToast();
  const fileRef = useRef<HTMLInputElement>(null);
  const [fileName, setFileName] = useState<string | null>(null);
  const [rows, setRows] = useState<Parsed[]>([]);
  const [headerError, setHeaderError] = useState<string | null>(null);
  const [skipInvalid, setSkipInvalid] = useState(false);
  const [confirm, setConfirm] = useState(false);
  const [busy, setBusy] = useState(false);
  const [result, setResult] = useState<{ tools: number; units: number; created: Row[] } | null>(null);

  const catLookup = useMemo(() => {
    const m = new Map<string, string>();
    for (const c of categories) {
      m.set(norm(c.name), c.id);
      m.set(norm(c.code), c.id);
      m.set(norm(c.name).replace(/s$/, ""), c.id); // "Drill" → "Drills"
    }
    return m;
  }, [categories]);
  const projLookup = useMemo(() => {
    const m = new Map<string, string>();
    for (const p of projects) {
      m.set(norm(p.code), p.id);
      m.set(norm(p.name), p.id);
    }
    return m;
  }, [projects]);

  async function downloadTemplate() {
    const { default: writeXlsxFile } = await import("write-excel-file/browser");
    const header = COLUMNS.map((c) => ({ value: c.title + (("required" in c && c.required) ? " *" : ""), fontWeight: "bold" as const, backgroundColor: "#F5B800" }));
    const example1 = ["M18 FUEL 1/2\" Drill/Driver", "Milwaukee", categories[0]?.name ?? "Drills", "2903-20", 3, new Date("2025-03-15"), 229, "Home Depot Pro", projects[0]?.code ?? "", "Tool Crib A — Shelf 1", 1, 180, new Date("2028-03-15"), "SN-0001; SN-0002; SN-0003", "Example row — delete before importing"];
    const example2 = ["6' Fiberglass Step Ladder", "Werner", "Ladders", "FS106", 2, "", 159, "", "", "Ladder Rack", 1, 365, "", "", ""];
    const toCells = (r: unknown[]) => r.map((v) => (v === "" ? null : v instanceof Date ? { value: v, type: Date, format: "yyyy-mm-dd" } : { value: v }));
    const ref = [
      [{ value: "Valid categories (name or code)", fontWeight: "bold" as const, backgroundColor: "#F5B800" }, { value: "Code", fontWeight: "bold" as const, backgroundColor: "#F5B800" }],
      ...categories.map((c) => [{ value: c.name }, { value: c.code }]),
      [null, null],
      [{ value: "Valid project codes (blank = company tool)", fontWeight: "bold" as const, backgroundColor: "#F5B800" }, { value: "Project", fontWeight: "bold" as const, backgroundColor: "#F5B800" }],
      ...projects.map((p) => [{ value: p.code }, { value: p.name }]),
    ];
    await writeXlsxFile(
      [
        { data: [header, toCells(example1), toCells(example2)] as never, sheet: "Tools", columns: COLUMNS.map((c) => ({ width: Math.max(14, c.title.length + 4) })) },
        { data: ref as never, sheet: "Categories & Projects", columns: [{ width: 42 }, { width: 28 }] },
      ] as never
    ).toFile("tool-import-template.xlsx");
  }

  function validate(table: unknown[][]): void {
    setResult(null);
    setHeaderError(null);
    if (!table.length) return setHeaderError("The file is empty.");
    // find the header row within the first 5 rows
    let headerIdx = -1;
    let map: Partial<Record<Key, number>> = {};
    for (let i = 0; i < Math.min(5, table.length); i++) {
      const m: Partial<Record<Key, number>> = {};
      table[i].forEach((h, j) => {
        const n = norm(h).replace(/\s*\*$/, "").replace(/ \*$/, "");
        const col = COLUMNS.find((c) => (c.aliases as readonly string[]).includes(n));
        if (col && m[col.key] === undefined) m[col.key] = j;
      });
      if (m.name !== undefined && m.quantity !== undefined) { headerIdx = i; map = m; break; }
    }
    if (headerIdx < 0) return setHeaderError("Couldn't find the header row. Use the template — it needs at least “Tool Name” and “Quantity” columns.");
    const missing = COLUMNS.filter((c) => "required" in c && c.required && map[c.key] === undefined).map((c) => c.title);
    if (missing.length) return setHeaderError(`Missing required column(s): ${missing.join(", ")}.`);

    const seenSerials = new Set<string>();
    const existing = new Set(existingSerials);
    const out: Parsed[] = [];
    table.slice(headerIdx + 1).forEach((cells, k) => {
      const get = (key: Key) => (map[key] === undefined ? undefined : cells[map[key]!]);
      const raw = Object.fromEntries(COLUMNS.map((c) => [c.key, cellText(get(c.key))])) as Record<Key, string>;
      if (!Object.values(raw).some((v) => v)) return; // blank line
      if (/example row/i.test(raw.notes)) return; // template sample
      const errors: string[] = [];
      const row = headerIdx + k + 2;
      if (raw.name.length < 2) errors.push("Tool Name is required");
      if (!raw.brand) errors.push("Brand is required");
      const category_id = catLookup.get(norm(raw.category)) ?? catLookup.get(norm(raw.category).replace(/s$/, ""));
      if (!raw.category) errors.push("Category is required");
      else if (!category_id) errors.push(`Unknown category “${raw.category}”`);
      const qty = Number(raw.quantity);
      if (!Number.isInteger(qty) || qty < 1 || qty > 500) errors.push("Quantity must be a whole number 1–500");
      let home_project_id: string | null = null;
      if (raw.project) {
        home_project_id = projLookup.get(norm(raw.project)) ?? null;
        if (!home_project_id) errors.push(`Unknown or completed project “${raw.project}”`);
      }
      const purchase = toDate(get("purchase_date"));
      if (purchase === null) errors.push("Purchase Date isn't a valid date");
      const warranty = toDate(get("warranty"));
      if (warranty === null) errors.push("Warranty Expires isn't a valid date");
      if (purchase && warranty && warranty < purchase) errors.push("Warranty ends before the purchase date");
      const value = raw.purchase_value ? Number(String(raw.purchase_value).replace(/[$,]/g, "")) : null;
      if (value !== null && (Number.isNaN(value) || value < 0)) errors.push("Purchase Value must be a positive number");
      const minStock = raw.min_stock_threshold ? Number(raw.min_stock_threshold) : null;
      if (minStock !== null && (!Number.isInteger(minStock) || minStock < 0)) errors.push("Min Stock must be a whole number");
      const maint = raw.maintenance_interval_days ? Number(raw.maintenance_interval_days) : null;
      if (maint !== null && (!Number.isInteger(maint) || maint < 1)) errors.push("Maintenance Interval must be whole days");
      const serials = raw.serials ? raw.serials.split(/[;,\n|]+/).map((s) => s.trim()).filter(Boolean) : [];
      if (Number.isInteger(qty) && serials.length > qty) errors.push(`${serials.length} serial numbers but quantity is ${qty}`);
      for (const sn of serials) {
        const u = sn.toUpperCase();
        if (existing.has(u)) errors.push(`Serial ${sn} already exists in inventory`);
        else if (seenSerials.has(u)) errors.push(`Serial ${sn} appears twice in the file`);
        seenSerials.add(u);
      }
      const payload = errors.length
        ? null
        : {
            source_row: row,
            name: raw.name,
            brand: raw.brand,
            category_id,
            model_number: raw.model_number,
            quantity: qty,
            purchase_date: purchase || "",
            purchase_value: value ?? "",
            supplier: raw.supplier,
            home_project_id: home_project_id ?? "",
            storage_location: raw.storage_location,
            min_stock_threshold: minStock ?? "",
            maintenance_interval_days: maint ?? "",
            notes: raw.notes,
            image_url: categories.find((c) => c.id === category_id)?.image_url ?? "",
            units: Array.from({ length: qty }, (_, i) => ({ unit_number: i + 1, serial_number: serials[i] ?? "", purchase_date: purchase || "", warranty_expires_on: warranty || "" })),
          };
      out.push({ row, raw, payload, errors });
    });
    if (!out.length) return setHeaderError("No tool rows found under the header.");
    if (out.length > 500) return setHeaderError(`The file has ${out.length} rows — import at most 500 at a time.`);
    setRows(out);
  }

  async function onFile(file: File | undefined) {
    if (!file) return;
    setFileName(file.name);
    setRows([]);
    try {
      if (/\.csv$/i.test(file.name)) {
        validate(parseCSV(await file.text()));
      } else if (/\.xlsx$/i.test(file.name)) {
        const { readSheet } = await import("read-excel-file/browser");
        validate((await readSheet(file)) as unknown[][]);
      } else {
        setHeaderError("Upload an Excel .xlsx file or a .csv file. (Old .xls files: open in Excel and “Save As” .xlsx.)");
      }
    } catch (e) {
      setHeaderError(`Couldn't read the file: ${errorMessage(e)}`);
    }
    if (fileRef.current) fileRef.current.value = "";
  }

  const valid = rows.filter((r) => r.payload);
  const invalid = rows.filter((r) => !r.payload);
  const totalUnits = valid.reduce((s, r) => s + Number(r.payload!.quantity), 0);
  const canImport = valid.length > 0 && (invalid.length === 0 || skipInvalid);

  async function runImport() {
    setBusy(true);
    const { data, error } = await createClient().rpc("import_tools", { p_rows: valid.map((r) => r.payload) });
    setBusy(false);
    setConfirm(false);
    if (error) return toast("error", errorMessage(error));
    setResult(data as { tools: number; units: number; created: Row[] });
    setRows([]);
    toast("success", `Imported ${(data as Row).tools} tool type${(data as Row).tools === 1 ? "" : "s"} with ${(data as Row).units} barcoded unit${(data as Row).units === 1 ? "" : "s"}.`);
  }

  return (
    <div className="space-y-4">
      <section className="card card-pad grid gap-4 md:grid-cols-3">
        <div className="space-y-2">
          <div className="text-sm font-extrabold">1. Get the template</div>
          <p className="text-sm text-zinc-600 dark:text-zinc-400">One row per tool type. Quantity creates that many units, each with its own barcode. Serial numbers (optional) go in one cell separated by semicolons.</p>
          <button className="btn btn-outline w-full" onClick={downloadTemplate}><Download className="h-4 w-4" aria-hidden /> Download Excel template</button>
        </div>
        <div className="space-y-2">
          <div className="text-sm font-extrabold">2. Upload your sheet</div>
          <p className="text-sm text-zinc-600 dark:text-zinc-400">Excel <strong>.xlsx</strong> or <strong>.csv</strong>, up to 500 rows. Categories and project codes must match the lists on the template&apos;s second tab.</p>
          <label className="btn btn-primary w-full cursor-pointer focus-within:ring-4 focus-within:ring-brand-yellow">
            <Upload className="h-4 w-4" aria-hidden /> Choose file
            <input ref={fileRef} type="file" accept=".xlsx,.csv,application/vnd.openxmlformats-officedocument.spreadsheetml.sheet,text/csv" className="sr-only" onChange={(e) => onFile(e.target.files?.[0])} />
          </label>
          {fileName && <p className="flex items-center gap-1 truncate text-xs text-zinc-500"><FileSpreadsheet className="h-3 w-3" aria-hidden /> {fileName}</p>}
        </div>
        <div className="space-y-2">
          <div className="text-sm font-extrabold">3. Review &amp; import</div>
          <p className="text-sm text-zinc-600 dark:text-zinc-400">Every row is checked before anything is saved. The import is all-or-nothing, so a failure never leaves half a sheet behind.</p>
          {rows.length > 0 && (
            <>
              {invalid.length > 0 && (
                <label className="flex items-center gap-2 text-sm font-semibold">
                  <input type="checkbox" className="h-5 w-5 accent-brand-yellow" checked={skipInvalid} onChange={(e) => setSkipInvalid(e.target.checked)} /> Skip the {invalid.length} row(s) with problems
                </label>
              )}
              <button className="btn btn-primary btn-lg w-full" disabled={!canImport || busy} onClick={() => setConfirm(true)}>
                {busy ? <Loader2 className="h-5 w-5 animate-spin" aria-hidden /> : <Upload className="h-5 w-5" aria-hidden />} Import {valid.length} tool{valid.length === 1 ? "" : "s"} ({totalUnits} units)
              </button>
            </>
          )}
        </div>
      </section>

      {headerError && (
        <div className="flex items-start gap-2 rounded-xl border-2 border-red-400 bg-red-50 p-3 text-sm font-semibold text-red-950 dark:bg-red-950/40 dark:text-red-100" role="alert">
          <AlertTriangle className="mt-0.5 h-4 w-4 shrink-0" aria-hidden /> {headerError}
        </div>
      )}

      {result && (
        <div className="card card-pad space-y-3 border-2 border-emerald-500" role="status">
          <div className="flex items-center gap-2 text-lg font-extrabold"><CheckCircle2 className="h-6 w-6 text-emerald-600" aria-hidden /> Imported {result.tools} tool type{result.tools === 1 ? "" : "s"} · {result.units} barcoded unit{result.units === 1 ? "" : "s"}</div>
          <div className="flex flex-wrap gap-2">
            <Link className="btn btn-primary" href={`/labels?parents=${result.created.map((c) => c.id).join(",")}`}><Tag className="h-4 w-4" aria-hidden /> Print labels for these tools</Link>
            <Link className="btn btn-outline" href="/inventory">Go to inventory</Link>
          </div>
          <ul className="grid gap-1 text-sm sm:grid-cols-2 lg:grid-cols-3">
            {result.created.map((c) => (
              <li key={c.id}><Link href={`/inventory/${c.id}`} className="hover:underline"><span className="font-mono font-bold">{c.parent_code}</span> — {c.name} ({c.units})</Link></li>
            ))}
          </ul>
        </div>
      )}

      {rows.length > 0 && (
        <section className="card overflow-x-auto" aria-label="Import preview">
          <div className="flex flex-wrap items-center gap-2 border-b border-zinc-200 p-3 text-sm dark:border-zinc-800">
            <Badge tone="green">{valid.length} ready</Badge>
            {invalid.length > 0 && <Badge tone="red">{invalid.length} with problems</Badge>}
            <span className="text-zinc-500">{totalUnits} units will be created</span>
          </div>
          <table className="table">
            <thead><tr><th scope="col">Row</th><th scope="col">Status</th><th scope="col">Tool</th><th scope="col">Category</th><th scope="col">Qty</th><th scope="col">Project</th><th scope="col">Serials</th><th scope="col">Warranty</th></tr></thead>
            <tbody>
              {rows.map((r) => (
                <tr key={r.row} className={r.payload ? "" : "bg-red-50 dark:bg-red-950/30"}>
                  <td className="tabular-nums">{r.row}</td>
                  <td className="min-w-[180px]">{r.payload ? <Badge tone="green">Ready</Badge> : <ul className="space-y-0.5 text-xs font-semibold text-red-700 dark:text-red-300">{r.errors.map((e) => <li key={e}>• {e}</li>)}</ul>}</td>
                  <td><div className="font-semibold">{r.raw.name || "—"}</div><div className="text-xs text-zinc-500">{r.raw.brand} {r.raw.model_number}</div></td>
                  <td>{r.raw.category}</td>
                  <td className="tabular-nums">{r.raw.quantity}</td>
                  <td>{r.raw.project || <span className="text-zinc-500">Company</span>}</td>
                  <td className="max-w-[200px] truncate font-mono text-xs">{r.raw.serials || "—"}</td>
                  <td className="whitespace-nowrap text-xs">{r.raw.warranty || "—"}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </section>
      )}

      <ConfirmDialog open={confirm} onClose={() => setConfirm(false)} onConfirm={runImport} busy={busy} title={`Import ${valid.length} tools?`} confirmLabel="Import & generate barcodes">
        This creates {valid.length} tool types and {totalUnits} individually barcoded units. Parent codes are generated automatically and can&apos;t be reused.
        {invalid.length > 0 && <> {invalid.length} row(s) with problems will be skipped.</>}
      </ConfirmDialog>
    </div>
  );
}
