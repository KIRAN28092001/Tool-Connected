-- MC Aquatic: remove em dashes from messages the database writes (notifications, audit log, errors).
-- Rewrites every public function whose body contains an em dash, keeping its grants, security and search_path
-- (CREATE OR REPLACE from pg_get_functiondef). Specific phrases first, then a generic fallback.
do $$
declare
  r record;
  d text;
begin
  for r in
    select p.oid from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public' and p.prokind = 'f' and p.prosrc like '%—%'
  loop
    d := pg_get_functiondef(r.oid);
    d := replace(d, 'Approved — ready for collection', 'Approved and ready for collection');
    d := replace(d, 'No unit is free yet — you will be notified', 'No unit is free yet. You will be notified');
    d := replace(d, 'The warehouse is picking it — you will be notified', 'The warehouse is picking it. You will be notified');
    d := replace(d, ' — due back ', ', due back ');
    d := replace(d, ' — back in service', ' (back in service)');
    d := replace(d, ' — retired', ' (retired)');
    d := replace(d, 'Unit % is % — return or release it first', 'Unit % is %. Return or release it first');
    d := replace(d, 'Unit % is % — scan the reserved unit', 'Unit % is %. Scan the reserved unit');
    d := replace(d, ' — pick from ', '. Pick from ');
    d := replace(d, 'tool(s) from it — please return them', 'tool(s) from it. Please return them');
    d := replace(d, ' marked complete — ', ' marked complete: ');
    d := replace(d, ' — ', ': ');   -- e.g. 'NTR-3001: <project>. Purpose: ...'
    d := replace(d, '—', '-');
    execute d;
  end loop;
end $$;
