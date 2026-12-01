import Link from "next/link";
import type { Metadata } from "next";
import { Search, Users } from "lucide-react";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { PageHeader } from "@/components/ui/PageHeader";
import { EmptyState } from "@/components/ui/EmptyState";
import { Badge } from "@/components/ui/Badge";
import { ROLE_LABEL, cn } from "@/lib/utils";
import type { Role } from "@/lib/types";
import type { Row } from "@/lib/queries";

export const metadata: Metadata = { title: "People" };

export default async function PeoplePage({ searchParams }: { searchParams: Promise<{ q?: string; holding?: string; project?: string }> }) {
  const sp = await searchParams;
  await requireRole(["admin", "inventory_manager", "project_lead"]);
  const supabase = await createClient();
  const [{ data: people }, { data: counts }, { data: members }, { data: projects }] = await Promise.all([
    supabase.from("profiles").select("id, full_name, email, role, job_title, employee_code, phone").eq("is_active", true).eq("approval_status", "approved").order("full_name"),
    supabase.rpc("people_tool_counts"),
    supabase.from("project_members").select("user_id, project_id, member_role, project:projects(name, status)"),
    supabase.from("projects").select("id, name").in("status", ["active", "planning", "on_hold"]).order("name"),
  ]);
  const countBy = new Map(((counts ?? []) as Row[]).map((c) => [c.user_id, c]));
  const projectsOf = (id: string) => ((members ?? []) as Row[]).filter((m) => m.user_id === id && m.project?.status !== "completed");
  const q = (sp.q ?? "").trim().toLowerCase();
  const list = ((people ?? []) as Row[]).filter((p) => {
    if (q && ![p.full_name, p.email, p.employee_code, p.job_title].join(" ").toLowerCase().includes(q)) return false;
    if (sp.holding === "1" && !countBy.get(p.id)?.active_count) return false;
    if (sp.holding === "overdue" && !countBy.get(p.id)?.overdue_count) return false;
    if (sp.project && !projectsOf(p.id).some((m) => m.project_id === sp.project)) return false;
    return true;
  });
  const qs = (over: Record<string, string>) => "/people?" + new URLSearchParams(Object.entries({ ...sp, ...over }).filter(([, v]) => v) as [string, string][]).toString();

  return (
    <div className="space-y-4">
      <PageHeader title="People" subtitle="Everyone in the company and the tools they're holding. Click a person to see all their tools across every project." />
      <form action="/people" className="card card-pad flex flex-col gap-2 sm:flex-row">
        <div className="relative flex-1">
          <label htmlFor="pp-q" className="sr-only">Search people</label>
          <Search className="pointer-events-none absolute left-3 top-1/2 h-5 w-5 -translate-y-1/2 text-zinc-500" aria-hidden />
          <input id="pp-q" name="q" defaultValue={sp.q} className="input pl-10" placeholder="Name, e-mail, badge ID, trade…" />
        </div>
        <label htmlFor="pp-project" className="sr-only">Project</label>
        <select id="pp-project" name="project" defaultValue={sp.project ?? ""} className="input sm:w-56">
          <option value="">All projects</option>
          {((projects ?? []) as Row[]).map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}
        </select>
        {sp.holding && <input type="hidden" name="holding" value={sp.holding} />}
        <button className="btn btn-primary">Search</button>
      </form>
      <nav className="flex gap-2 overflow-x-auto" aria-label="Filter people">
        {[["", "Everyone"], ["1", "Holding tools"], ["overdue", "Has overdue tools"]].map(([v, l]) => (
          <Link key={v} href={qs({ holding: v })} aria-current={(sp.holding ?? "") === v ? "page" : undefined} className={cn("chip shrink-0", (sp.holding ?? "") === v ? "border-brand-charcoal bg-brand-charcoal text-white dark:border-brand-yellow dark:bg-brand-yellow dark:text-black" : "border-zinc-300 bg-white dark:border-zinc-700 dark:bg-zinc-900")}>{l}</Link>
        ))}
      </nav>
      {list.length === 0 ? (
        <EmptyState icon={Users} title="No one matches">Try a different search or filter.</EmptyState>
      ) : (
        <ul className="grid gap-3 sm:grid-cols-2 xl:grid-cols-3">
          {list.map((p) => {
            const c = countBy.get(p.id);
            const initials = p.full_name.split(" ").map((s: string) => s[0]).join("").slice(0, 2).toUpperCase();
            return (
              <li key={p.id}>
                <Link href={`/people/${p.id}`} className="card card-pad flex h-full items-start gap-3 transition hover:border-brand-yellow">
                  <span className="flex h-11 w-11 shrink-0 items-center justify-center rounded-full bg-brand-yellow font-bold text-brand-charcoal" aria-hidden>{initials}</span>
                  <div className="min-w-0 flex-1">
                    <div className="font-extrabold">{p.full_name}</div>
                    <div className="truncate text-xs text-zinc-500">{ROLE_LABEL[p.role as Role]}{p.job_title ? ` · ${p.job_title}` : ""}{p.employee_code ? ` · ${p.employee_code}` : ""}</div>
                    <div className="mt-1 truncate text-xs text-zinc-600 dark:text-zinc-400">{projectsOf(p.id).map((m) => m.project?.name).join(", ") || "No active project"}</div>
                    <div className="mt-2 flex flex-wrap gap-1.5">
                      <Badge tone={c?.active_count ? "blue" : "gray"} dot={false}>{c?.active_count ?? 0} tool{c?.active_count === 1 ? "" : "s"} held</Badge>
                      {c?.overdue_count ? <Badge tone="red">{c.overdue_count} overdue</Badge> : null}
                    </div>
                  </div>
                </Link>
              </li>
            );
          })}
        </ul>
      )}
    </div>
  );
}
