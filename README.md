# File Server v2

Phoenix + Ash application MVP with **only GitHub and emailed one-time codes for user
sign-in**. Passwords, password reset, magic links, remember-me strategies and personal
API-key sign-in have been removed. Application keys remain server-to-server
integration credentials; they cannot sign a user into the dashboard.

The UI uses Phoenix-native components styled after shadcn/ui: neutral semantic
colors, bordered cards, consistent controls, focus rings and light/dark/system modes.
DaisyUI is removed. The theme menu is in the header; preference persists across
reloads, tabs and LiveView navigation. No React runtime is required.

## Run locally

Use the Elixir/Erlang versions pinned in `.tool-versions`. From `v2`:

```bash
cd /home/khalid/Desktop/projects/saas/file-server/v2
mix phx.server
```

Development runtime configuration loads this project's `.env` automatically for
`mix phx.server`, `mix setup`, Ecto commands and `mix app.operator`. No manual
`source` command is needed. `./bin/dev` remains an equivalent launcher and works
from any directory using its absolute path. Explicit shell variables take precedence.
`.env` is ignored by Git; use standard dotenv assignments and quotes, not shell
commands or command substitution. Missing/invalid files produce a clear startup
error. Restart Phoenix after changing credentials. Tests and production never load
the development file.

For first-time dependency/database setup, run `mix setup` once. Normal restarts
only need `mix phx.server` or `./bin/dev`.

An exported `DATABASE_URL` overrides development host/port/database/credentials.
For your existing PostgreSQL use a URL such as
`postgresql://USER:PASSWORD@localhost:5432/file_server_v2` (never the v1 database).
Otherwise start the provided fixture database with `docker compose up -d db`;
set `DB_PORT=5434` in the development file to use it, with its postgres/postgres
credentials. Development defaults to `file_server_v2` (`DB_NAME` can override it).
Tests use a separate
`app_test` database on port 5434. Run `mix ecto.migrate` after pulling updates.

## Email through SMTP

Swoosh + `gen_smtp` is the Elixir equivalent of the previous Nodemailer setup.
Use your existing variables:

```dotenv
EMAIL=your-account@gmail.com
EMAIL_PASSWORD=your-gmail-app-password
EMAIL_FROM="File Server"
SMTP_HOST=smtp.gmail.com
SMTP_PORT=465
```

