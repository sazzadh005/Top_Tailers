# Backend setup (Supabase + AamarPay + SSLCommerz + Cloudinary)

This is the order to do things in. Nothing here has been run against your cloud account: the
code is verified locally (see `TEST_REPORT.md`), and these steps are what you do to deploy it.

## 0. Decision in one paragraph
The backend is **Supabase** (Postgres + Auth + Edge Functions). Reasons: the backend SRS is
relational (unique product codes, one cancellation per order, transactional order placement,
substring search, row-level security), and Supabase runs the secure server-side parts (pricing,
payment verification, signed uploads) on its **free plan**. All Firebase packages, Gradle plugins and
configuration have been removed from the app. Cloudinary stays for images.

## 1. Create the project
1. supabase.com -> new project (note the **project ref** and the database password).
2. Free plan caveats: projects pause after 7 days of inactivity, there are no backups, 500 MB database.
   Fine for a demo/exam; move to Pro (about $25/month) before real customers.

## 2. Apply the database
Run every Supabase CLI command **from the `backend/` folder** (that is where `supabase/` lives).
The CLI cannot be installed with `npm i -g`; use `npx` (no install) or Scoop/Homebrew.
```bash
cd backend
npx supabase@latest login                      # opens a browser; or set SUPABASE_ACCESS_TOKEN
npx supabase@latest link --project-ref <ref>   # asks for the database password from step 1
npx supabase@latest db push                    # applies supabase/migrations/*.sql in order
```
(Windows alternative: `scoop bucket add supabase https://github.com/supabase/scoop-bucket.git && scoop install supabase`, then drop `npx supabase@latest` and type `supabase`.)

To add your own migration later: `npx supabase@latest migration new add_something` creates
`supabase/migrations/<timestamp>_add_something.sql`; write SQL in it and run `db push`. Never edit a migration that was already pushed - add a new one.
Optional demo catalogue (NOT for a real shop): paste `backend/supabase/seed.sql` into the SQL editor.

## 3. Auth settings (Dashboard -> Authentication)
* Email confirmations: **off** (the app signs people in right after registration) - or on, if you
  want verified emails (then registration shows "check your email").
