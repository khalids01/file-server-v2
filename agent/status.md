# Storage and image milestone status

Completed (2026-11-14):

- Auth: GitHub and email one-time-code sign-in, no passwords, ban rechecks,
  operator admin dashboard.
- Applications: user-owned applications, scoped API keys, application dashboard UI;
  no workspace layer.
- Storage: private local disk and S3-compatible destinations, encrypted S3
  credentials, uploads (max five at a time), private downloads, confirmed deletion,
  destination retention for existing files.
- API: scoped `/api/v2/files` routes and `/api/v2/application` reporting v2
  readiness with `sdk_v1_compatible: false`; keys are server-side only.
- Browser: `?tab=files` is a searchable, sortable, paginated private file browser.
  `App.Storage.files_page/3` applies ownership-scoped filtering (actor + application_id),
  clamps pages and totals reflect the active search. 25 files per page, stable
  created_at/id, filename/id, size/id ordering. Search, sort, page and tag filters
  persist in the URL; upload/delete clamp the current page and keep filters. No native
  selects/dialogs; shared Select and Input components are used. `App.Storage.files/2`
  remains for existing callers.
- Tags: file metadata tags (max 20, trimmed/non-empty, deduplicated, <=64 chars and
  <=256 UTF-8 bytes, no control chars/newlines). v2 upload accepts optional multipart
  `tags` JSON; `PATCH /api/v2/files/:id` requires `files:write`, validates actor +
  application + file scope (including same-owner cross-app denial), authenticates before
  bounded JSON parsing, rejects unknown JSON fields/oversize/malformed tags, and only
  updates metadata. `GET /api/v2/files` supports strict AND `tags[]` filtering and
  includes `tags` in metadata. Tag matching/deduplication ignore case while preserving display spelling. Dashboard file browser shows badges, shared tag edit
  dialog (one-tag-per-line textarea), and tag filtering preserving search/sort/page.
  No v1 SDK compatibility claims.

- Reliability/images: account-wide quota reservations, tracked pending writes and durable Oban cleanup/reconciliation; isolated Image/Vix native previews with orientation, metadata stripping and no upscale; private session and scoped API variants, dashboard previews/status/retry and account usage. See [the guide](../docs/storage-reliability-images.md) for deployment and resource limits.

- File management: URL-persisted grid/list, reusable private previews/placeholders, file details, current-page multi-select, confirmed bulk delete and add/remove/replace tags with partial errors, per-file upload outcomes/reselection, and clipboard feedback. See [the guide](../docs/file-management.md).

- Usage/operations: live application Usage & recovery tab, account/card totals, scoped usage API, queued recovery controls, generic liveness/readiness probes and operator backup tool. PostgreSQL/local backup/restore rehearsal passed. See [operations](../docs/operations.md).

V1 compatibility is explicitly out of scope; the API remains independently versioned v2.

Remaining:

- Real-provider staging and production monitoring/backup scheduling. Sharing is deferred until needed.
- Imports from v1 or remote buckets.
- Backups and transfers.
- Production verification (HTTPS, DATABASE_URL, secrets, persistent vault key,
  real SMTP/GitHub credentials, no real buckets in automated tests).

Verification: 159 Elixir tests, 16 JavaScript tests, asset build and Ash schema checks.
Real-bucket and browser visual checks remain unverified.

## Event-driven refresh and verification — 2026-11-21

Recurring SQL came from DashboardLive polling every three seconds. An initial
30-second idle backoff was superseded by owner-scoped Ash/Phoenix PubSub
invalidations for files, applications, API keys and connections. Storage's
existing post-transaction notification delivery is retained; a 25 ms one-shot
debounce combines bursts. No recurring dashboard polling remains. Backend
changes refresh private file details and usage; reads recheck active ownership.
Multi-node deployments require Phoenix clustering. Direct SQL writes require a
manual reload because they bypass resource notifications.

