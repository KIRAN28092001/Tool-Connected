import { Badge } from "@/components/ui/Badge";
import { warrantyStatus } from "@/lib/utils";

export function WarrantyBadge({ expires, short = false }: { expires: string | null | undefined; short?: boolean }) {
  const w = warrantyStatus(expires);
  const label = short ? (w.active === null ? "No info" : w.active ? "Active" : "Expired") : w.label;
  return (
    <Badge tone={w.tone} dot={w.active !== null}>
      <span className="sr-only">Warranty: </span>
      {label}
    </Badge>
  );
}

/** Parent-level summary: green active count, red expired count, grey unknown. */
export function WarrantySummary({ active, expired, unknown }: { active: number; expired: number; unknown: number }) {
  if (!active && !expired && !unknown) return <span className="text-xs text-zinc-500">-</span>;
  return (
    <span className="flex flex-wrap gap-1">
      {active > 0 && <Badge tone="green">{active} active</Badge>}
      {expired > 0 && <Badge tone="red">{expired} expired</Badge>}
      {unknown > 0 && <Badge tone="gray" dot={false}>{unknown} no info</Badge>}
    </span>
  );
}
