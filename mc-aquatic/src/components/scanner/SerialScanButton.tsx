"use client";
import { useState } from "react";
import { ScanBarcode } from "lucide-react";
import { Dialog } from "@/components/ui/Dialog";
import { CameraScanner } from "./CameraScanner";

/** Scans the manufacturer's own barcode / serial label (not the MC Aquatic label). */
export function SerialScanButton({ onScan, label = "Scan serial" }: { onScan: (code: string) => void; label?: string }) {
  const [open, setOpen] = useState(false);
  return (
    <>
      <button type="button" className="btn btn-outline shrink-0 px-3" onClick={() => setOpen(true)} aria-label={label} title={label}>
        <ScanBarcode className="h-5 w-5" aria-hidden />
      </button>
      <Dialog open={open} onClose={() => setOpen(false)} title="Scan manufacturer serial barcode">
        <p className="mb-3 text-sm text-zinc-600 dark:text-zinc-400">Point the camera at the barcode on the tool&apos;s original nameplate or serial sticker.</p>
        {open && (
          <CameraScanner
            active={open}
            onDetected={(code) => {
              onScan(code.trim());
              setOpen(false);
            }}
          />
        )}
      </Dialog>
    </>
  );
}