Verified the image upload → generated preview → authenticated download → tags →
failed delete → cleanup recovery workflow with real local files/native image
processing and LiveView integration tests. Added a Node example client and a
real loopback HTTP test with separate read/write/delete/revoked keys.

Compared v1 S3 connection source without reading credentials or accessing data.
V2 already supports dashboard-created encrypted iDrive e2 connections under
Application → Settings → Connect S3 storage. V1 tests before saving; v2 saves,
selects the destination, then offers Test current storage. Existing simulated
S3 tests verify the dashboard flow and signed I/O. No new compatibility layer
or provider feature was added.

Browser tool returned "browser access host is unavailable"; desktop/mobile
light/dark visual QA remains blocked. Real iDrive e2 testing awaits a dedicated
test application and authorized isolated provider resources; no real bucket
or v1 data was touched.

Command Code DeepSeek V4.1 Flash wrote the example client/API documentation and
ran syntax, missing-key and simulated-response checks. Its initial high-effort
PubSub run produced no edits and was stopped; Codex implemented/reviewed PubSub
and ran the real isolated workflow/API checks. Full verification recorded below.

Final verification: `mix precommit` passed (128 Elixir tests), 16 JavaScript tests
passed, assets built, and `mix ash.codegen --check` passed. Disposable PostgreSQL
was started for these checks and stopped afterward. Existing local config/dev.exs
changes were preserved and excluded from the commit.


## Global Files and Storage navigation — 2026-11-22

Added sidebar Files and Storage routes. Global Files shares the existing scoped
pagination/filtering implementation, adds an application filter and app labels,
and supports private details/downloads, tag editing and confirmed deletion.
PubSub updates reauthorize reads and refresh/close open details; navigation wins
over pending refreshes. Upload/bulk management remains inside each application.

Storage catalogs each owned application's local namespace and existing S3
connections, with read-only physical object/folder browsing and pagination.
Connection creation/testing remains in application settings, linked from cards.
S3 listing is prefix-scoped, signed and bounded; provider XML uses SAX with
DTD/entity rejection. Local paths reject symlinks and traversal. No raw-object
mutations, v1 access or real provider calls were performed.

Roles remain regular user and operator; `/dashboard/admin` and its sidebar link
are operator-only. Operators do not gain cross-user file/storage access.

Command Code DeepSeek V4.1 Flash implemented Global Files and its review fixes
(14 focused tests passed) and drafted S3 listing. The storage run spent excessive
time in discovery and reached its narrowed turn cap; Codex reviewed/corrected
parsing and completed browser integration/security tests. Full checks recorded
below. Browser access host remains unavailable; real iDrive verification pending.

Final checks passed: `mix precommit` (147 Elixir tests), 16 JavaScript tests,
`mix assets.build`, `mix ash.codegen --check`, and `git diff --check`. Tests used
only disposable PostgreSQL on localhost:5434, temporary local files and Req.Test
S3 responses. The disposable DB was stopped afterward; existing config/dev.exs
changes remain local and excluded from the milestone commit.


## Storage connection creation entry point — 2026-11-22

Added a prominent Connect S3 storage button and creation dialog directly to the
Storage page. The form selects an owned application, reuses the existing encrypted
connection service, and immediately shows the saved drive. Public fields survive
validation errors; credentials are not retained in form assigns or rendered back.
An empty account gets an application-creation link. Saving does not contact the
provider or change the default upload destination; application settings still
provide destination selection and connection testing. Added three LiveView tests
for successful encrypted creation, invalid/foreign-app rejection and empty state.

Verified: 150 Elixir tests through `mix precommit`, 16 JavaScript tests, asset
build and Ash codegen check passed. Used only disposable PostgreSQL and fixture
credentials; no provider access. Browser visual verification remains unavailable.


## Reusable user-owned S3 connections — 2026-11-22

