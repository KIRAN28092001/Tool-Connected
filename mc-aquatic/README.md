# MC Aquatic — Tool Tracking (separate copy of ToolConnected)

This folder holds a **separate** copy of the ToolConnected database for MC Aquatic.
It runs on its own Supabase project (on a different Supabase account), so nothing here
touches the existing ToolConnected app or its data.

## What's here

| File | Purpose |
| --- | --- |
| `supabase/setup.sql` | **One file to paste** into the new project. All 10 migrations plus the starter categories, in order. |
| `supabase/migrations/*.sql` | The same 10 migrations as separate files (for the Supabase CLI, if you prefer it). |
| `supabase/seed.sql` | The 14 starter tool categories (already included in `setup.sql`). |

What gets created: tables for projects, crews, tool categories, tools and tool units, barcode labels, tool
requests and approvals, pick tickets, checkouts, transfers, returns, maintenance, new-tool requests, user
invitations, notifications and audit history. Also the access rules (row-level security), all the workflow
functions, the `tool-images` and `evidence` storage buckets, live updates (Realtime), and the
10-minute housekeeping job (expired reservations, overdue reminders, maintenance due).

**Not copied:** ToolConnected's users, projects, tools, checkouts and history. MC Aquatic starts empty.

### Differences from ToolConnected

- Organization name setting is **"MC Aquatic"** (was "Tool Connected Construction").
- Three notification messages say "MC Aquatic" instead of "Tool Connected"
  (invitation accepted, registration approved, registration rejected).

Everything else is identical.

## Live project (installed 2026-12-01)

- Supabase project: `toolconnected@gmail.com's Project`, ref `armnorlqjjwacqcvdspp` (us-west-2)
- Project URL: `https://armnorlqjjwacqcvdspp.supabase.co`
- Publishable key (safe for the browser): `sb_publishable_lDmxBinAlXKqN01uwtvRHg_qEvVK_6q`
- `setup.sql` has been run there and checked against ToolConnected: 63 functions, 45 access rules,
  22 triggers, 325 columns, both storage buckets, the housekeeping job and live updates all match.
- First admin: sai@mcaquatic.com (active, approved; no password yet — set it with "Forgot password" once the app is hosted).
- Still to do: Site URL (once the app is hosted), custom SMTP for e-mail.

## Setting up the new Supabase project (manual steps, for reference)

1. In the **new** Supabase account, create a project (any name, e.g. `mc-aquatic-tools`).
2. Open **SQL Editor → New query**, paste the whole of `supabase/setup.sql`, click **Run**. Run it once only.
   Expected notices such as "does not exist, skipping" are normal.
3. **Authentication → Sign In / Providers → Email**: keep e-mail sign-in on and "Confirm email" on
   (self-registration waits for an e-mail code, then admin approval).
4. **Authentication → URL Configuration**: set the Site URL to wherever the MC Aquatic app will be hosted.
5. Create the first admin. In **Authentication → Users → Add user**, add the admin's e-mail and password with
   "Auto confirm" ticked. Then in SQL Editor run (replace the e-mail):

   ```sql
   update auth.users set raw_app_meta_data = raw_app_meta_data || '{"role":"admin"}' where email = 'admin@example.com';
   update public.profiles set role = 'admin', is_active = true, approval_status = 'approved',
          email_verified_at = now() where email = 'admin@example.com';
   ```

6. Optional, in **Table editor → app_settings**: set `support_email` to MC Aquatic's support address.
7. From **Project Settings → API**, copy the **Project URL** and the **anon / publishable key**.
   The app front end needs these two values (the anon key is safe to use in a browser; never use the
   `service_role` key in the front end).

## Still needed: the app front end

This repo does not contain the ToolConnected web app's screens. Once its source is available, it
gets copied here and pointed at the new project URL and anon key from step 7.
