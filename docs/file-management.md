# File management

Open an application's **Files** tab. The list/grid toggle is persisted as `view=grid` in the URL along with search, sort, tags and pagination. Lists show 25 files per page. Grid cards use a responsive minimum width of 18rem, allowing four or five columns on wide screens. Tag filters accept comma-separated tags in a single-line input. Image cards use private generated thumbnails; other files have type placeholders. Click an image or filename for the details dialog: a private gallery of the primary and ready variants, dimensions, type, size, upload date, tags, processing state, original storage destination and download.

**Select page** selects only the visible page. Individual selection uses accessible checkbox buttons. Clear removes the selection. Changing filters, page, view or application clears selection. Background processing refreshes preserve the selection for files still visible. Switching applications also cancels queued uploads and clears upload results, preventing accidental storage in another application.

**Edit tags** adds, removes (case-insensitive) or replaces selected files' tags. Replace with an empty list clears tags. Existing validation applies to each resulting file (20 tags maximum). Tag read/modify/write operations share the file lock with storage lifecycle operations.

**Delete selected** requires confirmation and attempts physical removal. Bulk actions accept at most 25 unique canonical UUIDs, reauthorize the application and each file, and report partial success. Failed visible files stay selected and show safe error messages; physical cleanup failures keep quota accounting and durable recovery from the storage milestone. Files removed elsewhere may no longer remain selected.

**Copy private link** writes an absolute session download URL to the clipboard. It is **not a public share link**: the recipient must sign in and have access to that file. Clipboard failures offer the Download button as an alternative. Copying a URL does not create permissions or tokens.

Drag files onto the upload area or choose up to five files. Image selections show local previews before storage. Each entry shows progress and a remove/cancel action. Submit to store completed transfers. Successful batches clear the selection and show a confirmation. Mixed or failed batches show Uploaded/Failed badges and **Retry failed uploads**; failed temporary uploads remain available until retry, removal or leaving the page. Successful entries are consumed and never uploaded again by retry. Oversized files and too many entries show validation errors. File size/quota/storage rules remain enforced on the server.

## Where to edit

- `lib/app_web/features/dashboard/dashboard_live.ex` and `.html.heex`: URL state, selection, dialogs and bulk/upload feedback.
- `lib/app_web/features/files/file_components.ex`: reusable file media and private-link controls.
- `lib/app/storage/file_management.ex`: bounded, application-scoped details and bulk service.
- `lib/app/storage.ex`: locked tag mutations and existing lifecycle services.
- `lib/app_web/components/ui/file_upload.ex`: shared drag/drop picker, progress and cancel.
- `assets/js/clipboard.mjs`: clipboard hook and honest success/failure feedback.

This milestone adds no dependencies or database migrations. Visual browser QA was unavailable in this environment; LiveView, service and JavaScript tests cover behavior and access boundaries. Expiring public sharing is a separate future milestone in the [active roadmap](../agent/01-replacement-plan.md).


## Global Files and Storage

The sidebar **Files** page (`/dashboard/files`) lists private ready files across
your applications, with an application filter, search, tags, sorting, pagination,
grid/list views, details, tag editing and confirmed deletion. Each mutation
reauthorizes the file and uses its stored application ID. Private downloads and
previews keep the same authentication rules. Files also supports uploads to an
owned application, progress/cancellation, current-page multi-select, bulk tag
add/remove/replace and confirmed bulk deletion across applications. Uploads use
the selected application’s current destination. The upload icon opens a modal with
application selection, progress, cancellation and results; closing clears queued
files. List/grid controls are icon buttons. Tag filtering uses a single-line,
comma-separated input. Each bulk item is reauthorized;
partial failures remain selected for retry. Owner-scoped PubSub invalidations refresh open details
and listings without recurring polling.

The sidebar **Storage** page (`/dashboard/storage`) lists local namespaces and
user-owned reusable S3 connections. Browse the physical objects,
navigate folders, refresh, and follow pagination. Object names can be generated
IDs; use Files for original filenames and metadata. This browser is read-only:
it does not import or mutate untracked objects; private downloads and image previews are supported. Use **Connect S3 storage** to create a connection without selecting or creating an application.
Saving immediately opens the newly connected bucket, even when another drive was open. Storage settings links let you select the
same connection for new uploads in any of your applications and run its connection test.