S3 connections no longer require or belong to an application. Storage creates them
for the active user, including before any applications exist. All owned connections
are selectable from each application's settings; another user's connections remain
inaccessible. Files retain their original application namespace and destination.
The physical S3 browser lists only the owning user's prefix, with app subfolders.

The existing vault encrypts both access key ID and secret access key as ciphertext
in PostgreSQL. Added a direct database assertion and decrypt verification for an
application-free connection. No plaintext credential storage was introduced.

Added a forward-only migration/snapshot removing connection.application_id. A
seeded disposable pre-migration connection retained its ID, owner, ciphertext and
application reference through the migration; temporary fixtures were removed.
Runtime database migration is left to the operator's normal app environment;
automated checks used only the disposable test database. No real provider access.

Verified: `mix precommit` passed (150 Elixir tests), 16 JavaScript tests passed,
assets built, and Ash schema check passed. Disposable migration preservation
rehearsal passed. No push or Command Code use for this change. Local runtime
DB configuration was preserved; disposable PostgreSQL stopped after checks.


## Saved connections and full bucket Files workflow — 2026-11-22

Fixed an overly narrow S3 browser prefix that hid existing bucket objects. Owner-
authorized connections now list bucket root, folders and continuation pages.
Files has a Browse buckets view with drive selection, grid/list, page-local
name filtering/sorting, private downloads and signature-verified image previews.
Saving S3 immediately navigates to that new bucket even from another drive.
A pending reusable-storage migration now produces an explicit migration message
instead of an unhelpful save failure. The actual runtime DB was not inspected or
migrated; tests use the disposable fixture database only.

Added global Files upload/progress/cancel and current-page multi-select, bulk tag
operations and confirmed deletion across owned applications, retaining failed
selection. Tests cover forged targets/foreign files and partial failures. Raw
bucket objects remain read-only; rename/move/copy/trash/crop/favorites are not
implemented. No real bucket operations, Command Code, new JS or pushes performed.

Verified save → new bucket → existing object with signed fixture requests, second
page and folder navigation, authenticated/tamper/foreign-owner download rejection,
image MIME validation, pending schema errors, uploads, cross-app bulk operations.
Full checks recorded below. Browser host remains unavailable for visual QA.

Server-environment credentials retain user-prefix isolation for listing and raw
reads. Existing immutable reserved names identify those records, and user-supplied
creation rejects the reserved name. A regression proves both filtering and
pre-request rejection of an out-of-scope signed object token. User-entered bucket
credentials get full-bucket read access as requested. No schema migration added.

Final verification passed: `mix precommit` (159 Elixir tests), 16 JavaScript tests,
assets build, Ash schema check and diff whitespace check. Provider-error rendering
keeps the connection name/bucket visible; creation navigates without a redundant
catalog query. Disposable PostgreSQL stopped after checks. Runtime credentials,
actual DB contents and real buckets were not accessed. No push performed.

## Follow-up: disappearing S3 save errors — 2026-11-22

The user reported Save closing the dialog without a connection appearing. Read-only
runtime metadata inspection confirmed the reusable-storage migration is applied
and the running database had zero saved connections; migration lag was not the cause.
The runtime server subsequently stopped and browser tooling remains unavailable.

Found a shared native-dialog defect: showModal adds the client-side `open` attribute,
but subsequent LiveView patches could remove it, hiding validation errors. Preserve
that attribute using LiveView's documented JS.ignore_attributes binding, without
adding custom JavaScript. Storage also now handles the shared close_dialog event
from X/Escape/backdrop instead of crashing, and Save explicitly uses type=submit.

Added regression coverage for the attribute-preservation binding on an error patch
and shared close events. This fixes error visibility; the user's specific rejected
connection has not yet been diagnosed or verified saved. Await its visible error
after a normal server restart. No real provider access or push.

Verification: focused storage/browser tests passed (15), mix precommit passed
(160 Elixir tests), and all 16 JavaScript tests passed. Browser interaction was
not verified. Disposable PostgreSQL was stopped after checks.

