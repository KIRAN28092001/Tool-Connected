import type { Metadata } from "next";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { PageHeader } from "@/components/ui/PageHeader";
import { ParentToolForm } from "@/components/tools/ParentToolForm";
import type { Row } from "@/lib/queries";

export const metadata: Metadata = { title: "Add Tool" };

export default async function NewToolPage({ searchParams }: { searchParams: Promise<{ name?: string; brand?: string; model?: string; qty?: string }> }) {
  const sp = await searchParams;
  await requireRole(["admin", "inventory_manager", "project_lead"]);
  const supabase = await createClient();
  const [{ data: categories }, { data: projects }] = await Promise.all([
    supabase.from("tool_categories").select("id, name, code, image_url").order("name"),
    supabase.from("projects").select("id, name, status").order("name"),
  ]);
  return (
    <div>
      <PageHeader back={{ href: "/inventory", label: "Inventory" }} title="Add a tool" subtitle="A unique parent code and an individual barcode for every unit are generated automatically." />
      <ParentToolForm categories={(categories ?? []) as Row[]} projects={((projects ?? []) as Row[]).filter((p) => p.status !== "completed")} prefill={{ name: sp.name, brand: sp.brand, model_number: sp.model, quantity: sp.qty }} />
    </div>
  );
}
