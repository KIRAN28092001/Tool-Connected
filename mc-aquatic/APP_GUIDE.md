# MC Aquatic

Construction tool inventory, requests, approvals, transfers, barcode tracking and project-level accountability.

**Stack:** Next.js 15 (App Router, TypeScript, Tailwind CSS) · Supabase (PostgreSQL, Auth, Storage, Realtime, RLS, Edge Functions, pg_cron) · Code 128 barcodes (JsBarcode + jsPDF) · camera scanning (html5-qrcode / native BarcodeDetector).

---

## Features

| Area | What it does |
| --- | --- |
| **Auth** | E-mail/password sign-in, **badge (Employee ID) scan sign-in**, forgot/reset password, "remember me" (session-only cookies when unchecked), protected routes, role-based landing dashboards, logout. |
| **Dashboards** | Labor: *Request Tool*, *Scan*, ready-for-collection, My Active Tools, My Project. Project Lead: pending approvals, transfers to acknowledge/review, overdue tools, project allocation. Admin / Inventory Manager: company KPIs (total, available, checked-out, pending, overdue, needs attention), tools by project, low-stock & maintenance alerts, recent activity. |
| **Catalog / requests** | Instant client-side search across name, brand, category, parent code, unit barcode, serial, project, location; filters (category, availability, project, condition, location) and sorts (availability, name, recently added, most requested, category, project). Camera scan opens a request for that exact unit. Unavailable tools show who holds each unit, project, checkout date, due date and the **request queue** (names masked for labor outside their projects). |
| **Request → pick → collect workflow** | Field request (search or scan) → a unit is *held* (Pending Approval) → Project Lead approves/rejects with comment → a warehouse **pick ticket** is created and Inventory Managers are alerted → the tool crib walks a printable **pick list** grouped by shelf and scans each unit to **stage** it (any available unit of that tool can be picked; the reservation follows the unit actually pulled) → the requester is notified *Ready for pickup* and the collection clock starts → the employee scans the **exact** staged unit → **Checked Out**. Employees cannot collect before the pick; staff collecting on someone's behalf pick and issue in one step. Uncollected staged tools expire back to stock. When nothing is free the request queues; returned units are auto-offered to the next request and go through the pick queue. |
| **Registration, e-mail code & approval** | Anyone can **Create an account** (name, e-mail, phone, trade, a note about their project, password). Supabase e-mails a **verification code**; the person enters it on the register screen (resend after 60 s). Verified registrations land in **Users & Roles → Registrations awaiting approval**, where an Admin sets the role, badge ID and projects and **approves** (or rejects with a reason) — the person is e-mailed either way. Nobody can use the app until approved. **Admin invitations follow the same path:** the invite e-mail contains a code, the invitee enters it at `/accept-invite`, sets a password, and then waits for approval. |
| **Serial numbers & warranty** | Each physical unit can carry the **manufacturer serial number** (typed, or scanned from the tool's own barcode with the camera), a **purchase date** and a **warranty expiration date**. These are administrative only — checkout still uses the generated MC Aquatic label. Entered per unit when adding a tool or adding units, editable on the unit page. Inventory shows warranty status in **green (active)** or **red (expired)**, with filters for active/expired warranties; duplicate serials and warranty-before-purchase dates are rejected. |
| **Transfers** | Holder initiates (barcode, receiver, project, reason, condition, notes, photos) → unit **In Transfer** → receiver accepts by scanning or confirming (or declines) → lead/IM notified → lead approves, rejects (custody reverts) or flags. Full custody chain is preserved. |
| **Check-in / returns** | Scan to return with condition Good / Damaged / Needs Maintenance / Missing, notes and photo evidence. Non-good returns block checkout, open a maintenance work order where relevant, and alert the Project Lead + Inventory Managers. |
| **Inventory** | Parent tool + individual units. Parent code auto-generated from brand + type (`MIL-DRL-101`), units `MIL-DRL-101-01…`. Never duplicated (advisory lock + unique constraint). Photos in Supabase Storage. Add units, edit, archive, maintenance, status changes (damaged/missing/retired/clear). |
| **Barcode Label Center** | Code 128 label preview, **PDF** (thermal roll one-per-page or Letter sheet grid) and **PNG** export, 2×1 / 3×2 / 4×6 sizes, parent shelf labels, print counts. Every label is laid out to fit its stock (safe margins, bars sized to the space left), and **Print** opens the exact-size PDF — print at *Actual size / 100 %* so nothing is cropped. |
| **Excel import** | *Inventory → Import from Excel*: download the template, fill one row per tool type (name, brand, category, model, quantity, purchase date/value, supplier, project code, location, warranty, serial numbers…), upload `.xlsx` or `.csv`. Every row is validated and previewed first; the import is all-or-nothing and creates the parent codes and one barcoded unit per quantity, with a one-click link to print their labels. |
| **Assign tools to people** | Admins, Inventory Managers and Project Leads can hand a tool straight to a person — from the tool's inventory/unit page (*Assign*) or from a person's page (*Assign a tool*). Uses the audited direct-checkout workflow; the person is notified. |
| **New tool requests** | If the tool isn't in the catalog, anyone can *Request a new tool*: name, brand, model, purpose, quantity, project, needed-by date and a product link. Project Leads and Inventory Managers review it under *Requests → New tool requests* (approve → ordered → received, or reject with a reason); once received it can be linked to the new catalog item and the requester is notified. |
| **Complete / delete projects** | *Mark complete* (Admin or the project's lead) makes the project inactive, cancels its open requests, moves its tools to company stock with no project, and lists **every person and tool not yet returned** — with *Send return reminder* and *Download list (CSV)*. Admins can *Delete* a project that has no tool history (otherwise completing it keeps the records). |
| **People** | Admins, Inventory Managers and Project Leads get a *People* page with tools-held / overdue counts per person; clicking anyone shows every tool they hold **across all projects**, grouped by project, plus their history. |
| **Scanner** | Collect, Return, Receive transfer, Issue (walk-up checkout for IM/leads/admin), Look up. Camera + manual entry + USB/Bluetooth wedge scanners. |
| **Notifications** | Realtime in-app (Supabase Realtime) with unread badge, toasts, deep links, read/unread, clear. E-mail via Edge Function + Resend for: new request, approved/rejected, ready for collection, transfer initiated/completed/rejected/flagged, overdue, damaged/missing, maintenance due. |
| **Reports** | Availability by type & project, checked out by employee, utilization (90 days), overdue, missing/damaged/maintenance, transfer history, requests by project & employee — each exportable to **CSV** and **PDF**. |
| **Audit** | Immutable audit log of every workflow step and master-data change (with field-level diffs); per-unit activity timeline on every unit page. |
| **Admin** | Users & roles (invite users, resend/revoke invitations, change role, deactivate, send reset e-mail, badge IDs), project team management, organization settings, tool categories. |
| **UX / a11y** | Mobile-first, bottom nav on phones, persistent sidebar on desktop, 44–60 px touch targets for gloved hands, high-contrast status colors with text labels, dark/light mode, skip link, visible focus rings, labelled inputs, `aria-live` toasts, confirmation dialogs for checkout/transfer/return/destructive actions, reduced-motion support. |

## Roles

| Capability | Admin | Project Lead | Inventory Manager | Labor |
| --- | :-: | :-: | :-: | :-: |
| Browse catalog, request, collect, return, transfer own tools | ✅ | ✅ | ✅ | ✅ |
| Approve / reject requests | ✅ all | ✅ own projects | — | — |
| Review (approve / reject / flag) transfers | ✅ | ✅ own projects | flag | — |
| Add / edit tools, units, maintenance, labels | ✅ | ✅ | ✅ | — |
| Retire units | ✅ | — | ✅ | — |
| Direct issue (walk-up checkout) | ✅ | ✅ own projects | ✅ | — |
| Pick tickets (pull & stage approved tools) | ✅ | ✅ own projects | ✅ | — |
| Invite users | ✅ | — | — | — |
| See full custody details | ✅ | ✅ | ✅ | own projects |
| Reports & audit log | ✅ all | ✅ own projects | ✅ all | — |
| Users, roles, settings, projects | ✅ | team members of own projects | categories | — |

All rules are enforced **in the database** (RLS + `SECURITY DEFINER` workflow functions that check the caller's role) — the UI only mirrors them.

---

## Project structure

```
supabase/
  migrations/
    20261117000001_schema.sql            tables, enums, indexes
    20261117000002_functions.sql         RLS helpers, workflow RPCs, triggers, housekeeping
    20261117000003_rls_views.sql         row level security, grants, v_catalog view
    20261117000004_storage_realtime_cron.sql  buckets, realtime publication, pg_cron job
    20261117000005_security_hardening.sql     advisor fixes (function grants, search_path)
    20261119000006_invites_pick_tickets.sql   invitations, warehouse pick tickets
    20261122000007_serials_warranty_registration.sql  unit serial/warranty, registration approval
  seed.sql                               starter tool categories (no demo data)
  functions/send-notification-email/     Edge Function (Resend e-mail)
  templates/*.html                       verification-code, invitation and password-reset e-mails
  config.toml                            Supabase CLI local config
src/
  app/login, forgot-password, reset-password, auth/*   authentication
  app/(app)/*                            protected application pages
  app/api/admin/users                    admin user creation / reset (service role, server-only)
  app/api/auth/badge                     badge sign-in (server-side e-mail lookup)
  app/api/cron/housekeeping              optional cron fallback
  components/                            UI, shell, barcode, scanner, tool workflows
  lib/                                   Supabase clients, auth guards, types, utils
public/login-bg.jpg                      login background
public/tools/*.svg                       category illustrations used by seed data
```

### Database tables
`profiles, roles, projects, project_members, tool_categories, parent_tools, tool_units, tool_images, tool_requests, request_approvals, checkouts, transfers, transfer_acknowledgments, returns, maintenance_records, notifications, audit_logs, barcode_labels, app_settings, user_invitations, pick_tickets, new_tool_requests` — all with foreign keys, timestamps and `created_by` / `updated_by` where relevant.

### Workflow functions (RPC)
`create_parent_tool, add_tool_units, update_tool_unit, submit_tool_request, decide_tool_request, cancel_tool_request, checkout_scan, direct_checkout, return_tool, initiate_transfer, acknowledge_transfer, review_transfer, cancel_transfer, open_maintenance, complete_maintenance, set_unit_status, record_label_print, mark_notifications_read, admin_update_user, run_housekeeping, dashboard_stats, tool_custody, request_queue_position, import_tools, submit_new_tool_request, update_new_tool_request, complete_project, project_outstanding_tools, remind_project_returns, delete_project, person_custody, people_tool_counts`.
Each one validates input, checks permissions, locks rows, writes the audit log and sends notifications in a single transaction.

---

## Setup

### Prerequisites
- Node.js 20+ and npm
- A Supabase project (free tier works) **or** the [Supabase CLI](https://supabase.com/docs/guides/cli) + Docker for local development

### 1. Install

```bash
npm install
```

```bash
cp .env.example .env.local
```

### 2a. Local Supabase (CLI + Docker)

```bash
supabase start
```

```bash
supabase db reset
```

`db reset` applies all migrations and runs `supabase/seed.sql`. Copy the printed `API URL`, `anon key` and `service_role key` into `.env.local`. Local e-mails (password reset) appear in Inbucket at http://localhost:54324.

### 2b. Hosted Supabase project

1. Create a project at https://supabase.com/dashboard.
2. Link and push the migrations:
   ```bash
   supabase link --project-ref YOUR_PROJECT_REF
   ```
   ```bash
   supabase db push
   ```
   (Or paste each file from `supabase/migrations/` into **SQL Editor** in order.)
3. Starter tool categories: `supabase/seed.sql` (included in `supabase/setup.sql`). There is no demo data in the MC Aquatic copy.
4. **Project Settings → API**: copy URL, `anon` key and `service_role` key into `.env.local`.
5. **Authentication → URL Configuration**: set *Site URL* to your app URL and add `https://YOUR_APP/auth/callback` and `https://YOUR_APP/reset-password` to *Redirect URLs*.
5b. Also add `https://YOUR_APP/accept-invite` to *Redirect URLs* (invitation links land there).
6. **Authentication → Sign In / Providers → Email**: keep **"Allow new users to sign up"** ON and **"Confirm email"** ON (self-registration needs both; every new account still waits for admin approval). Set **Email OTP length** to 6.
7. **Authentication → Email Templates** (recommended — links then work even when opened on a different phone or computer):
   - *Confirm signup*: use `supabase/templates/confirm-signup.html` — it shows the 6-digit `{{ .Token }}` code people type on the register screen. **Required for code verification.**
   - *Invite user*: use `supabase/templates/invite.html` — it shows the `{{ .Token }}` code and links to `/accept-invite`. **Required for invitation codes.**
   - *Reset Password*: use `supabase/templates/recovery.html`, which links to `{{ .SiteURL }}/auth/confirm?token_hash={{ .TokenHash }}&type=recovery&next=/reset-password`
   With Supabase's default templates people receive a link instead of a code; the app still handles those links, but the code flow needs the templates above.
7b. **Authentication → SMTP Settings**: Supabase's built-in e-mail service only delivers to members of your Supabase team and is rate-limited. Configure your own SMTP provider (e.g. Resend, SendGrid, Postmark) before inviting real employees.
7c. The invitation and admin password-reset buttons call the server with `SUPABASE_SERVICE_ROLE_KEY`; make sure it is set wherever the app runs.
8. **Database → Extensions**: `pg_cron` is enabled by migration 4 and schedules `run_housekeeping()` every 10 minutes (reservation expiry, overdue and maintenance-due alerts). If your plan lacks pg_cron, use the Vercel cron below.

### 3. E-mail notifications (optional but recommended)

1. Create a [Resend](https://resend.com) API key and verify your sending domain.
2. Deploy the Edge Function and set its secrets:
   ```bash
   supabase functions deploy send-notification-email --no-verify-jwt
   ```
   ```bash
   supabase secrets set RESEND_API_KEY=re_xxx EMAIL_FROM="MC Aquatic <tools@yourdomain.com>" APP_URL=https://your-app.example.com WEBHOOK_SECRET=a-long-random-string
   ```
3. **Database → Webhooks → Create**: table `public.notifications`, event `INSERT`, type *Supabase Edge Function* → `send-notification-email`, method `POST`, add HTTP header `x-webhook-secret: <WEBHOOK_SECRET>`.

Only notifications flagged `send_email` (important events) are mailed; the result is written back to `notifications.email_status`. E-mail can be switched off globally in **Settings → Organization settings**.

### 4. Run

```bash
npm run dev
```

Open http://localhost:3000. The camera scanner requires HTTPS (or `localhost`).

---

## Deployment (Vercel)

1. Push this repository to GitHub and import it in Vercel (framework: Next.js).
2. Add environment variables: `NEXT_PUBLIC_SUPABASE_URL`, `NEXT_PUBLIC_SUPABASE_ANON_KEY`, `SUPABASE_SERVICE_ROLE_KEY`, `NEXT_PUBLIC_SITE_URL` (your Vercel URL), `CRON_SECRET`.
3. Deploy. `vercel.json` schedules `/api/cron/housekeeping` hourly as a fallback to pg_cron (Vercel sends `Authorization: Bearer $CRON_SECRET`).
4. Update Supabase **Site URL / Redirect URLs** and the Edge Function `APP_URL` to the production domain.

Any Node host works: `npm run build` then `npm start`.

## Security notes
- The service-role key is only read in server code (`src/lib/supabase/admin.ts`, imported with `server-only`) — never exposed to the browser.
- Roles live in `profiles.role`; new users get their role from `app_metadata` (settable only with the service role), and a trigger blocks non-admins from changing role, status, e-mail or badge ID.
- Every table has RLS. Workflow tables have **no** direct insert/update policies — changes go through the audited functions. Internal helpers (`log_audit`, `notify`, …) are not executable by API roles.
- Evidence photos live in a private bucket, served with short-lived signed URLs; uploads are restricted to the user's own folder.
- Badge sign-in resolves the e-mail on the server and still requires the password.
- Security headers (`X-Frame-Options`, `nosniff`, `Referrer-Policy`, `Permissions-Policy` allowing camera on same origin) are set in `next.config.ts`.

## Scripts

| Command | Purpose |
| --- | --- |
| `npm run dev` | Development server |
| `npm run build` | Production build |
| `npm start` | Serve the production build |
| `npm run typecheck` | TypeScript check |
