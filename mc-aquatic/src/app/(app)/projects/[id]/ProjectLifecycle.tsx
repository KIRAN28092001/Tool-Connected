"use client";
import { useState } from "react";
import { useRouter } from "next/navigation";
import { CheckCircle2, Download, Send, Trash2 } from "lucide-react";
import { ConfirmDialog, Dialog } from "@/components/ui/Dialog";
import { useToast } from "@/components/ui/Toast";
import { createClient } from "@/lib/supabase/client";
import { errorMessage, fmtDate, toCSV } from "@/lib/utils";
import type { Row } from "@/lib/queries";

/** Mark a project complete (tools → company stock) or delete an unused project. */
export function ProjectLifecycle({ project, isAdmin, canComplete }: { project: Row; isAdmin: boolean; canComplete: boolean }) {
  const router = useRouter();
  const toast = useToast();
  const [confirm, setConfirm] = useState<"complete" | "delete" | null>(null);
  const [note, setNote] = useState("");
  const [busy, setBusy] = useState(false);
  const [result, setResult] = useState<Row | null>(null);

  async function complete() {
    setBusy(true);
    const { data, error } = await createClient().rpc("complete_project", { p_project: project.id, p_note: note.trim() || null });
    setBusy(false);
    setConfirm(null);
    if (error) return toast("error", errorMessage(error));
    setResult(data as Row);
    router.refresh();
  }
  async function remove() {
    setBusy(true);
    const { error } = await createClient().rpc("delete_project", { p_project: project.id });
    setBusy(false);
    setConfirm(null);
    if (error) return toast("error", errorMessage(error));
    toast("success", `${project.name} deleted.`);
    router.push("/projects");
    router.refresh();
  }

  const outstanding = (result?.outstanding ?? []) as Row[];
  return (
    <>
      {project.status !== "completed" && canComplete && (
        <button className="btn btn-outline" onClick={() => setConfirm("complete")}><CheckCircle2 className="h-4 w-4" aria-hidden /> Mark complete</button>
      )}
      {isAdmin && (
        <button className="btn btn-outline text-red-700 dark:text-red-400" onClick={() => setConfirm("delete")}><Trash2 className="h-4 w-4" aria-hidden /> Delete</button>
      )}

      <Dialog
        open={confirm === "complete"}
        onClose={() => setConfirm(null)}
        title={`Mark ${project.name} complete?`}
        footer={<><button className="btn btn-outline" onClick={() => setConfirm(null)} disabled={busy}>Cancel</button><button className="btn btn-primary" onClick={complete} disabled={busy}>{busy ? "Completing…" : "Mark complete"}</button></>}
      >
        <ul className="list-disc space-y-1 pl-5 text-sm">
          <li>The project becomes <strong>inactive</strong>: no new tool requests or assignments.</li>
          <li>Open tool requests for it are cancelled and held tools go back to stock.</li>
          <li>Tools based at this project become <strong>company tools</strong> with no project assigned.</li>
          <li>Anyone still holding a tool from it is notified to return it, and you get the list.</li>
        </ul>
        <label htmlFor="pc-note" className="label mt-3">Closing note (optional)</label>
        <input id="pc-note" className="input" value={note} onChange={(e) => setNote(e.target.value)} placeholder="e.g. Substantial completion, handover done" />
      </Dialog>

      <ConfirmDialog open={confirm === "delete"} onClose={() => setConfirm(null)} onConfirm={remove} busy={busy} tone="danger" title={`Delete ${project.name}?`} confirmLabel="Delete project">
        This permanently removes the project and its team list. It only works for projects that were never used — if any tools were requested, issued or transferred on it, mark it complete instead so the records are kept.
      </ConfirmDialog>

      <Dialog open={!!result} onClose={() => setResult(null)} title={`${project.name} is complete`} size="lg">
        {result && (
          <div className="space-y-3 text-sm">
            <p>{result.tools_moved_to_company} tool type(s) moved to company stock · {result.cancelled_requests} open request(s) cancelled.</p>
            {outstanding.length === 0 ? (
              <p className="rounded-xl bg-emerald-50 p-3 font-semibold text-emerald-900 dark:bg-emerald-950/40 dark:text-emerald-100">Every tool from this project has been returned. 🎉</p>
            ) : (
              <>
                <p className="font-semibold text-red-700 dark:text-red-400">{outstanding.length} tool(s) are still out. Each holder has been notified.</p>
                <ul className="max-h-64 space-y-1 overflow-y-auto">
                  {outstanding.map((o) => <li key={o.checkout_id}><strong>{o.holder_name}</strong> — <span className="font-mono">{o.unit_code}</span> {o.tool} (due {fmtDate(o.expected_return_date)})</li>)}
                </ul>
              </>
            )}
          </div>
        )}
      </Dialog>
    </>
  );
}

export function OutstandingActions({ projectId, projectName, rows }: { projectId: string; projectName: string; rows: Row[] }) {
  const toast = useToast();
  const [busy, setBusy] = useState(false);
  async function remind() {
    setBusy(true);
    const { data, error } = await createClient().rpc("remind_project_returns", { p_project: projectId });
    setBusy(false);
    if (error) return toast("error", errorMessage(error));
    toast("success", `Return reminder sent to ${data} ${data === 1 ? "person" : "people"}.`);
  }
  function csv() {
    const out = toCSV(rows.map((r) => ({ person: r.holder_name, phone: r.holder_phone, email: r.holder_email, unit: r.unit_code, tool: r.tool, brand: r.brand, checked_out: fmtDate(r.checked_out_at), due: fmtDate(r.expected_return_date), overdue: r.overdue ? "yes" : "no" })));
    const a = document.createElement("a");
    a.href = URL.createObjectURL(new Blob([out], { type: "text/csv" }));
    a.download = `${projectName.replace(/\W+/g, "-")}-unreturned-tools.csv`;
    a.click();
  }
  return (
    <div className="flex flex-wrap gap-2">
      <button className="btn btn-primary btn-sm" onClick={remind} disabled={busy}><Send className="h-4 w-4" aria-hidden /> Send return reminder</button>
      <button className="btn btn-outline btn-sm" onClick={csv}><Download className="h-4 w-4" aria-hidden /> Download list (CSV)</button>
    </div>
  );
}
