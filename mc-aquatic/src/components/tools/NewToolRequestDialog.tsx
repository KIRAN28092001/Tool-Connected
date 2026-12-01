"use client";
import { useEffect, useState } from "react";
import { useRouter } from "next/navigation";
import { PackagePlus } from "lucide-react";
import { Dialog } from "@/components/ui/Dialog";
import { useToast } from "@/components/ui/Toast";
import { createClient } from "@/lib/supabase/client";
import { errorMessage, todayPlus } from "@/lib/utils";

/** Ask for a tool the company doesn't have yet (goes to leads + inventory for purchasing). */
export function NewToolRequestButton({
  projects,
  categories,
  initialName = "",
  label = "Request a new tool",
  className = "btn btn-outline",
}: {
  projects: { id: string; name: string }[];
  categories: { id: string; name: string }[];
  initialName?: string;
  label?: string;
  className?: string;
}) {
  const router = useRouter();
  const toast = useToast();
  const [open, setOpen] = useState(false);
  const empty = { tool_name: "", brand: "", model: "", category: "", quantity: "1", purpose: "", project: projects[0]?.id ?? "", needed_by: "", link: "", notes: "" };
  const [f, setF] = useState(empty);
  const [errors, setErrors] = useState<Record<string, string>>({});
  const [busy, setBusy] = useState(false);
  const set = (k: keyof typeof f) => (e: React.ChangeEvent<HTMLInputElement | HTMLSelectElement | HTMLTextAreaElement>) => setF((s) => ({ ...s, [k]: e.target.value }));

  useEffect(() => {
    if (open) {
      setF({ ...empty, tool_name: initialName.trim() });
      setErrors({});
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [open]);

  async function submit(e: React.FormEvent) {
    e.preventDefault();
    const errs: Record<string, string> = {};
    if (f.tool_name.trim().length < 2) errs.tool_name = "Describe the tool";
    if (f.purpose.trim().length < 3) errs.purpose = "Say what it's for";
    if (!f.project) errs.project = "Choose a project";
    const q = Number(f.quantity);
    if (!Number.isInteger(q) || q < 1 || q > 100) errs.quantity = "1–100";
    if (f.link && !/^https?:\/\//i.test(f.link.trim())) errs.link = "Start the link with http:// or https://";
    setErrors(errs);
    if (Object.keys(errs).length) return;
    setBusy(true);
    const { data, error } = await createClient().rpc("submit_new_tool_request", {
      p_project: f.project, p_tool_name: f.tool_name, p_purpose: f.purpose, p_brand: f.brand || null, p_model: f.model || null,
      p_category: f.category || null, p_quantity: q, p_needed_by: f.needed_by || null, p_link: f.link || null, p_notes: f.notes || null,
    });
    setBusy(false);
    if (error) return toast("error", errorMessage(error));
    toast("success", `${(data as { request_number: string }).request_number} sent to your Project Lead and the tool crib.`);
    setOpen(false);
    router.refresh();
  }

  const err = (k: string) => errors[k] && <p className="field-error">{errors[k]}</p>;

  return (
    <>
      <button type="button" className={className} onClick={() => setOpen(true)}>
        <PackagePlus className="h-5 w-5" aria-hidden /> {label}
      </button>
      <Dialog open={open} onClose={() => setOpen(false)} title="Request a new tool" size="lg">
        {projects.length === 0 ? (
          <p className="text-sm">You aren&apos;t assigned to an active project yet. Ask your Project Lead to add you.</p>
        ) : (
          <form onSubmit={submit} noValidate className="grid gap-3 sm:grid-cols-2">
            <p className="text-sm text-zinc-600 dark:text-zinc-400 sm:col-span-2">Can&apos;t find what you need in the catalog? Describe it and your Project Lead and the tool crib will review it for purchase.</p>
            <div className="sm:col-span-2">
              <label htmlFor="nt-name" className="label">Tool name <span className="text-red-700">*</span></label>
              <input id="nt-name" className="input" value={f.tool_name} onChange={set("tool_name")} placeholder="e.g. Core drill rig 10 in." aria-invalid={!!errors.tool_name} />
              {err("tool_name")}
            </div>
            <div><label htmlFor="nt-brand" className="label">Brand (if known)</label><input id="nt-brand" className="input" value={f.brand} onChange={set("brand")} placeholder="e.g. Hilti" /></div>
            <div><label htmlFor="nt-model" className="label">Model (if known)</label><input id="nt-model" className="input" value={f.model} onChange={set("model")} placeholder="e.g. DD 250-CA" /></div>
            <div className="sm:col-span-2">
              <label htmlFor="nt-purpose" className="label">Purpose — what is it for? <span className="text-red-700">*</span></label>
              <textarea id="nt-purpose" className="input min-h-[80px]" value={f.purpose} onChange={set("purpose")} placeholder="e.g. Coring 6-inch holes through the level 2 slab for plumbing risers" aria-invalid={!!errors.purpose} />
              {err("purpose")}
            </div>
            <div>
              <label htmlFor="nt-project" className="label">Project <span className="text-red-700">*</span></label>
              <select id="nt-project" className="input" value={f.project} onChange={set("project")}>
                {projects.map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}
              </select>
              {err("project")}
            </div>
            <div>
              <label htmlFor="nt-cat" className="label">Category (optional)</label>
              <select id="nt-cat" className="input" value={f.category} onChange={set("category")}>
                <option value="">Not sure</option>
                {categories.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
              </select>
            </div>
            <div>
              <label htmlFor="nt-qty" className="label">Quantity</label>
              <input id="nt-qty" type="number" min={1} max={100} className="input" value={f.quantity} onChange={set("quantity")} />
              {err("quantity")}
            </div>
            <div>
              <label htmlFor="nt-needed" className="label">Needed by</label>
              <input id="nt-needed" type="date" min={todayPlus(0)} className="input" value={f.needed_by} onChange={set("needed_by")} />
            </div>
            <div className="sm:col-span-2">
              <label htmlFor="nt-link" className="label">Product link (optional)</label>
              <input id="nt-link" type="url" className="input" value={f.link} onChange={set("link")} placeholder="https://…" />
              {err("link")}
            </div>
            <div className="sm:col-span-2"><label htmlFor="nt-notes" className="label">Notes</label><input id="nt-notes" className="input" value={f.notes} onChange={set("notes")} /></div>
            <div className="flex justify-end gap-2 sm:col-span-2">
              <button type="button" className="btn btn-outline" onClick={() => setOpen(false)}>Cancel</button>
              <button type="submit" className="btn btn-primary" disabled={busy}>{busy ? "Sending…" : "Send request"}</button>
            </div>
          </form>
        )}
      </Dialog>
    </>
  );
}
