"use client";
import { useState } from "react";
import { useRouter } from "next/navigation";
import Link from "next/link";
import { Dialog } from "@/components/ui/Dialog";
import { useToast } from "@/components/ui/Toast";
import { createClient } from "@/lib/supabase/client";
import { errorMessage } from "@/lib/utils";
import type { Row } from "@/lib/queries";

type Next = "approved" | "ordered" | "received" | "rejected" | "cancelled";
const LABEL: Record<Next, string> = { approved: "Approve", ordered: "Mark ordered", received: "Mark received", rejected: "Reject", cancelled: "Cancel request" };

/** Review buttons for a new-tool request: approve → ordered → received (linked to the catalog tool), or reject. */
export function NewToolRequestActions({ req, canReview, canCancel, tools }: { req: Row; canReview: boolean; canCancel: boolean; tools: Row[] }) {
  const router = useRouter();
  const toast = useToast();
  const [action, setAction] = useState<Next | null>(null);
  const [comment, setComment] = useState("");
  const [tool, setTool] = useState("");
  const [busy, setBusy] = useState(false);

  const nexts: Next[] = [];
  if (canReview) {
    if (req.status === "submitted") nexts.push("approved", "rejected");
    if (req.status === "approved") nexts.push("ordered", "received", "rejected");
    if (req.status === "ordered") nexts.push("received");
  }
  if (canCancel && ["submitted", "approved"].includes(req.status)) nexts.push("cancelled");
  if (!nexts.length) return null;

  async function submit() {
    if (action === "rejected" && comment.trim().length < 3) return toast("error", "Give the requester a short reason");
    setBusy(true);
    const { error } = await createClient().rpc("update_new_tool_request", { p_request: req.id, p_status: action, p_comment: comment.trim() || null, p_parent_tool: tool || null });
    setBusy(false);
    if (error) return toast("error", errorMessage(error));
    toast("success", `${req.request_number} ${action === "cancelled" ? "cancelled" : `marked ${action}`}.`);
    setAction(null);
    setComment("");
    setTool("");
    router.refresh();
  }

  const addHref = `/inventory/new?name=${encodeURIComponent(req.tool_name)}&brand=${encodeURIComponent(req.brand ?? "")}&model=${encodeURIComponent(req.model_number ?? "")}&qty=${req.quantity}`;

  return (
    <>
      <div className="flex flex-wrap gap-2">
        {nexts.map((n) => (
          <button key={n} className={`btn btn-sm ${n === "approved" || n === "received" ? "btn-primary" : "btn-outline"}`} onClick={() => setAction(n)}>{LABEL[n]}</button>
        ))}
      </div>
      <Dialog
        open={!!action}
        onClose={() => setAction(null)}
        title={action ? `${LABEL[action]} — ${req.request_number}` : ""}
        footer={<><button className="btn btn-outline" onClick={() => setAction(null)}>Back</button><button className={`btn ${action === "rejected" || action === "cancelled" ? "btn-danger" : "btn-primary"}`} disabled={busy} onClick={submit}>{action ? LABEL[action] : ""}</button></>}
      >
        <div className="space-y-3">
          <p className="text-sm"><strong>{req.quantity}× {req.tool_name}</strong>{req.model_number ? ` (${req.model_number})` : ""} for {req.project?.name}</p>
          {action === "received" && (
            <div className="space-y-2 rounded-xl bg-zinc-100 p-3 dark:bg-zinc-800">
              <p className="text-sm">Add the new tool to inventory first so it gets barcodes, then link it here — the requester is told it&apos;s ready to request.</p>
              <Link href={addHref} className="btn btn-outline btn-sm" target="_blank">Add to inventory (opens new tab)</Link>
              <label htmlFor={`nt-tool-${req.id}`} className="label">Linked catalog tool (optional)</label>
              <select id={`nt-tool-${req.id}`} className="input" value={tool} onChange={(e) => setTool(e.target.value)}>
                <option value="">— none —</option>
                {tools.map((t) => <option key={t.id} value={t.id}>{t.parent_code} — {t.name}</option>)}
              </select>
            </div>
          )}
          <div>
            <label htmlFor={`nt-c-${req.id}`} className="label">Comment {action === "rejected" ? <span className="text-red-700">*</span> : "(optional)"}</label>
            <textarea id={`nt-c-${req.id}`} className="input min-h-[72px]" value={comment} onChange={(e) => setComment(e.target.value)} placeholder={action === "ordered" ? "e.g. Ordered from Hilti, ETA Dec 4" : ""} />
          </div>
        </div>
      </Dialog>
    </>
  );
}