From **Storage** you can choose any
owned connection, browse the entire bucket (including objects created outside
v2), navigate folders and all pagination pages, use grid/list views, sort or
filter names on the current page, download objects and preview PNG/JPEG/GIF/WebP.
The direct `/dashboard/files/buckets` route remains available, but Files no longer
has a Browse buckets button. The main Files view searches all tracked metadata; bucket page filters
are explicitly page-local and do not claim to search an entire provider bucket.

The physical browser uses folder breadcrumbs and icon controls for list/grid and
refresh. Bucket details (connection, bucket, endpoint, region and access scope) are
available by hovering or focusing the information icon. Credentials are excluded.
View changes and page-local search/sort reuse the loaded results without a provider
request; navigation retains view/filter settings. Refresh keeps the previous
results visible while loading. S3 listing has a 10-second connection timeout and
30-second response timeout, with one 250ms-delayed retry for transient failures.
Access-denied and missing-bucket responses are not retried. Errors distinguish
timeout, connectivity, provider failure, denied access and missing buckets without
exposing raw provider responses.

Storage image cards follow the v1 browser layout: a compact thumbnail, truncated
filename, readable size and version count. Generated image families (16/32/64 hex
IDs with image extensions and optional `-placeholder`) appear once in list/grid.
The original is preferred over WebP/placeholders. Ordinary similarly named files,
different IDs and ambiguous families with multiple possible originals stay separate.
Click the image to open a gallery with a large preview, selectable labelled versions
and the selected version's private download. AVIF versions remain downloadable;
AVIF inline previews are not enabled. Existing preview/download size limits apply.

Grouping completes a family across provider page boundaries with at most four raw
page reads, without scanning the bucket or probing each object. Signed continuation
offsets bind to the owner, connection and prefix, preventing repeats or skipped
unrelated entries on the following page. Requests fail safely if that lookahead
budget cannot complete a family. Gallery events select only server-listed entries;
each object's existing owner-bound signed URL and active-session check still apply.

Local browsing stays under the configured private root/user/application path and
rejects symlinks and traversal. Connected-bucket listing authorizes the connection
owner and uses signed ListObjectsV2 starting at bucket root. Root listing requires
ListBucket permission for the bucket rather than only a v2 prefix. Connections
created from the server's shared environment credentials remain user-prefix
restricted for cross-account isolation. Their reserved immutable name identifies
this origin, and manual creation cannot use that reserved name. Download checks
enforce the same boundary even for a signed out-of-prefix object token. Pages contain
up to 100 entries; XML responses are bounded to 1 MiB, reject DTDs/entities and use
SAX without provider-name atoms. No real v1/provider data was accessed in tests.

Raw object reads require the owner’s active session and an object token bound to
that user, connection, key and listed size, expiring after ten minutes. Downloads
use bounded private temporary files and the configured maximum file size; larger
objects are labelled unavailable for download. Previews up to 10 MiB use verified
image signatures, nosniff and sandbox headers; other data is an attachment. Reads
reauthorize the connection and remove temporary files on success/failure. Bucket
keys, credentials and provider errors never become public share links.

V1 rename/move/copy, favorites, trash, crop and raw-object mutations are still not
implemented. These controls are not shown as working actions. Untracked bucket
objects are read-only; tracked v2 bulk deletion cannot target them.

There are two access levels: regular users and operators (`operator: true`).
Operators use `/dashboard/admin` to manage users and registration. That sidebar
link is operator-only; promotion is explicit through `mix app.operator EMAIL`.
Operator status does not grant access to another user's files or drives.


The reusable-storage migration removes the obsolete connection application column.
Existing connection IDs, owners, encrypted credentials, application selections and
stored-file destinations remain unchanged. It is forward-only because a connection
created without an application cannot be safely converted back to the old model;
restoring a pre-migration backup is required for schema rollback. Keep the existing
vault key when migrating. Run `mix ecto.migrate` in the normal app environment.
