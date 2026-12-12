# Application file API (v2)

Use an application key on a trusted server. Application context always comes from
the key. Each request rechecks expiry, revocation, account bans and application
ownership. The key cannot access another application's files, even for the same
owner. Dashboard sessions cannot authenticate these routes.

Send `Authorization: Bearer <key>` or `X-API-Key: <key>`, using one header only.
Keep integration keys on your backend. The same-origin Scalar tester at
`/docs` accepts a scoped key and saves it in the browser. Requests from other
sites are rejected. Responses use `Cache-Control: private, no-store`.

| Method | Route | Scope | Result |
| --- | --- | --- | --- |
| GET | `/api/v2/application` | `files:read` | Application identity and capabilities |
| GET | `/api/v2/files` | `files:read` | Paginated metadata |
| POST | `/api/v2/files` | `files:write` | Store one multipart file (201) |
| GET | `/api/v2/files/:id` | `files:read` | File metadata |
| PATCH | `/api/v2/files/:id` | `files:write` | Replace file tags |
| GET | `/api/v2/files/:id/content` | `files:read` | Private attachment download |
| DELETE | `/api/v2/files/:id` | `files:delete` | Permanent file/object deletion |

## Try it

Create a read/write/delete key in an application's API keys tab. Set
`SERVE_APPLICATION_KEY` in your shell without committing it. With the server
running at localhost:4000:

```bash
curl -H "Authorization: Bearer $SERVE_APPLICATION_KEY" \
  -F 'file=@/absolute/path/to/example.txt' \
  -F 'tags=["report","finance"]' \
  http://localhost:4000/api/v2/files

curl -H "Authorization: Bearer $SERVE_APPLICATION_KEY" \
  'http://localhost:4000/api/v2/files?page=1&limit=20&search=example&tags[]=report&tags[]=finance'

curl -X PATCH -H "Authorization: Bearer $SERVE_APPLICATION_KEY" \
  -H "Content-Type: application/json" \
  -d '{"tags":["report","q4"]}' \
  http://localhost:4000/api/v2/files/FILE_ID

curl -H "Authorization: Bearer $SERVE_APPLICATION_KEY" \
  http://localhost:4000/api/v2/files/FILE_ID

curl -H "Authorization: Bearer $SERVE_APPLICATION_KEY" \
  --output downloaded.txt \
  http://localhost:4000/api/v2/files/FILE_ID/content

curl -X DELETE -H "Authorization: Bearer $SERVE_APPLICATION_KEY" \
  http://localhost:4000/api/v2/files/FILE_ID
```

## Smoke client

`scripts/file_api_smoke.mjs` is a dependency-free Node (built-in `fetch`) client that
exercises upload, listing, download bytes, tag `PATCH`, scope denial and deletion
against a running server. It bases the URL on `FILE_API_BASE_URL` (default
`http://localhost:4000`) and reads keys only from the environment:

```bash
FILE_API_READ_KEY=... FILE_API_WRITE_KEY=... FILE_API_DELETE_KEY=... \
  node scripts/file_api_smoke.mjs
```

- `FILE_API_READ_KEY`, `FILE_API_WRITE_KEY`, `FILE_API_DELETE_KEY` are required and
  are never logged. `FILE_API_REVOKED_KEY` is optional; when set, the script also
  asserts that it is rejected.
- The run creates one uniquely named fixture, uploads it with the write key, checks
  that the read key gets `403 INSUFFICIENT_SCOPE` for upload and delete, verifies
  listing, downloaded bytes and patched tags, then deletes only that uploaded ID with
  the delete key and confirms it is gone (`404 FILE_NOT_FOUND`).
- Non-loopback base URLs are refused unless `FILE_API_ALLOW_REMOTE=1` is set. Keys are
  sent as a single `Authorization: Bearer` header and never placed in URLs.
- The module also exports `runSmoke(options)` for an isolated integration harness. It
  accepts `baseUrl`, `readKey`, `writeKey`, `deleteKey`, optional `revokedKey`,
  `allowRemote`, `fetchImpl`, `log` and `requestTimeoutMs`, and returns the completed
  checks. A failure still attempts to remove the fixture it uploaded.

Upload uses the application's current default local/S3 destination. Existing files
retain their original location. Send exactly one non-empty multipart `file`
field and an optional `tags` field containing a JSON array string (for example
`tags=["report","finance"]`). Duplicate file/tags parts and unknown fields
(including application/destination IDs) are rejected. Tags are trimmed, deduplicated
case-insensitively (first spelling wins), and limited to 20 tags; each tag must be non-empty, contain
no control characters/newlines, and be at most 64 characters and 256 UTF-8 bytes.
`MAX_FILE_SIZE_MB` applies. Overall multipart parsing is bounded to that limit
plus 1 MiB of overhead, after credential/scope validation.

