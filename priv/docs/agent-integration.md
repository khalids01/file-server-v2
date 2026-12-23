# Build file management with File Server

Build a file manager in the consuming application for its own admins, and a read-only delivery route for files they explicitly publish. File Server stores the files and generates image variants. The consuming application owns user roles, file visibility, and the public URLs.

Use [the Scalar reference](/docs) for request examples and [the OpenAPI specification](/docs/openapi.yaml) for the full API contract.

## Establish application access

1. Create an application in File Server and configure its storage destination. Create a scoped key for the operations the consuming backend will perform. Verify the key and expected File Server application ID with `GET /api/v2/application`.
2. Set `FILE_SERVER_URL` and `FILE_SERVER_API_KEY` in server-only configuration or a secret manager. If the consuming app serves multiple applications, keep a server-side mapping from each local application ID to its File Server application ID and credentials. Resolve this mapping only after authorizing the signed-in user for that local application.
3. Require the consuming application's **admin role for that application** on every management endpoint, including list, metadata, previews, downloads, uploads, tag edits, publishing, and deletion. Hide admin navigation for regular users. Enforce the same permission on direct requests. A File Server operator account is unnecessary.
4. For public delivery, use a read-only key where practical. Keep every File Server credential on the backend. Never put a key in JavaScript shipped to the browser, URLs, request logs, or browser-facing errors. Build upstream headers yourself so browser `Origin`, `Sec-Fetch-Site`, cookies, and client-supplied auth headers are not forwarded.

## Choose the connection URL

Use the same API and application key in each setup. Set `FILE_SERVER_URL` to
the origin, without an API path.

| Deployment | Example |
| --- | --- |
| Both apps run directly on one VPS | `http://127.0.0.1:4000` |
| Both apps use a shared private Docker network | `http://file-server:4000` |
| Apps run on separate VPSes | `https://files.example.com` |

Use the HTTP addresses only on loopback or a private network. A Docker
container's loopback address belongs to that container. Use the File Server
service name across containers. The browser calls the consuming app in each
case. That app checks access and streams previews or downloads from File Server.

Run this connection check from the consuming backend or its container, using
its configured environment:

```sh
curl --fail-with-body --silent --show-error \
  -H "Authorization: Bearer ${FILE_SERVER_API_KEY}" \
  "${FILE_SERVER_URL%/}/api/v2/application"
```

Check that `data.id` matches the expected File Server application and
`storage_ready` is true. A connection failure over Docker usually means the
services are on different networks. A redirect usually means the backend is
using an HTTP URL that should use HTTPS.

## Wire the backend

Use each framework's existing authentication, authorization, CSRF, upload, and error handling. Adapt this server-side TypeScript helper to your app. Call it only after resolving the authorized connection, or after checking the publication record for a public read. Build paths from known routes and validated IDs.

```ts
type FileServerConnection = { baseUrl: string; key: string };

export function fileServerRequest(
  connection: FileServerConnection,
  path: string,
  options: {
    method?: "GET" | "POST" | "PATCH" | "DELETE";
    body?: FormData | string;
    signal?: AbortSignal;
    range?: string;
  } = {},
) {
  const { range, ...request } = options;
  const headers = new Headers({ Authorization: `Bearer ${connection.key}` });
  if (range) headers.set("Range", range);
  if (typeof request.body === "string") {
    headers.set("Content-Type", "application/json");
  }

  const url = new URL(`/api/v2${path}`, connection.baseUrl);
  return fetch(url, {
    ...request,
    headers,
    redirect: "error",
    cache: "no-store",
  });
}
```

| Consumer backend action | File Server request |
| --- | --- |
| Browse and search | `GET /files?page=1&limit=20&search=invoice&tags%5B%5D=finance` |
| Upload | `POST /files`, multipart with a single `file` and optional `tags` containing a JSON array string |
| Inspect a file | `GET /files/{id}` |
| Preview an image | `GET /files/{id}/variants/{name}`, using a variant listed in metadata |
| Play audio/video or show an original image inline | `GET /files/{id}/preview` |
| Download original | `GET /files/{id}/content` |
| Replace tags | `PATCH /files/{id}` with JSON `{"tags":["finance"]}` |
| Publish or unpublish | Update the consuming application's publication record |
| Delete permanently | `DELETE /files/{id}` |
| Show storage usage | `GET /application/usage` |

Paths in the table are relative to `/api/v2`. Use `URLSearchParams` for query strings, appending a separate `tags[]` value for each filter. Let the HTTP client set the multipart boundary for `FormData`. Enforce upload limits in the consuming backend and stream through a bounded multipart handler for large files. For previews and downloads, stream the upstream body to the client and cancel the upstream request when the client disconnects. For audio/video, proxy the browser's single byte Range header and preserve the upstream status, Content-Range, Accept-Ranges, and content type so seeking works.

## Choose an image variant

Read `variants` from the file metadata. It contains only ready entries with
their actual dimensions, content type, size, and API download path. Use
`thumbnail` for grids and `display_webp` for larger views. Both are WebP
and fit within 128 px and 1280 px respectively, without upscaling. The
`thumbnail_original` and `display` variants use the primary image format at
the same limits. Use an older file's `display_jpeg` when it is listed and
`display_webp` is unavailable.

If processing is pending, show a placeholder and refresh metadata. Fetch the
selected variant on the consuming backend using a same-application
`files:read` key. The metadata `url` already starts with `/api/v2/`. If
using the helper above, pass the route relative to that prefix. Browser
images should point to the consuming application's authorized preview or
public delivery route.

## Build the admin file manager