* Minimum password length: **8**. (`backend/supabase/config.toml` holds these; `npx supabase@latest config push`, run from `backend/`, applies it - not exercised here, so check the dashboard afterwards.)
* URL configuration: Site URL and a redirect URL `io.supabase.toptailers://login-callback/`
  (the app's password-reset deep link).

## 4. Create the admin (admins are never self-registered)
Register the admin email in the app, then in **SQL editor** (service role only; customers cannot call this):
```sql
select public.provision_admin('admin@yourshop.com');
```

## 5. Secrets (Edge Function secrets; never in the app or in git)
Copy `backend/supabase/functions/.env.example` to `backend/supabase/functions/.env` (git-ignored), fill it in, then (from `backend/`):
```bash
npx supabase@latest secrets set --env-file supabase/functions/.env
```
* **Cloudinary**: the API secret was pasted into a chat during development - treat it as leaked.
  Console -> Settings -> API Keys: create a new key, put it in the secrets, revoke the old one.
  Also disable the unsigned preset `toptailers_products` (Settings -> Upload -> Upload presets):
  signed uploads replace it.
* **AamarPay**: store id and signature key. The sandbox values are published in AamarPay's sandbox docs;
  production values come from your approved merchant account.
* **SSLCommerz**: `SSLCOMMERZ_STORE_ID` and `SSLCOMMERZ_STORE_PASSWORD` (your sandbox account's test credentials;
  live ones for production with `SSLCOMMERZ_BASE_URL=https://securepay.sslcommerz.com`).
* Customers choose between the two gateways on the payment screen. A gateway whose secrets are not set at all is
  reported to the customer as unavailable, so you can launch with just one. A half-set gateway (id without
  password) makes the function refuse to start, so a typo is never silently ignored.

### 5b. Support chat encryption key (required for Live chat)
Chat messages are stored as AES-256-GCM ciphertext; the key exists ONLY as an Edge Function secret.
```bash
openssl rand -base64 32          # -> CHAT_ENCRYPTION_KEY (32 random bytes, base64)
```
Set `CHAT_ENCRYPTION_KEY` and `CHAT_KEY_VERSION=1` in the secrets file. To rotate: keep `CHAT_ENCRYPTION_KEY` (v1), add
`CHAT_ENCRYPTION_KEY_V2` and set `CHAT_KEY_VERSION=2`; old messages keep decrypting with the version stored on each row. **Losing the key makes
stored chats unreadable - back it up in a secrets manager.** The chat function refuses to start without it.

## 6. Deploy the functions
From `backend/`:
```bash
npx supabase@latest functions deploy payments-initiate
npx supabase@latest functions deploy payments-callback
npx supabase@latest functions deploy cloudinary-sign
npx supabase@latest functions deploy cloudinary-cleanup
npx supabase@latest functions deploy chat
npx supabase@latest functions deploy admin-managers
```
`config.toml` sets `verify_jwt`: on for `payments-initiate`, `cloudinary-sign`, `chat` and `admin-managers`; **off** for
`payments-callback` (AamarPay, SSLCommerz and the customer's browser call it) and `cloudinary-cleanup` (it checks an
admin login or the `x-cron-secret` header itself).

## 7. AamarPay
* Each payment attempt sends AamarPay these URLs automatically (nothing to register for them):
  `https://<ref>.supabase.co/functions/v1/payments-callback?tran=<id>&r=success|fail|cancel`
* **IPN** (server-to-server notice): AamarPay documents that the IPN listener URL is given to them during
  onboarding. Ask AamarPay support to register
  `https://<ref>.supabase.co/functions/v1/payments-callback`. The app works without it (the success redirect
  and the app's status check verify with AamarPay), but IPN makes payments settle even if the customer closes
  the browser before the redirect.
* Sandbox supports only bKash. For production set `AAMARPAY_BASE_URL=https://secure.aamarpay.com` and the live credentials.
* The function verifies every payment with AamarPay's Search Transaction API and checks amount, currency,
  store and transaction id before marking anything paid. Redirect bodies are never trusted.

## 7b. SSLCommerz
* Run migration `20261110000009_multi_gateway_payments.sql` (after the earlier ones) before deploying the functions.
* Each payment attempt sends SSLCommerz the success, fail, cancel and IPN urls automatically
  (`.../payments-callback?tran=<id>&r=success|fail|cancel|ipn`); nothing needs registering for them. If your
  SSLCommerz panel has a store-wide IPN setting, you can also point it at
  `https://<ref>.supabase.co/functions/v1/payments-callback`; the per-payment `ipn_url` already covers it.
* SSLCommerz sends the customer's browser back with a form POST. That body is never trusted: the function takes
  only the transaction reference and asks SSLCommerz's *Transaction Query by Transaction ID* API (using the store
  password) what happened, then the database checks amount, currency and transaction id before marking anything paid.
* `VALID`/`VALIDATED` means paid; `FAILED`/`CANCELLED` failed; `EXPIRED` expired; anything else is "still waiting".
  SSLCommerz marks a few card payments `risk_level = 1` (risky). This build does not hold those back; review them
  in the SSLCommerz panel if you accept cards.
* Refunds are made in the SSLCommerz merchant panel (using the bank transaction id shown on the order), then recorded in the app.

## 8. Cloudinary cleanup job
Uploads that are replaced, or issued but never attached, are queued and destroyed by `cloudinary-cleanup`.
Run it on a schedule (hourly/daily) with the cron secret, e.g. from any scheduler:
```bash
curl -X POST https://<ref>.supabase.co/functions/v1/cloudinary-cleanup -H "x-cron-secret: <CRON_SECRET>"
```
The admin can also call it signed in. (Which scheduler you use - Supabase schedules, pg_cron + pg_net, GitHub Actions - is your choice; none was exercised here.)
Notification purging (older than 30 days) is scheduled by migration 4 **if** the `pg_cron` extension is
enabled (Dashboard -> Database -> Extensions); hiding old notifications does not depend on it.

## 9. Run the app
```bash
flutter pub get
flutter run --dart-define=SUPABASE_URL=https://<ref>.supabase.co --dart-define=SUPABASE_ANON_KEY=<anon key>
flutter build apk --release --dart-define=SUPABASE_URL=... --dart-define=SUPABASE_ANON_KEY=...
```
The anon key is public by design (data is protected by row-level security). With neither value the app shows
a "Backend not configured" screen instead of fake data. Offline demo: `--dart-define=USE_MOCK_DATA=true`
(shows a DEMO DATA banner).

## 10. Local development (needs Docker; not exercised here)
From `backend/`: `npx supabase@latest start`, then `npx supabase@latest db reset` (migrations + `seed.sql`), `npx supabase@latest functions serve`.

## 10b. Managers, complaints and live chat (migrations 12-15)
* Apply all migrations in order (`20261124000012` .. `15`). Migration 12 adds the `manager` role value and must be
  committed before 13 uses it - the Supabase CLI applies each file separately, so this works as is.
* Roles: Senior Manager, Complaint Handler and Chat Support are seeded; the admin can add custom roles in
  Users -> Shop Managers -> Roles & permissions. Permissions: `complaints.view`, `complaints.act`,
  `complaints.internal`, `chat.support`. The admin always holds all of them.
* Create managers in the app (Users -> Shop Managers -> Add manager); the `admin-managers` function creates the
  sign-in. Blocking also disables the sign-in; deleting archives the manager (Deleted managers).
* Working hours / holidays / timezone / the 6 working-hour limit: Service -> Complaints -> Working hours & SLA
  (defaults: Asia/Dhaka, Sat-Thu, 10:00-19:00, 6 h, ticket prefix `TT`; change the prefix in `sla_settings`).
* Auto-escalation runs lazily on every complaint read AND from `pg_cron` every 5 minutes; chat inactivity
  (180 s, `app_settings.chat_inactivity_seconds`) runs lazily and every minute. Enable the `pg_cron` extension
  (Dashboard -> Database -> Extensions) or the scheduled part is skipped (lazy checks still work).
* Realtime: migration 15 adds `chat_messages` and `chat_sessions` to the `supabase_realtime` publication. If your
  project manages publications manually, add them. The app also polls every 6 s as a fallback.
* Complaint images use the `complaint` scope of `cloudinary-sign` (folder `toptailers/complaints/`).

## 10c. Access control, chat lifecycle, complaints, import/export (migrations 16-19)
* Apply `20261126000016` .. `19` after 12-15, then **redeploy all functions** in section 6 (`payments-initiate`,
  `payments-callback`, `cloudinary-sign`, `chat`, `admin-managers`). An old deployment is the most likely cause of
  "Unknown Upload Type", a failing Create Manager and a wrong payment redirect: check the function logs first.
* New permissions: orders/customers/discounts/products/inbox modules, `customers.suspend`, `complaints.create`,
  `chat.history`, `reports.export`, `products.import`. New system role: Customer Service Agent. Admin holds all.
* Suspend/restore managers and customers require a remark; every action is written to `account_actions`.
* Chat: a session closes only when customer AND officer are both inactive for `chat_inactivity_seconds`
  (30-3600, Service -> Chat reports). Customers get no chat history; admins use Service -> Chat reports.
* Customers see a closed complaint for 15 days after closing (in `sla_settings.timezone`).
* Service -> Import / Export: CSV export of orders/customers/complaints (max 5000 rows, truncation is announced);
  bulk product update and manager import validate every row and apply nothing if one row fails.

## 11. Tests
```bash
cd backend && npm install
npm test            # SQL suites (PostgreSQL via PGlite) + Edge Function tests
npm run typecheck
npm run fixtures && npm run contract    # regenerate real-output fixtures; check app<->backend contract
flutter test        # on your machine (could not be run in the build environment)
```
Migrations 12-15 are covered by plain-PostgreSQL suites (they need plain PostgreSQL 16 plus the Supabase shim in `backend/tests/pg/shim.sql`):
```bash
cd backend/tests/pg
PGHOST=<socket> PGPORT=<port> PGUSER=postgres ./run.sh          # RBAC, complaints+SLA, no-manager, chat
PGHOST=<socket> PGPORT=<port> PGUSER=postgres ./concurrency.sh  # unique tickets under parallel submits, chat-close race
cd ../.. && node --test tests/edge/chat.test.ts                  # encryption / Edge handlers (needs a TS loader)
```