## Development environment launcher — 2026-11-22

Added executable bin/dev: resolves the v2 root, loads its trusted shell-compatible
.env, and execs mix phx.server in development mode. Missing .env fails clearly
instead of silently using fallback database credentials. Plain Mix/test commands
keep their existing environment behavior. Updated startup documentation.
Verified shell syntax and isolated fake-environment/fake-Mix fixtures for launch
from another directory, exported variables, arguments and missing .env. Did not
read the real .env, start the real app, access its database, or push.

## S3 hostname input rejection — 2026-11-22

User supplied s3.ap-northeast-1.idrivee2.com. That provider hostname was already
allowed, but the validator required an explicit HTTPS scheme. Bare hostnames now
normalize to HTTPS before validation; explicit HTTP provider endpoints still fail.
Also accept IDrive's documented numbered endpoint family, such as
y7s7.da.idrivee2-28.com (https://www.bmv.idrive.com/s3-storage-e2/rclone).
Lookalike domains, URL credentials, paths, queries and unapproved hosts remain
rejected. Credentials continue through the existing encrypted database path.

mix precommit passed (161 Elixir tests). Added endpoint acceptance/rejection cases
and exercised saving through the dialog with a bare provider hostname against
disposable PostgreSQL and stubbed S3 responses. Real provider/browser verification
remains pending. No real bucket requests or push.

## Files and Storage interface polish — 2026-11-22

Implemented the approved cleanup using v1's storage-browser layout as a reference.
Files now opens uploads in a modal from an icon button, with application selection,
progress, cancellation and results. Closing clears queued files. View buttons are
icons; tag filtering is a compact comma-separated text input. Removed Browse buckets
and updated the empty state.

Storage removes introductory paragraphs, Manage files, All drives and duplicated
connection/bucket labels. A compact toolbar places list/grid, refresh/loading and
information icons at the upper right; breadcrumbs navigate folders. Bucket details
appear on hover/focus (including touch focus), excluding credentials. Added input
placeholders. Grid uses distinct folder/file cards and icon actions. View/filter
patches reuse the loaded page without S3 requests, and navigation retains settings.

Listing uses a 10-second connection timeout and 30-second response timeout, with
one bounded 250ms-delayed retry for transient failures. Authentication/permissions
and not-found responses do not retry. Safe error categories distinguish timeout,
connectivity, temporary provider failure, access denial and missing bucket. Refresh
keeps the prior page visible. The user's intermittent live-provider failure was
not reproduced; the changes cover simulated transient failures without claiming
that timeout was the proven cause.

Verified: mix precommit (167 Elixir tests), 16 JavaScript tests, asset build and
diff whitespace checks passed. New cases cover modal upload/cancellation/reopen,
comma-separated filters, view changes without provider requests, folder state,
retry recovery/bounds, denial without retry, and timeout then refresh recovery.
Tests used disposable PostgreSQL and stubbed S3 only. Browser access host remains
unavailable; visual desktop/mobile/light/dark acceptance and real-provider checks
remain pending. No new JavaScript, Command Code or push. Disposable DB stopped
after verification; existing local development configuration preserved.

## Grouped image cards and gallery — 2026-11-22

Committed the preceding approved cleanup as 096dd8e using khalids01's configured
author/committer identity; excluded existing config/dev.exs edits and did not push.
Then implemented the requested Storage image presentation, following v1's grouped
browser and preview source without reading v1 data or accessing actual buckets.

Generated hash-ID image originals, WebP variants and placeholders now share one
compact card in both list/grid. Clicking opens a wider native dialog with a large
preview, labelled version thumbnails, selected-state controls, sizes and a private
download for the active version. Gallery URLs remain stable while switching.
Cards use v1-style thumbnail sizing, truncation, version counts, compact spacing
and contextual download icons. No new JavaScript or dependencies.

Grouping completes trailing families across provider page boundaries with bounded
lookahead (four raw pages maximum), preserving unread entries in a signed cursor
bound to owner/connection/prefix. Ordinary filenames, unrelated IDs and ambiguous
multiple-original groups stay independent. Oversized previews and unsupported AVIF
previews show download guidance. Existing object authorization/signature/size
boundaries remain enforced; forged gallery names are ignored.

Verified mix precommit (175 tests), then focused grouping/browser checks (28 tests,
including an additional AVIF gallery case) and asset build. Coverage includes
pagination continuity/bounds, cursor tampering/scope, single-card grouping,
version selection, stable URLs, signed downloads, oversized preview, close and
navigation reset. Browser access remains unavailable, so visual QA is pending.
Disposable PostgreSQL was stopped after verification. Gallery work was committed
at the user's request, excluding local config/dev.exs changes. No push or
real-provider operations were performed.

## Dependency security updates — 2026-12-04

Verified the 17 reported advisories against OSV/CNA records and updated the lockfile
to resolve 16: Ash 3.39.1, AshAuthentication 4.15.2, AshSql 0.9.1, Assent 0.3.2,
DBConnection 2.10.3, idna 8.0.0, Phoenix 1.8.17, LiveView 1.2.15, Plug 1.20.4 and
YamlElixir 2.13.0. Supporting dependencies were updated within project constraints.
Direct version floors protect the Ash/authentication/Phoenix fixes. Swoosh 1.30.0
supports idna 8; Assent requires a documented override of AshAuthentication 4's
older constraint. A real Assent callback with simulated GitHub HTTP verifies state,
normalized subject, primary verified email and registration compatibility.

Cloak 1.1.4 has no patched release. CVE-2026-95105 affects AES-CTR; this app already
configures AES-GCM only and normalizes authentication failures. Added tests enforce
GCM-only ciphers, reject CTR ciphertext, and retain the existing tamper-detection
test. No advisory ignore was added: online mix hex.audit reports exactly this one
remaining advisory and exits 1. See docs/dependency-security.md for evidence and
the compatibility override's maintenance requirement.

Verified mix precommit (179 Elixir tests), 16 JavaScript tests, asset build,
Ash codegen check and whitespace checks. New coverage also checks Swoosh/idna
Unicode email rendering and rejects oversized punycode labels. Dependencies emit
some existing/upstream Elixir 1.20 compiler warnings; application checks pass.
No schema changes, real provider calls, credential inspection, live database use,
Command Code or push. Disposable PostgreSQL stopped after verification. Restart
the application after installing dependencies to load the patched code.

## Remove remaining Cloak advisory — 2026-12-05

No patched Cloak release was available. Removed both cloak and the unused ash_cloak
dependency, its formatter import and the supervised vault process. App.Vault is
now a stateless wrapper around OTP :crypto AES-256-GCM. It retains the existing
AES.GCM.V1 envelope, 16-byte IV/tag and AES256GCM authenticated data. Environment
key precedence (CLOAK_KEY over STORAGE_ENCRYPTION_KEY) and the development fallback
remain unchanged. No ciphertext migration or key rotation is required.

Before removing the dependency, performed a fixture-only bidirectional compatibility
rehearsal against Cloak 1.1.4: both implementations decrypted the other's empty,
secret and JSON ciphertext. Added permanent old-release fixtures and checks for
fresh IVs, Unicode/empty round trips, modification of every envelope byte,
truncation, malformed/CTR data, wrong keys and invalid key lengths. Cryptographic
authentication failures return errors without exposing plaintext or key material.

Verified mix precommit (182 tests), Ash codegen check and whitespace checks.
Online mix hex.audit exits 0 with no retired or advisory packages; mix deps.get
also completes without warnings. No advisory ignore or private fork was added.
No .env, live DB, real credentials, provider objects or v1 data were accessed.
Disposable PostgreSQL stopped afterward. No commit, push or Command Code use.
Restart the application to load the dependency and runtime configuration changes;
keep the existing vault key.

## Automatic development environment loading — 2026-12-05

The earlier bin/dev launcher sourced .env only for that launcher; plain mix setup,
Ecto and Phoenix commands still fell back to database defaults. Development runtime
config now parses v2/.env automatically before reading any runtime settings.
Moved DB_USER/DB_PASSWORD/DB_HOST/DB_PORT/database configuration from compile-time
dev.exs into runtime.exs; DATABASE_URL remains the overriding connection setting,
and DB_NAME optionally overrides file_server_v2. Explicit shell values take
precedence. Dotenvy 1.2.1 is development/test-only, with no extra dependencies.
Tests and production skip loading .env. Shell command substitution is disabled;
missing/malformed files fail clearly without logging source content or secrets.

bin/dev uses the same runtime loader rather than sourcing shell code. Plain
mix phx.server, mix setup, Ecto and app.operator tasks no longer need a separate
source step. Updated startup docs. Regression tests evaluate the real runtime
config in isolated VMs with temporary fixture files, covering quoted passwords,
DB fields, URL loading, shell precedence, working-directory independence,
test-mode exclusion and missing/invalid files. No Repo/application is started in
those child VMs; the real .env is never read by the checks.

Verified mix precommit (186 tests), shell syntax, whitespace checks and online
Hex audit (clean). Disposable PostgreSQL on 5434 stopped afterward; the user's
Podman PostgreSQL on 5432 and its credentials were not changed or accessed.
No commit, push or Command Code use. Existing uncommitted vault-removal work
was preserved.


## Upload feedback, application gallery and primary compression — 2026-12-05

New static PNG/JPEG/WebP uploads compress the primary in the isolated libvips
process using v1-style settings and a 2560 px maximum edge. Larger encoded results
fall back to source bytes. Existing stored uploads are not rewritten. Reservations
and stored sizes use actual output bytes; generated variants remain separately
charged. Primary encoding has bounded admission, pixel limits and deadlines.

Application and global Files share local selection previews, real retry of retained
failed uploads, mixed-result badges and successful-batch clearing. Successful files
are not retried. Application tag filters are single-line comma-separated inputs;
responsive grids fit four/five cards at suitable widths. Images open the details
modal with a selectable primary/variant gallery, dimensions, sizes and downloads.
Primary inline previews validate raster signatures and enforce owner access.

Verification: 190 Elixir tests and 16 JavaScript tests; mix precommit, asset build
and Ash codegen check. A generated 3600×2400 JPEG compressed to less than half its
source size and within 2560 px; this is a synthetic fixture, not a measurement of
the user's photo. Tests cover mixed and global retry without reselection/duplicates,
gallery switching, download disposition, quota bytes and preview isolation.
Browser access host remains unavailable, so desktop/mobile visual QA is pending.
No real provider resources or actual application database were used.


## Smaller paired thumbnails — 2026-12-05

New image processing generates 128 px source-format and WebP thumbnails, a 60% reduction
in each maximum dimension from 320 px. Existing stored variants are not rewritten.
The gallery orders Primary, Display, Display WebP, Thumbnail, Thumbnail
WebP. The existing `thumbnail` WebP route is retained for file cards;
`thumbnail_original` uses the same private session/scoped API access checks.
Display and Thumbnail retain the source format rather than forcing JPEG. Existing
`display_jpeg` variants remain accessible; old uploads are not rewritten.

Verified: mix precommit (190 Elixir tests) and asset build passed. Browser visual
QA remains unavailable. No commit or push made for this follow-up.


## Monitoring instrumentation (step 1) — 2026-12-05

Added payload-free telemetry for HTTP traffic/errors/latency, storage operations
and bytes, provider exchanges/timeouts, database errors/waits, image state outcomes,
Oban execution/retry exhaustion and sampled queue counts/oldest runnable age.
Labels exclude identifiers, secrets, paths and payloads. A single bounded aggregate
query per node runs every 30 seconds; failures signal missing samples, not zero load.
Existing development LiveDashboard consumes the definitions. No production dashboard
exposure, exporter, persistent history, error service, alerts or external account
configuration was added. See docs/monitoring.md for beginner guidance and limits.

Existing uncommitted source-format/128px thumbnail work is preserved. No commit or
push made. mix precommit passed with 197 Elixir tests, including provider timeout
redaction, missing database timing fields, image-state failures and failed queue
collection without false zero counts. Disposable PostgreSQL was stopped afterward.
No real S3 provider or actual application database was used.


## Simple monitoring history and dashboard — 2026-12-05

Committed the preceding instrumentation/source-format thumbnail milestone as
`bddd310` with the configured khalids01 identity; not pushed.

Added the optional local Prometheus/Grafana stack, a loopback-only Phoenix exporter
and exactly three provisioned panels: Traffic, Response speed (p95), and Errors.
Development export starts only with the Phoenix HTTP server, avoiding conflicts
with auxiliary Mix tasks. Production export is opt-in. Dashboard and metrics
ports bind to localhost; Grafana allows local read-only viewing and generates an
ignored local admin secret. No application secrets/identifiers enter metric labels.
History persists in separate named monitoring volumes (up to 15 days / 1 GiB
historical blocks). Monitoring starts/stops independently of the app/database.
Warning rules cover sustained slowness, repeated 5xx responses and unavailable
metrics. They are visible in Prometheus; no email/chat delivery is configured.

Verification: mix precommit (201 tests), Hex audit (no advisories), exporter privacy/
unit conversion/counter tests, promtool configuration and five alert-rule scenarios,
Grafana provisioning and datasource API queries passed. An isolated synthetic
exporter and separate temporary Prometheus verified traffic/latency/error queries,
history after restart and all three panels returning no data while offline.
Synthetic samples never entered the main monitoring history. QA processes/files/
container were removed and disposable PostgreSQL stopped. Local monitoring services
remain running. Browser access host is unavailable, so visual QA is pending.

The already-running user Phoenix process was left intact; restart it once for the
new metrics listener. New simple-monitoring changes remain uncommitted; nothing
was pushed or deployed to production. See docs/monitoring.md for daily usage.


## Monitoring pre-push verification — 2026-12-12

Rechecked the complete pending monitoring setup before the requested commit/push.
The first functional run passed, but the online audit found ten new advisories,
including critical AshAuthentication account resolution and high-severity Phoenix
socket decoding. Updated compatible Ash/authentication/Phoenix/LiveView/HPAX/Decimal
releases and tightened direct minimum constraints. The final online Hex audit is
clean; see docs/dependency-security.md for versions and source records.

Final verification: mix precommit (201 Elixir tests), 16 JavaScript tests, asset
build, Ash codegen check, launcher shell syntax, Prometheus config validation and
five promtool alert scenarios passed. An isolated full Phoenix instance used only
the disposable test database; its real HTTP responses and synthetic error events
fed separate temporary monitoring volumes. Verified all three Grafana panels and
datasource API queries, exact historical sample retention across Prometheus restart,
and no false healthy zeros after the test app stopped. First-run generated admin
secret formatting and 0600 permissions also passed.

All servers/containers started for this review are stopped. Temporary QA containers,
volumes, scripts and credentials were removed; the disposable database was stopped.
Existing normal monitoring volumes and unrelated processes were not changed. No
real database, provider credentials or S3 data were used for automated tests.
Browser visual QA remains unavailable. Upstream multipart-parser deprecation
warnings remain with the newer Plug API; they did not fail behavior checks or the
application warnings-as-errors compilation. The setup retains its documented limit:
local warning states only, with no email/chat notification destination configured.
