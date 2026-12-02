"use client";
import { useEffect, useMemo, useState } from "react";
import { useRouter } from "next/navigation";
import { UserPlus } from "lucide-react";
import { Dialog } from "@/components/ui/Dialog";
import { useToast } from "@/components/ui/Toast";
import { createClient } from "@/lib/supabase/client";
import { errorMessage, todayPlus } from "@/lib/utils";
import type { Row } from "@/lib/queries";

/**
 * Admins / Project Leads / Inventory hand a tool directly to a person.
 * Uses the audited direct_checkout() workflow (same as Scanner → Issue).
 * Give either a unit (pick the person) or a person (pick the unit).
 */
export function AssignToolButton({
  unit,
  person,
  label = "Assign to person",
  className = "btn btn-outline btn-sm",
}: {
  unit?: { code: string; name: string; projectId?: string | null };
  person?: { id: string; name: string };
  label?: string;
  className?: string;
}) {
  const router = useRouter();
  const toast = useToast();
  const [open, setOpen] = useState(false);
  const [people, setPeople] = useState<Row[]>([]);
  const [projects, setProjects] = useState<Row[]>([]);
  const [memberships, setMemberships] = useState<Row[]>([]);
  const [units, setUnits] = useState<Row[]>([]);
  const [holder, setHolder] = useState(person?.id ?? "");
  const [code, setCode] = useState(unit?.code ?? "");
  const [unitQuery, setUnitQuery] = useState("");
  const [project, setProject] = useState(unit?.projectId ?? "");
  const [due, setDue] = useState(todayPlus(7));
  const [note, setNote] = useState("");
  const [busy, setBusy] = useState(false);

  useEffect(() => {
    if (!open) return;
    const supabase = createClient();
    (async () => {
      const [pr, pm, pp, uu] = await Promise.all([
        supabase.from("projects").select("id, name, code, status").in("status", ["active", "planning"]).order("name"),
        supabase.from("project_members").select("project_id, user_id"),
        person ? Promise.resolve({ data: [] }) : supabase.from("profiles").select("id, full_name, employee_code, role, job_title").eq("is_active", true).order("full_name"),
        unit ? Promise.resolve({ data: [] }) : supabase.from("tool_units").select("id, unit_code, serial_number, location, parent:parent_tools(name, brand)").eq("status", "available").order("unit_code").limit(1000),
      ]);
      setProjects((pr.data ?? []) as Row[]);
      setMemberships((pm.data ?? []) as Row[]);
      setPeople((pp.data ?? []) as Row[]);
      setUnits((uu.data ?? []) as Row[]);
    })();
  }, [open, person, unit]);

  // Projects the chosen person belongs to (staff roles can be issued on any project)
  const holderRole = person ? null : people.find((p) => p.id === holder)?.role;
  const projectOptions = useMemo(() => {
    if (!holder) return projects;
    if (holderRole === "admin" || holderRole === "inventory_manager") return projects;
    const mine = new Set(memberships.filter((m) => m.user_id === holder).map((m) => m.project_id));
    return projects.filter((p) => mine.has(p.id));
  }, [holder, holderRole, projects, memberships]);

  useEffect(() => {
    if (project && !projectOptions.some((p) => p.id === project)) setProject("");
    if (!project && projectOptions.length === 1) setProject(projectOptions[0].id);
  }, [projectOptions, project]);

  const unitMatches = useMemo(() => {
    const q = unitQuery.trim().toLowerCase();
    return units.filter((u) => !q || [u.unit_code, u.serial_number, u.parent?.name, u.parent?.brand].join(" ").toLowerCase().includes(q)).slice(0, 50);
  }, [units, unitQuery]);

  async function submit() {
    if (!code.trim()) return toast("error", "Choose or scan the tool unit");
    if (!holder) return toast("error", "Choose the person");
    if (!project) return toast("error", "Choose the project");
    setBusy(true);
    const { data, error } = await createClient().rpc("direct_checkout", { p_code: code.trim(), p_holder: holder, p_project: project, p_expected_return: due, p_note: note.trim() || null });
    setBusy(false);
    if (error) return toast("error", errorMessage(error));
    const r = data as { unit_code: string; holder: string };
    toast("success", `${r.unit_code} assigned to ${r.holder}.`);
    setOpen(false);
    setNote("");
    if (!unit) setCode("");
    router.refresh();
  }

  return (
    <>
      <button type="button" className={className} onClick={() => setOpen(true)}>
        <UserPlus className="h-4 w-4" aria-hidden /> {label}
      </button>
      <Dialog
        open={open}
        onClose={() => setOpen(false)}
        title={unit ? `Assign ${unit.code}` : `Assign a tool to ${person?.name}`}
        footer={<><button className="btn btn-outline" onClick={() => setOpen(false)}>Cancel</button><button className="btn btn-primary" onClick={submit} disabled={busy}>{busy ? "Assigning…" : "Assign tool"}</button></>}
      >
        <div className="space-y-3">
          {unit ? (
            <p className="rounded-xl bg-zinc-100 p-3 text-sm dark:bg-zinc-800"><span className="font-mono font-bold">{unit.code}</span> · {unit.name}</p>
          ) : (
            <div>
              <label htmlFor="as-unit-q" className="label">Tool unit</label>
              <input id="as-unit-q" className="input" placeholder="Search available tools, or type/scan a barcode" value={unitQuery} onChange={(e) => { setUnitQuery(e.target.value); setCode(e.target.value.toUpperCase()); }} />
              <select aria-label="Available tool units" className="input mt-2" size={6} value={code} onChange={(e) => setCode(e.target.value)}>
                {unitMatches.map((u) => <option key={u.id} value={u.unit_code}>{u.unit_code} · {u.parent?.name}{u.location ? ` · ${u.location}` : ""}</option>)}
              </select>
              <p className="help">{units.length} available unit(s). Only available tools can be assigned.</p>
            </div>
          )}
          {person ? (
            <p className="rounded-xl bg-zinc-100 p-3 text-sm dark:bg-zinc-800">Assign to <strong>{person.name}</strong></p>
          ) : (
            <div>
              <label htmlFor="as-person" className="label">Person</label>
              <select id="as-person" className="input" value={holder} onChange={(e) => setHolder(e.target.value)}>
                <option value="">Select person…</option>
                {people.map((p) => <option key={p.id} value={p.id}>{p.full_name}{p.employee_code ? ` (${p.employee_code})` : ""}{p.job_title ? ` · ${p.job_title}` : ""}</option>)}
              </select>
            </div>
          )}
          <div className="grid gap-3 sm:grid-cols-2">
            <div>
              <label htmlFor="as-project" className="label">Project</label>
              <select id="as-project" className="input" value={project} onChange={(e) => setProject(e.target.value)}>
                <option value="">Select project…</option>
                {projectOptions.map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}
              </select>
              {holder && projectOptions.length === 0 && <p className="field-error">This person isn&apos;t on any active project you manage.</p>}
            </div>
            <div>
              <label htmlFor="as-due" className="label">Return by</label>
              <input id="as-due" type="date" className="input" min={todayPlus(0)} value={due} onChange={(e) => setDue(e.target.value)} />
            </div>
          </div>
          <div>
            <label htmlFor="as-note" className="label">Note (optional)</label>
            <input id="as-note" className="input" value={note} onChange={(e) => setNote(e.target.value)} placeholder="e.g. Long-term assignment for the framing crew" />
          </div>
          <p className="help">The person is notified and becomes responsible for the tool. Project Leads can assign on their own projects.</p>
        </div>
      </Dialog>
    </>
  );
}
