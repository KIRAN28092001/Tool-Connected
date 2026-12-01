import Link from "next/link";
import { notFound, redirect } from "next/navigation";
import { CalendarClock, Mail, Phone, RotateCcw } from "lucide-react";
import { getProfile } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { PageHeader } from "@/components/ui/PageHeader";
import { Badge } from "@/components/ui/Badge";
import { StatCard } from "@/components/ui/StatCard";
import { ToolImage } from "@/components/ToolImage";
import { ConditionBadge } from "@/components/ui/StatusBadge";
import { Section } from "@/components/lists";
import { AssignToolButton } from "@/components/tools/AssignToolDialog";
import { ROLE_LABEL, fmtDate } from "@/lib/utils";
import type { Role } from "@/lib/types";
import type { Row } from "@/lib/queries";
import { AlertTriangle, Building2, PackageCheck } from "lucide-react";

export default async function PersonPage({ params }: { params: Promise<{ id: string }> }) {
  const { id } = await params;
  const me = await getProfile();
  if (me.role === "labor" && id !== me.id) redirect("/my-tools");
  const supabase = await createClient();
  const { data, error } = await supabase.rpc("person_custody", { p_user: id });
  if (error || !data) notFound();
  const d = data as Row;
  const p = d.profile as Row;
  const active = (d.active ?? []) as Row[];
  const history = (d.history ?? []) as Row[];
  const projects = (d.projects ?? []) as Row[];
  const overdue = active.filter((a) => a.overdue).length;
  const manage = me.role !== "labor";

  // group active tools by project
  const byProject = new Map<string, Row[]>();
  for (const a of active) byProject.set(a.project_name, [...(byProject.get(a.project_name) ?? []), a]);

  return (
    <div className="space-y-5">
      <PageHeader
        back={{ href: manage ? "/people" : "/my-tools", label: manage ? "People" : "My tools" }}
        title={p.full_name}
        subtitle={<>{ROLE_LABEL[p.role as Role]}{p.job_title ? ` · ${p.job_title}` : ""}{p.employee_code ? ` · Badge ${p.employee_code}` : ""}{!p.is_active ? " · INACTIVE" : ""}</>}
        actions={manage && p.is_active ? <AssignToolButton person={{ id: p.id, name: p.full_name }} label="Assign a tool" className="btn btn-primary" /> : undefined}
      />
      <div className="flex flex-wrap gap-4 text-sm">
        <a href={`mailto:${p.email}`} className="link flex items-center gap-1"><Mail className="h-4 w-4" aria-hidden /> {p.email}</a>
        {p.phone && <a href={`tel:${p.phone}`} className="link flex items-center gap-1"><Phone className="h-4 w-4" aria-hidden /> {p.phone}</a>}
      </div>

      <div className="grid gap-3 sm:grid-cols-3">
        <StatCard label="Tools held now" value={active.length} icon={PackageCheck} accent="blue" />
        <StatCard label="Overdue" value={overdue} icon={AlertTriangle} accent={overdue ? "red" : "default"} />
        <StatCard label="Projects" value={projects.filter((x) => x.status !== "completed").length} icon={Building2} hint={projects.filter((x) => x.status !== "completed").map((x) => x.name).join(", ") || "None"} />
      </div>

      <Section title={`Tools ${p.full_name.split(" ")[0]} has right now (${active.length})`}>
        {active.length === 0 ? (
          <p className="py-6 text-center text-sm text-zinc-500">Not holding any tools.</p>
        ) : (
          <div className="space-y-4">
            {[...byProject.entries()].map(([proj, items]) => (
              <div key={proj}>
                <h3 className="mb-2 flex items-center gap-2 text-sm font-extrabold uppercase tracking-wide text-zinc-600 dark:text-zinc-400">
                  {proj} {items[0].project_status === "completed" && <Badge tone="red">Project completed — return these</Badge>}
                </h3>
                <ul className="divide-y divide-zinc-100 dark:divide-zinc-800">
                  {items.map((a) => (
                    <li key={a.checkout_id} className="flex flex-wrap items-center gap-3 py-2.5">
                      <ToolImage src={a.image_url} alt="" className="h-12 w-12 shrink-0" />
                      <div className="min-w-0 flex-1">
                        <Link href={`/units/${a.unit_id}`} className="font-bold hover:underline">{a.tool}</Link>
                        <div className="font-mono text-xs">{a.unit_code}{a.serial_number ? ` · S/N ${a.serial_number}` : ""}</div>
                        <div className={`text-xs ${a.overdue ? "font-bold text-red-700 dark:text-red-400" : "text-zinc-500"}`}>
                          <CalendarClock className="inline h-3 w-3" aria-hidden /> Since {fmtDate(a.checked_out_at)} · due {fmtDate(a.expected_return_date)}{a.overdue ? " (overdue)" : ""}{a.approved_by ? ` · approved by ${a.approved_by}` : ""}
                        </div>
                      </div>
                      <div className="flex items-center gap-2">
                        <ConditionBadge condition={a.condition} />
                        {a.unit_status === "in_transfer" && <Badge tone="orange">In transfer</Badge>}
                        {manage && a.unit_status === "checked_out" && (
                          <Link href={`/scanner?mode=return&code=${encodeURIComponent(a.unit_code)}`} className="btn btn-outline btn-sm"><RotateCcw className="h-4 w-4" aria-hidden /> Check in</Link>
                        )}
                      </div>
                    </li>
                  ))}
                </ul>
              </div>
            ))}
          </div>
        )}
      </Section>

      <Section title="History (last 50)">
        {history.length === 0 ? (
          <p className="py-4 text-center text-sm text-zinc-500">No past checkouts.</p>
        ) : (
          <div className="-mx-4 overflow-x-auto sm:-mx-5">
            <table className="table">
              <thead><tr><th scope="col">Tool</th><th scope="col">Unit</th><th scope="col">Project</th><th scope="col">Out</th><th scope="col">Closed</th><th scope="col">How</th></tr></thead>
              <tbody>
                {history.map((h) => (
                  <tr key={h.checkout_id}>
                    <td className="font-semibold">{h.tool}</td>
                    <td><Link className="font-mono hover:underline" href={`/units/${h.unit_id}`}>{h.unit_code}</Link></td>
                    <td>{h.project_name}</td>
                    <td className="whitespace-nowrap">{fmtDate(h.checked_out_at)}</td>
                    <td className="whitespace-nowrap">{fmtDate(h.returned_at)}</td>
                    <td><Badge tone={h.how === "returned" ? "green" : "orange"} dot={false}>{h.how === "returned" ? "Returned" : "Transferred"}</Badge></td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </Section>
    </div>
  );
}
