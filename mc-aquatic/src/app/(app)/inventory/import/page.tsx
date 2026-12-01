import type { Metadata } from "next";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { PageHeader } from "@/components/ui/PageHeader";
import { ImportTools } from "./ImportTools";
import type { Row } from "@/lib/queries";

export const metadata: Metadata = { title: "Import Tools" };

export default async function ImportToolsPage() {
  await requireRole(["admin", "inventory_manager", "project_lead"]);
  const supabase = await createClient();
  const [{ data: categories }, { data: projects }, { data: serials }] = await Promise.all([
    supabase.from("tool_categories").select("id, name, code, image_url").order("name"),
    supabase.from("projects").select("id, name, code, status").order("code"),
    supabase.from("tool_units").select("serial_number").not("serial_number", "is", null),
  ]);
  return (
    <div className="space-y-4">
      <PageHeader back={{ href: "/inventory", label: "Inventory" }} title="Import tools from Excel" subtitle="Upload a spreadsheet and every tool gets a parent code and an individual barcode per unit, automatically." />
      <ImportTools
        categories={(categories ?? []) as Row[]}
        projects={((projects ?? []) as Row[]).filter((p) => p.status !== "completed")}
        existingSerials={((serials ?? []) as Row[]).map((s) => String(s.serial_number).toUpperCase())}
      />
    </div>
  );
}