- **Browse.** Provide table/list and thumbnail grid views with the same selection and actions. Preserve the view preference and keep page, filename search, and tag filters in the URL. Use the returned pagination fields and reset to page one when filters change. The API sorts newest first and combines tag filters with AND semantics.
- **Inspect.** Show filename, size, format, upload time, tags, image processing status, and publication status. Use ready thumbnail and display variants through the consuming backend. Show a placeholder while processing is pending, a fallback if processing fails, and an attachment download for unsupported previews. Never render untrusted HTML or SVG inline on the application origin.
- **Upload.** Support file picker and drag-and-drop, per-file progress, cancellation where supported, and per-file results. Send one file per upstream request with bounded concurrency. A timeout can happen after the upstream write succeeds. Refresh or reconcile before retrying an upload with an uncertain outcome.
- **Manage.** Provide tag editing, download, publish, unpublish, and permanent delete in row/card actions and the file details view. Where the app needs titles, captions, alt text, or folders, store them locally against the file ID. File Server's metadata mutation replaces tags. For bulk actions, process selected IDs with bounded concurrency and report each failure so users can retry failed items.
- **Handle failures.** Keep filters and selection usable after partial failures. Surface upload limits and quota errors, honor `Retry-After` for throttling, and retain rows after a storage deletion failure. Confirm permanent deletion and revoke public delivery before sending the delete request. Show loading, empty, and retry states, with keyboard-accessible controls in both views.

## Publish a file for public viewing

Keep a local publication record keyed by the consuming application and File Server file ID, with a unique public slug or opaque ID and a publication state. Use local fields for captions, alt text, or similar display content. Treat new uploads as private. On publish, authorize the admin, verify upstream metadata using the application's key, and persist the publication record. Tags are for organization and grant no public access.

Expose a public GET route such as `/media/{publicId}`. Resolve the publication server-side and return 404 for missing or unpublished records. Use the application's read credential to fetch the mapped file or its ready display variant. The public route only streams the published file. Once authorized, request the upstream bytes with a server-side key and stream the response body to the client. Preserve the approved content type and download disposition. Return a clean 404 when the upstream file is missing and a retryable error for transport failures. Build the upstream path from the publication record's file ID. Never use a client-supplied URL as the proxy destination. Keep private previews and downloads behind the admin permission check. Do not expose the File Server URL, fingerprint, credentials, or private metadata through this route.

Serve safe image variants inline and other untrusted file types as attachments by default. Use `X-Content-Type-Options: nosniff`, and treat original content types supplied by uploaders as untrusted. Use `Cache-Control: no-store` on public delivery if unpublishing must take effect immediately. If the consuming app later adds CDN caching, purge public variants and originals on unpublish or deletion. If upstream reports a missing file, return 404 and reconcile the stale publication record. Public users have no upload, tag, publish, delete, or admin-list access.

## Verify the integration

- An application admin can upload files, manage tags, preview images, switch views, search and paginate, publish and unpublish, and delete from both views.
- A regular signed-in user cannot open the file manager or invoke its endpoints. An admin for application A cannot list, preview, mutate, publish, or delete a file for application B, even with a known file ID.
- A signed-out visitor can view a published file. A private, unpublished, or deleted file returns 404 via the public route. No public response exposes the credential or allows mutation.
- The browser sends requests to the consuming backend. Inspect requests, browser bundles, and server logs for leaked credentials.
- Exercise an unsupported preview, partial bulk failure, rate limit, storage failure, and deletion retry. Check that errors preserve the file manager's state and that a failed deletion does not accidentally republish a file.

## Reliable retries and long-running operations

Store the API key expiry returned by `/api/v2/application` (`data.keyExpiresAt`). Rotate with overlapping keys, verify the new key, then revoke the old one. Treat `storage_ready: false` and `503` as an unhealthy destination. Only a 404 indicates an unavailable file identity or access boundary.

Send a unique `Idempotency-Key` for each intended upload, save it alongside the consumer's request, and reuse it for transient failures. A 409 conflict means the key was used with different input or the previous result is pending/unavailable; reconcile before starting another upload. For a large upload, use `/api/v2/uploads` to create a session, PATCH up to 8 MiB of binary data with the current `Upload-Offset`, and finalize at `/complete`; GET the session after interruption. Sessions expire after 24 hours. File deletion is permanent through DELETE; use the separate trash/restore routes where reversible removal is preferred. A queued transfer returns a job ID and a new file ID on completion. Never update public or product references until the copy is verified; a move removes the source.

### Go backend example

Use the existing HTTP client and application authorization in your Go backend. Construct the upstream request from a fixed configured origin and validated UUID, then stream the body and forward status/range headers.

```go
ctx := r.Context()
req, err := http.NewRequestWithContext(ctx, http.MethodGet,
    strings.TrimRight(fileServerURL, "/")+"/api/v2/files/"+fileID+"/content", nil)
if err != nil { http.Error(w, "Invalid file request", 400); return }
req.Header.Set("Authorization", "Bearer "+fileServerKey)
resp, err := httpClient.Do(req)
if err != nil { http.Error(w, "File server unavailable", 503); return }
defer resp.Body.Close()
for _, name := range []string{"Content-Type", "Content-Disposition", "Content-Range", "Accept-Ranges", "Cache-Control", "X-Content-Type-Options"} {
    if value := resp.Header.Get(name); value != "" { w.Header().Set(name, value) }
}
w.WriteHeader(resp.StatusCode)
_, _ = io.Copy(w, resp.Body)
```

Configure the Go client to reject redirects before sending credentials; use a bounded timeout appropriate to downloads and propagate request cancellation. Application authorization and public publication records must be checked before this example runs.
