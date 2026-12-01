import Link from "next/link";
import type { Metadata } from "next";
import { ClipboardList } from "lucide-react";
import { getProfile } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { PageHeader } from "@/components/ui/PageHeader";
import { EmptyState } from "@/components/ui/EmptyState";
import { RequestStageBadge } from "@/components/ui/StatusBadge";
import { ToolImage } from "@/components/ToolImage";
import { DecisionButtons } from "@/components/tools/RequestActions";
import { NewToolRequestButton } from "@/components/tools/NewToolRequestDialog";
import { NewToolRequestActions } from "@/components/tools/NewToolRequestActions";
import { Badge } from "@/components/ui/Badge";
import { REQUEST_SELECT, type Row } from "@/lib/queries";
import { cn, fmtDate, timeAgo, REQUEST_META } from "@/lib/utils";
import type { RequestStatus } from "@/lib/types";

export const metadata: Metadata = { title: "Requests & Approvals" };

export default async function RequestsPage({ searchParams }: { searchParams: Promise<{ tab?: string; status?: string }> }) {
  const sp = await searchParams;
  const profile = await getProfile();
  const supabase = await createClient();
  const canApprove = profile.role === "admin" || profile.role === "project_lead";
  const canSeeAll = profile.role !== "labor";
  const tab = sp.tab ?? (canApprove ? "approvals" : "mine");
  const status = sp.status ?? "all";

  let leadProjects: string[] = [];
  if (profile.role === "project_lead") {
    const { data } = await supabase.from("project_members").select("project_id").eq("user_id", profile.id).eq("member_role", "lead");
    leadProjects = ((data ?? []) as Row[]).map((d) => d.project_id);
  }

  let query = supabase.from("tool_requests").select(REQUEST_SELECT).order("created_at", { ascending: false }).limit(200);
  if (tab === "mine") query = query.eq("requester_id", profile.id);
  if (tab === "approvals") {
    query = query.eq("status", "pending").order("created_at", { ascending: true });
    if (profile.role === "project_lead") query = query.in("project_id", leadProjects.length ? leadProjects : ["00000000-0000-0000-0000-000000000000"]);
  }
  if (status !== "all" && tab !== "approvals") query = query.eq("status", status);
  const { data } = await query;
  const rows = (data ?? []) as Row[];

  // New-tool requests (tools the company doesn't have yet)
  let newReqs: Row[] = [];
  let newReqTools: Row[] = [];
  let newReqProjects: { id: string; name: string }[] = [];
  let newReqCategories: Row[] = [];
  if (tab === "new") {
    const staffRole = profile.role === "admin" || profile.role === "inventory_manager";
    const [nr, tl, pm, ap, cats] = await Promise.all([
      supabase.from("new_tool_requests").select("*, requester:profiles!new_tool_requests_requester_id_fkey(id, full_name), reviewer:profiles!new_tool_requests_reviewed_by_fkey(full_name), project:projects(id, name), category:tool_categories(name), tool:parent_tools(id, name, parent_code)").order("created_at", { ascending: false }).limit(200),
      canSeeAll ? supabase.from("parent_tools").select("id, name, parent_code").eq("is_archived", false).order("created_at", { ascending: false }).limit(300) : Promise.resolve({ data: [] }),
      supabase.from("project_members").select("project:projects(id, name, status)").eq("user_id", profile.id),
      staffRole ? supabase.from("projects").select("id, name, status").in("status", ["active", "planning"]).order("name") : Promise.resolve({ data: [] }),
      supabase.from("tool_categories").select("id, name").order("name"),
    ]);
    newReqs = (nr.data ?? []) as Row[];
    newReqTools = (tl.data ?? []) as Row[];
    newReqCategories = (cats.data ?? []) as Row[];
    newReqProjects = staffRole
      ? ((ap.data ?? []) as Row[]).map((p) => ({ id: p.id, name: p.name }))
      : ((pm.data ?? []) as Row[]).map((m) => m.project).filter((p) => p && ["active", "planning"].includes(p.status)).map((p: Row) => ({ id: p.id, name: p.name }));
  }
  const NEW_STATUS: Record<string, { label: string; tone: "yellow" | "green" | "blue" | "purple" | "red" | "gray" }> = {
    submitted: { label: "Submitted", tone: "yellow" }, approved: { label: "Approved — to buy", tone: "purple" }, ordered: { label: "Ordered", tone: "blue" },
    received: { label: "Received", tone: "green" }, rejected: { label: "Rejected", tone: "red" }, cancelled: { label: "Cancelled", tone: "gray" },
  };

  const tabs = [
    ...(canApprove ? [["approvals", "Awaiting my approval"]] : []),
    ["mine", "My requests"],
    ...(canSeeAll ? [["all", profile.role === "project_lead" ? "My projects" : "All requests"]] : []),
    ["new", "New tool requests"],
  ];

  return (
    <div className="space-y-4">
      <PageHeader title="Requests & Approvals" subtitle="Track tool requests from submission to collection." actions={<Link href="/catalog" className="btn btn-primary">New request</Link>} />
      <nav className="flex gap-2 overflow-x-auto" aria-label="Request views">
        {tabs.map(([k, l]) => (
          <Link key={k} href={`/requests?tab=${k}`} aria-current={tab === k ? "page" : undefined} className={cn("chip shrink-0", tab === k ? "border-brand-charcoal bg-brand-charcoal text-white dark:border-brand-yellow dark:bg-brand-yellow dark:text-black" : "border-zinc-300 bg-white dark:border-zinc-700 dark:bg-zinc-900")}>
            {l}
          </Link>
        ))}
      </nav>
      {tab !== "approvals" && tab !== "new" && (
        <div className="flex gap-2 overflow-x-auto pb-1" role="group" aria-label="Filter by status">
          {(["all", ...Object.keys(REQUEST_META)] as (RequestStatus | "all")[]).map((s) => (
            <Link key={s} href={`/requests?tab=${tab}&status=${s}`} aria-current={status === s ? "true" : undefined} className={cn("chip shrink-0 text-xs", status === s ? "border-brand-yellow bg-brand-yellow text-black" : "border-zinc-300 dark:border-zinc-700")}>
              {s === "all" ? "All statuses" : REQUEST_META[s].label}
            </Link>
          ))}
        </div>
      )}

      {tab === "new" ? (
        <section className="space-y-3" aria-label="New tool requests">
          <div className="flex flex-wrap items-center justify-between gap-2">
            <p className="text-sm text-zinc-600 dark:text-zinc-400">Tools the company doesn&apos;t have yet. Project Leads and the tool crib review, order and add them to inventory.</p>
            <NewToolRequestButton projects={newReqProjects} categories={newReqCategories} className="btn btn-primary" />
          </div>
          {newReqs.length === 0 ? (
            <EmptyState icon={ClipboardList} title="No new tool requests">When someone needs a tool that isn&apos;t in the catalog, their request shows up here.</EmptyState>
          ) : (
            <ul className="space-y-3">
              {newReqs.map((n) => {
                const st = NEW_STATUS[n.status] ?? NEW_STATUS.submitted;
                const canReview = profile.role === "admin" || profile.role === "inventory_manager" || leadProjects.includes(n.project_id);
                return (
                  <li key={n.id} className="card card-pad">
                    <div className="flex flex-col gap-3 sm:flex-row sm:items-start sm:justify-between">
                      <div className="min-w-0">
                        <div className="flex flex-wrap items-center gap-2">
                          <span className="font-mono text-sm font-bold">{n.request_number}</span>
                          <span className="font-extrabold">{n.quantity}× {n.tool_name}</span>
                          <Badge tone={st.tone}>{st.label}</Badge>
                        </div>
                        <p className="text-sm text-zinc-700 dark:text-zinc-300">
                          {[n.brand, n.model_number].filter(Boolean).join(" · ") || "Brand/model not specified"}{n.category ? ` · ${n.category.name}` : ""}
                        </p>
                        <p className="mt-1 text-sm"><span className="font-semibold">Purpose:</span> {n.purpose}</p>
                        <p className="text-xs text-zinc-500">
                          {n.requester?.full_name} · {n.project?.name} · {timeAgo(n.created_at)}{n.needed_by ? ` · needed by ${fmtDate(n.needed_by)}` : ""}
                          {n.reference_link && <> · <a className="link" href={n.reference_link} target="_blank" rel="noreferrer noopener">product link</a></>}
                        </p>
                        {n.notes && <p className="text-xs text-zinc-500">Note: {n.notes}</p>}
                        {n.review_comment && <p className="mt-1 rounded-lg bg-zinc-100 px-2 py-1 text-xs dark:bg-zinc-800">{n.reviewer?.full_name ?? "Reviewer"}: “{n.review_comment}”</p>}
                        {n.tool && <p className="mt-1 text-sm">Now in catalog: <Link className="link" href={`/catalog/${n.tool.id}`}>{n.tool.parent_code} — {n.tool.name}</Link></p>}
                      </div>
                      <NewToolRequestActions req={n} canReview={canReview} canCancel={n.requester_id === profile.id || canReview} tools={newReqTools} />
                    </div>
                  </li>
                );
              })}
            </ul>
          )}
        </section>
      ) : rows.length === 0 ? (
        <EmptyState icon={ClipboardList} title={tab === "approvals" ? "No requests waiting for approval" : "No requests found"}>
          {tab === "mine" ? "Find a tool in the catalog and tap Request." : "New requests will appear here in real time."}
        </EmptyState>
      ) : (
        <ul className="space-y-3">
          {rows.map((r) => (
            <li key={r.id} className="card card-pad">
              <div className="flex flex-col gap-3 sm:flex-row sm:items-center">
                <Link href={`/requests/${r.id}`} className="flex min-w-0 flex-1 items-center gap-3">
                  <ToolImage src={r.parent?.image_url} alt="" className="h-16 w-16 shrink-0" />
                  <div className="min-w-0">
                    <div className="flex flex-wrap items-center gap-2">
                      <span className="font-extrabold">{r.parent?.name}</span>
                      <RequestStageBadge status={r.status} pick={r.pick} />
                    </div>
                    <p className="text-sm text-zinc-700 dark:text-zinc-300">
                      <span className="font-semibold">{r.requester?.full_name}</span> · {r.project?.name} · due back {fmtDate(r.expected_return_date)}
                    </p>
                    <p className="truncate text-xs text-zinc-500">
                      {r.request_number} · {timeAgo(r.created_at)} · “{r.reason}”{r.unit?.unit_code ? ` · unit ${r.unit.unit_code}` : " · queued (no unit free)"}
                    </p>
                  </div>
                </Link>
                {tab === "approvals" && r.requester_id !== profile.id && (
                  <DecisionButtons requestId={r.id} requestNumber={r.request_number} toolName={r.parent?.name} requester={r.requester?.full_name} />
                )}
              </div>
            </li>
          ))}
        </ul>
      )}
    </div>
  );
}