`EMAIL_FROM` is the **display name**; the actual sender address defaults to `EMAIL`.
Use `EMAIL_FROM_ADDRESS` only for an authorized alternate sender. Gmail's supported
app-password setup is described in [Google's instructions](https://support.google.com/accounts/answer/185833).
Do not commit credentials or use an ordinary Gmail account password here.

Port 465 uses implicit TLS, authentication and certificate/hostname verification.
Port 587 uses required STARTTLS with the same verification. When EMAIL and
EMAIL_PASSWORD are both blank, development uses `/dev/mailbox`; with credentials
present it sends actual SMTP email, and those messages aren't saved in the local
mailbox. Partial credentials cause a clear startup configuration error. Production
requires configured SMTP. Tests always use isolated test mail, even if your shell
contains real email credentials.

Sign in at `/sign-in`, enter your email and submit the six-digit code. A successful
first sign-in creates the account. Applications belong directly to users.
Codes expire in ten minutes, allow three wrong attempts, and cannot be replayed.
Resend cooldown is sixty seconds; request limits are five/hour/email and twenty/hour/IP.
A shared sixty/minute/IP limit protects auth POSTs. Challenge-bound HMACs and
PostgreSQL locks protect code storage, rate enforcement and concurrent consumption.
Delivery failures revoke the code and show a generic error without provider secrets.

## GitHub sign-in

Set `GITHUB_CLIENT_ID` and `GITHUB_CLIENT_SECRET` in `.env`. Register the callback:

```text
http://localhost:4000/auth/user/github/callback
```

For another host/port set the matching `GITHUB_REDIRECT_URI`. Production should use
an HTTPS callback and a separate OAuth application. Sign-in is disabled gracefully
until credentials exist.

The adapter requests `read:user,user:email` and fetches the primary email plus its
verification flag from GitHub's `/user/emails`. A verified primary email is required.
GitHub and email-code sign-in share an account when that verified email matches.
An unverified claim cannot register/link an account, and a different GitHub subject
cannot silently replace an already linked provider identity. Returning GitHub users
resolve by their stable provider ID. Provider access/refresh tokens are discarded.

For production setup and private backend connections, see [VPS deployment](docs/deployment.md).

## File Server API

Open `/docs` on your File Server instance for the Scalar API reference. The
[OpenAPI specification](priv/openapi/file-server.yaml) is also served at
`/docs/openapi.yaml`. Run the request examples from a trusted server or terminal.
Use the [agent integration guide](priv/docs/agent-integration.md), also served at `/docs/agent-guide.md`, to build an
application-scoped admin file manager and public file viewing.

## Dashboard and operator tools

- `/dashboard`: application and API-key overview.
- `/dashboard/applications`: application cards, empty state and creation dialog.
- `/dashboard/files`: global private file manager, uploads and bulk actions across applications.
- `/dashboard/files/buckets`: full connected-bucket browsing, folders, previews and downloads.
- `/dashboard/storage`: read-only local/S3 object browser; saving S3 opens its bucket immediately.
- `/dashboard/applications/:id`: application name/settings; `?tab=keys` manages scoped,
  configurable-lifetime keys; `?tab=files` uploads, lists, downloads and deletes private files.
- `/dashboard/profile`: full-width profile editor; GitHub or email-code sign-in.
- `/dashboard/admin`: operator-only user list, ban/unban and signup toggle.

Applications and keys are owner-isolated. There is no workspace layer or switcher.
The previous `/dashboard/settings` route has been removed.

No signup becomes an operator. After verifying your own account, promote it using
the same local database environment:

```bash
mix app.operator you@example.com
```

Refresh/sign in again, then test admin controls with a separate test account.
Bans are rechecked on session loading, dashboard events and key use. Operator
status does not grant access to other users' applications.

For backend application-key testing:

```bash
curl -H "Authorization: Bearer $SERVE_APPLICATION_KEY" \
  http://localhost:4000/api/v2/application
```

This returns the authorized application identity and `storage_ready: true`.
Keep application keys on your backend. For interactive testing, Scalar accepts
a scoped key from the same File Server origin. The self-only `/api/json/users` API now uses the existing GitHub/OTP browser session,
not personal bearer credentials. OpenAPI remains at `/api/json/open_api`.
`/admin`, `/dev/dashboard`, `/dev/mailbox` and LiveDebugger are development tools;
the product admin is `/dashboard/admin`.

## Media previews

File details show JPEG, PNG/APNG, GIF, WebP, AVIF, BMP and ICO images, and offer
native playback for MP4, WebM, Ogg video, QuickTime, MP3, WAV, FLAC, M4A, AAC,
Ogg/Opus and WebM audio where the browser supports the codec. Unsupported formats
can still be downloaded. Optimized variants remain available for supported
static JPEG, PNG and WebP uploads.

## Storage environment

Applications default to private **local storage**. In **Manage → Settings**, choose
a destination and save, test it, or connect an S3-compatible bucket. **Files**
supports uploads (five at a time), a private file browser with filename search,
sortable views (newest, oldest, name, size) and paginated results (25 per page),
private downloads and confirmed deletion. Filters and page persist in the
`?tab=files` URL. Cards show actual file counts. Dashboard updates use owner-scoped PubSub notifications
after backend changes, without recurring dashboard polling.

- `LOCAL_STORAGE_PATH`: private upload root, default `storage/` under the project.
  In production use a writable persistent volume outside public/static assets.
- `MAX_FILE_SIZE_MB`: enforced by LiveView and the storage service, default 50.
  Legacy `NEXT_PUBLIC_MAX_FILE_SIZE` is not used by the Elixir app.
- Existing `S3_ACCESS_KEY_ID`, `S3_SECRET_ACCESS_KEY`, `S3_BUCKET`, `S3_REGION`, and
  `S3_ENDPOINT`: enable **S3 from server environment** in the destination selector.
  Selecting it and saving copies the config into an encrypted destination record.
- Alternatively, **Connect S3 storage** saves credentials entered in the dialog.
  Connections belong to your account and can be selected by multiple applications.
  Create them on Storage without creating an application first. Both paths use
  path-style S3 requests, SigV4 signing and streamed transfers.
- Provider endpoint suffixes supported by default: `amazonaws.com`, `idrivee2.com`,
  numbered IDrive domains such as `idrivee2-28.com`,
  `r2.cloudflarestorage.com`, `digitaloceanspaces.com`, `backblazeb2.com`,
  `wasabisys.com`. Endpoints must be HTTPS and have no path, query or embedded
  credentials. Pasting a hostname without a scheme automatically uses HTTPS.
  For custom/private MinIO hosts, explicitly set comma-separated
  `S3_ALLOWED_HOSTS` on the server. HTTP is permitted only for those explicit hosts.

Buckets must already exist. Upload/download/delete credentials need object Put/Get/Delete permissions.
The Storage browser additionally needs bucket ListBucket permission at bucket root to browse all existing bucket files.
**Test current storage** writes, checks and deletes a tiny object in the app's
namespace; it does not list or import existing bucket contents. Changing the
default destination affects new uploads only. Existing files retain their
original destination and encrypted credential snapshot. Storage locations remain immutable; rotate credentials for manually configured connections via Storage.

Downloads require the owning user's active session and are attachments, never
public static URLs. S3 downloads stream into a bounded temporary file and are
removed after sending. Local files use generated UUID paths, restrictive file
permissions, and reject symlinks and user-provided paths. Files are private, but
this milestone does not encrypt file contents; the vault encrypts S3 credentials.

`STORAGE_ENCRYPTION_KEY` is supported as the vault key; a nonempty `CLOAK_KEY` takes
precedence. It must decode from base64 to exactly 32 bytes. Generate with
`openssl rand -base64 32`, retain it securely across deployments and back it up
separately. Neither key is exposed to the browser.

## Verification

Dependency updates and removal of Cloak are documented in
[Dependency security](docs/dependency-security.md). Credentials use OTP AES-256-GCM
with the existing key and ciphertext format. Run `mix hex.audit` regularly.

```bash
docker compose up -d db
mix precommit
mix assets.build
mix ash.codegen --check
node --test test/js/*_test.mjs
```

Verified: **209 Elixir tests + 16 JavaScript tests**, warnings-as-errors app
compilation, assets and schema consistency. Coverage includes two-connection OTP
consumption, failed mail revocation, TLS configuration, trusted/untrusted GitHub
email linking, disabled routes, application ownership isolation, bans, key revocation and persisted
theme preference. Storage tests cover local I/O, real LiveView upload/download/delete,
S3 signing/streaming with a simulated bucket, encrypted credentials, failures,
endpoint restrictions, size limits, paginated/searchable browser queries,
malformed-input handling and cross-user/application isolation. Browser tests cover
search/sort filtering, page navigation, empty-search state and ownership redirects.
No real
bucket credentials were used for automated verification. Browser host was unavailable, so screenshot/mobile visual QA is
not claimed. A real Gmail delivery and GitHub OAuth callback require configured
credentials and manual/staging verification; no real mail was sent during tests.

See [the project structure guide](docs/project-structure.md) for feature folders,
shared components, and where to edit each screen.

Relevant files: `lib/app_web/features/`, `lib/app/accounts/`, `lib/app/mailer_config.ex`,
`lib/app_web/components/`, `assets/css/app.css`, `assets/js/theme.mjs`.
The full replacement roadmap is under [agent/](agent/README.md). Current behavior
supersedes the earlier five-method authentication plan. Local/S3 browser storage is
implemented, as are scoped `/api/v2/files` routes. The dashboard file browser supports
filename search, sortable views and 25-per-page pagination persisted in the URL.
V1 compatibility is out of scope. Explicit sharing, analytics, optional imports, transfers and backups are future milestones. `/api/v2/application` reports
`storage_ready: true`, `api_version: "v2"` and `sdk_v1_compatible: false`.
Account-wide quotas, durable recovery and private image variants are implemented. See [storage reliability and images](docs/storage-reliability-images.md) for runtime requirements, limits and migration details.

Production additionally needs DATABASE_URL, SECRET_KEY_BASE, TOKEN_SIGNING_SECRET,
PHX_HOST, SMTP credentials and a persistent encryption key. Configure HTTPS/proxy
and database TLS where traffic crosses untrusted networks. V2 deploys independently of v1.
Recheck dependency advisories before deployment and provider changes.

Account creation is available at `/register` with name and email verification,
or GitHub OAuth. Sign-in links to registration. The shared `<.user_menu user={@current_user} />`
component lives in `lib/app_web/components/ui/user_menu.ex`; it shows the GitHub
avatar or the first letter of the display name, with profile and sign-out links.
Run `mix ecto.migrate` after pulling to add the optional `users.avatar_url` column.
Existing GitHub users receive their avatar on their next GitHub sign-in.

The dashboard sidebar sits against the left edge. Use the header toggle to collapse
it to icons on desktop (saved in local storage) or open the mobile drawer. Escape,
the backdrop, and navigation close the mobile drawer.

## Application ownership migration

`mix ecto.migrate` transfers existing applications to their former workspace owner,
preserves application IDs and API-key credentials, and removes workspace tables.
Duplicate slugs for the same owner receive an ID suffix. Workspace membership
history is removed; this migration cannot be rolled back automatically. Back up
an existing database before applying it. The migration was also checked against
a disposable database containing duplicate slugs and an existing API key.

Custom controls live in `components/ui/`: use `<.button>`, `<.input>`, `<.select>`
and `<.dialog>` rather than adding native interactive controls in page templates.
Select uses a custom keyboard-accessible list and a hidden form value; dialogs
handle focus and Escape. The header places the logo before the sidebar toggle.

See [the v2 file API guide](docs/file-api.md) for curl examples, permissions, limits,
response formats and differences from the v1 SDK. API credentials are checked
before upload parsing; requests are limited to 120/minute/key and 300/minute/IP.

File tags are available in the browser and v2 API: tag badges, a shared edit dialog,
and AND filters preserved in the URL. Matching and deduplication ignore case,
preserving the first spelling for display. See [the API guide](docs/file-api.md).
Run `mix ecto.migrate` after pulling to add empty tags to existing files.

Image previews require Python 3 and Elixir/Erlang on the runtime PATH. After pulling, run `mix deps.get` and `mix ecto.migrate` before starting Phoenix. [Quota and image guide](docs/storage-reliability-images.md).

The Files dashboard now includes grid/list views, file details, current-page selection, bulk delete/tag editing, private-link copying and per-file upload outcomes. See [the file management guide](docs/file-management.md). V2 is developed independently; no v1 SDK compatibility layer is planned.

Applications now include a live **Usage & recovery** tab, with storage totals, processing/cleanup issues and queued recovery actions. Account and application summaries use server records. Operators: [monitoring, backup and restore guide](docs/operations.md). Sharing is deferred; no public links were added.

Monitoring instrumentation and how to read its signals: [monitoring guide](docs/monitoring.md).

Simple traffic/speed/error dashboard: run `bin/monitoring start`, then open
http://localhost:3001/d/file-server-simple. Restart Phoenix once after adding the
exporter. See [monitoring](docs/monitoring.md) for history, warning rules and limits.