Tag updates use `PATCH /api/v2/files/:id` with `application/json` and body
`{"tags":[...]}` (no unknown JSON fields). The request requires `files:write`
and is scoped to the authenticated application; tag edits never modify stored
file bytes/objects. JSON tag bodies are bounded (64 KiB) and parsed after
authentication.

List accepts `page` (1–100000), `limit` (1–100, default 20), optional literal
filename `search` (up to 200 bytes), and optional `tags[]` filters (or repeated
`tags[]` query params). Tag filters are validated strictly and use AND semantics:
a file must contain every requested tag, matched case-insensitively. Results sort newest first with ID as a
stable tiebreaker. It returns `data` plus `pagination` containing `page`, `limit`,
`total`, `pages`, `hasNext`, `hasPrev`. Concurrent writes can change totals between requests.

Upload and metadata responses wrap this object in `data`:

```json
{
  "id": "file-uuid",
  "applicationId": "application-uuid",
  "filename": "example.txt",
  "contentType": "text/plain",
  "sizeBytes": 123,
  "tags": ["report", "finance"],
  "createdAt": "2026-11-13T10:00:00.000000Z",
  "urls": {"content": "/api/v2/files/file-uuid/content"}
}
```

`urls.content` is relative to the API origin and requires the read key. Downloads
are `application/octet-stream` attachments with nosniff and sandbox headers;
S3 content is privately proxied through a bounded temporary file. Content type in
metadata is supplied by the upload client and is not a guarantee of file contents.
Storage keys, credentials and server paths are never included in metadata.

Delete returns `{"data":{"id":"file-uuid","deleted":true}}`. Storage failures
keep metadata available for retry. There is no trash or undo for API deletion.

## Errors and limits

Errors use `{"error":{"code":"CODE","message":"Description"}}`.

- 400: `INVALID_UPLOAD`, `INVALID_QUERY`, `INVALID_TAGS`, or `INVALID_BODY`.
- 401: `INVALID_API_KEY` (missing, malformed, expired, revoked, banned).
- 403: `INSUFFICIENT_SCOPE` or `SERVER_CREDENTIAL_REQUIRED`.
- 404: `FILE_NOT_FOUND`, also used for inaccessible application files.
- 413: `FILE_TOO_LARGE` (including oversized bounded tag JSON bodies).
- 415: `INVALID_UPLOAD` or `INVALID_BODY` for unsupported request content type.
- 429: `RATE_LIMITED`, with `Retry-After: 60`.
- 503: `STORAGE_UNAVAILABLE` when upload/delete/update cannot reach the destination.

Limits are 120 requests/minute/key and 300 requests/minute/IP. These use shared
PostgreSQL counters, so multiple app nodes enforce the same limit. File writes enforce account-wide quota reservations and durable cleanup/reconciliation; see [storage reliability](storage-reliability-images.md).

## Compatibility

This is the v2 private file contract. The existing v1 SDK uses `/api/v1` and also
expects tags, image dimensions/variants, transforms and delivery URL behavior.
Those contracts are not implemented here. No v1 aliases or public file URLs are
introduced. `/api/v2/application` advertises `storage_ready: true`, `api_version:
"v2"`, and `sdk_v1_compatible: false`. V1 SDK conformance and legacy adapters are intentionally out of scope; use the v2 contract for new clients. This v2
tags milestone is API/dashboard-only and does not claim v1 SDK tag compatibility.

## Private image variants

Metadata includes `processingState`, `processingError` and ready `variants` (`name`, `width`, `height`, `contentType`, `sizeBytes`, `url`). `GET /api/v2/files/:id/variants/:name` requires `files:read` on the same application and returns inline WebP/JPEG with private, no-store caching. Supported names are `thumbnail`, `display_webp`, `display_jpeg`. Original downloads remain unchanged. Uploads over the shared account quota return 413 `QUOTA_EXCEEDED`; failed physical deletions return 503 and retain accounting for durable cleanup. See [storage/image limits](storage-reliability-images.md).

## Application usage

`GET /api/v2/application/usage` requires `files:read` and accepts no query parameters. Returns `data.applicationId`, `files`, `originalBytes`, `previewBytes`, `reservedBytes`, `imagePending`, `imageFailed`, `cleanupPending`, and `pendingUploads`. Values are scoped to the credential application; account quota and other applications are excluded. See [operations](operations.md) for lifecycle meanings.


Dashboard-created S3 connections (including iDrive e2) belong to the signed-in user
and can be created under **Storage → Connect S3 storage** without an application.
Multiple owned applications can choose the same connection in their settings. Enter the provider endpoint,
bucket, region and credentials; save, then select it in application settings and
use **Test current storage**. Creating a connection from Storage does not change
any application’s upload destination. Existing files keep
their original destination. The connection test writes and removes its own tiny
object; use dedicated provider resources for staging verification.
