"use client";
import { useEffect } from "react";
import { SerialScanButton } from "@/components/scanner/SerialScanButton";
import { addMonths, warrantyStatus } from "@/lib/utils";

export interface UnitSerial {
  serial_number: string;
  purchase_date: string;
  warranty_expires_on: string;
}

export const emptySerial = (purchase = ""): UnitSerial => ({ serial_number: "", purchase_date: purchase, warranty_expires_on: "" });

/** Returns an error message per row index (duplicate serials, warranty before purchase). */
export function validateSerialRows(rows: UnitSerial[]): Record<number, string> {
  const errs: Record<number, string> = {};
  const seen = new Map<string, number>();
  rows.forEach((r, i) => {
    const s = r.serial_number.trim().toUpperCase();
    if (s) {
      if (seen.has(s)) errs[i] = `Same serial as unit ${seen.get(s)! + 1}`;
      else seen.set(s, i);
    }
    if (r.warranty_expires_on && r.purchase_date && r.warranty_expires_on < r.purchase_date) errs[i] = "Warranty ends before the purchase date";
  });
  return errs;
}

/**
 * Administrative serial-number section: one row per physical unit with the
 * manufacturer serial (typed or scanned from the tool's own barcode), purchase
 * date and warranty expiration. Independent of the generated MC Aquatic barcode.
 */
export function UnitSerialRows({
  rows,
  onChange,
  codePrefix,
  startNumber = 1,
  defaultPurchase = "",
  errors = {},
}: {
  rows: UnitSerial[];
  onChange: (rows: UnitSerial[]) => void;
  codePrefix?: string;
  startNumber?: number;
  defaultPurchase?: string;
  errors?: Record<number, string>;
}) {
  // keep blank purchase dates in sync with the tool-level purchase date
  useEffect(() => {
    if (!defaultPurchase) return;
    if (rows.some((r) => !r.purchase_date)) onChange(rows.map((r) => (r.purchase_date ? r : { ...r, purchase_date: defaultPurchase })));
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [defaultPurchase, rows.length]);

  const set = (i: number, patch: Partial<UnitSerial>) => onChange(rows.map((r, j) => (j === i ? { ...r, ...patch } : r)));

  function applyWarranty(months: number) {
    onChange(rows.map((r) => ({ ...r, warranty_expires_on: r.purchase_date ? addMonths(r.purchase_date, months) : r.warranty_expires_on })));
  }

  return (
    <div className="space-y-3">
      <div className="flex flex-wrap items-center gap-2 text-sm">
        <span className="font-semibold">Quick-fill warranty from purchase date:</span>
        {[12, 24, 36, 60].map((m) => (
          <button key={m} type="button" className="chip border-zinc-300 text-xs dark:border-zinc-700" onClick={() => applyWarranty(m)}>
            {m / 12} yr
          </button>
        ))}
      </div>
      <ul className="space-y-2">
        {rows.map((r, i) => {
          const w = warrantyStatus(r.warranty_expires_on || null);
          const n = startNumber + i;
          return (
            <li key={i} className={`rounded-xl border-2 p-3 ${errors[i] ? "border-red-400" : "border-zinc-200 dark:border-zinc-800"}`}>
              <div className="mb-2 flex flex-wrap items-center justify-between gap-2">
                <span className="text-sm font-bold">
                  Unit {n}
                  {codePrefix && <span className="ml-2 font-mono text-xs font-normal text-zinc-500">label {codePrefix}-{String(n).padStart(2, "0")}</span>}
                </span>
                {r.warranty_expires_on && (
                  <span className={`text-xs font-bold ${w.active ? "text-emerald-700 dark:text-emerald-400" : "text-red-700 dark:text-red-400"}`}>{w.active ? "● Warranty active" : "● Warranty expired"}</span>
                )}
              </div>
              <div className="grid gap-2 sm:grid-cols-[2fr_1fr_1fr]">
                <div>
                  <label htmlFor={`sn-${i}`} className="label text-xs">Manufacturer serial no.</label>
                  <div className="flex gap-2">
                    <input id={`sn-${i}`} className="input font-mono" value={r.serial_number} onChange={(e) => set(i, { serial_number: e.target.value })} placeholder="Type or scan" autoComplete="off" />
                    <SerialScanButton onScan={(code) => set(i, { serial_number: code })} label={`Scan serial for unit ${n}`} />
                  </div>
                </div>
                <div>
                  <label htmlFor={`pd-${i}`} className="label text-xs">Purchase date</label>
                  <input id={`pd-${i}`} type="date" className="input" value={r.purchase_date} onChange={(e) => set(i, { purchase_date: e.target.value })} />
                </div>
                <div>
                  <label htmlFor={`we-${i}`} className="label text-xs">Warranty expires</label>
                  <input id={`we-${i}`} type="date" className="input" value={r.warranty_expires_on} min={r.purchase_date || undefined} onChange={(e) => set(i, { warranty_expires_on: e.target.value })} />
                </div>
              </div>
              {errors[i] && <p className="field-error">{errors[i]}</p>}
            </li>
          );
        })}
      </ul>
      <p className="help">Serial numbers are for records and warranty claims only — tool checkout still uses the MC Aquatic barcode label.</p>
    </div>
  );
}
