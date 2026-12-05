# Monitoring: what v2 measures

Step 1 adds measurements inside the application. It does **not** configure an
external service, persist metric history, send alerts or prove capacity. There are
no new dependencies or database migrations. Existing health endpoints are unchanged.

## Where to look today

In development, open `/dev/dashboard`, then **Metrics → app** for the new HTTP,
storage, image, database and job measurements. Phoenix, VM and Repo groups still
show the existing framework measurements. Produce some requests/uploads after
opening the page: without a history reporter the charts show live observations,
not everything that happened before opening them. The development dashboard remains
disabled in production; it has not been exposed publicly or added to the user UI.

In production these telemetry events are ready for an exporter/reporting service in
step 2. Until then, console logs and `/health/live` / `/health/ready` remain your
operational tools. Nothing here sends email or push notifications. Run periodic
external health checks once an independent uptime service is configured.

## How to read the signals

| Signal | What it means | What deserves investigation |
| --- | --- | --- |
| HTTP requests by route, method and status class | Traffic and responses: 2 means 2xx; 4 means 4xx; 5 means 5xx | A rise in 5xx; a 4xx rise may instead mean invalid/revoked keys, rate limiting or bad client requests |
| HTTP duration histogram | Server time up to response headers, including body parsing for requests that reach endpoint telemetry | Sustained slowdown under comparable workloads; uploads naturally take longer than metadata reads |
| Router exceptions | Unhandled exceptions reported by Phoenix dispatch | Any recurring exception; use request-ID logs to investigate |
| Storage operation counts/durations | Upload, primary/variant download preparation, delete, primary encoding and background image work | Increasing errors, slow operations or optimizer-busy responses |
| Successful upload bytes | Actual compressed primary bytes persisted | Compare traffic with storage growth and quota; generated variants consume additional capacity |
| Download preparation bytes | Bytes made available for a private download/preview | This is **not** confirmed delivery to a client or bandwidth billing |
| S3 operation outcome/duration | GET/PUT/HEAD/DELETE/list provider exchanges | Timeouts, forbidden access or provider errors; distinguish permission errors from slowness |
| Database duration and queue wait | Query execution plus connection-pool wait | Sustained pool waits or increasing query errors; don't simply raise the pool size without checking PostgreSQL capacity |
| Image state | Actual ready/failed/skipped processing transitions | Failed images; skipped unsupported formats can be expected. Successful bookkeeping does not mean conversion succeeded |
| Job duration, queue wait and outcome | Oban processing, failure and exhausted retry events | Recurring failures, discarded jobs or growing time spent waiting |
| Queue job counts and oldest runnable age | Work awaiting execution, running, retrying, scheduled or discarded | Runnable count **and age** keep rising; future scheduled jobs are normal |
| Queue collection available | 1 = latest sample succeeded; 0 = it failed | Missing samples are not an empty/healthy queue; check database/pool availability |
| VM memory and run queues | Existing BEAM runtime measurements | Sustained growth or saturation; host CPU, disk space and container memory still need infrastructure monitoring |

A single failed request doesn't necessarily mean an outage. Compare trends, status
classes and reasons. We have not invented capacity limits or enabled automatic
thresholds: establish a normal baseline, then validate it with isolated load tests.

## Event contract for the next monitoring step

Durations use native monotonic units at emission; `AppWeb.Telemetry` converts
histograms to milliseconds. Bytes are bytes; queue ages are seconds.

- `[:app, :http, :stop]`: duration/count; route **template**, bounded method, status class.
- `[:app, :http, :exception]`: duration/count; route template and method. Separate
  from HTTP response counts; do not add exceptions to 5xx counts as if independent requests.
- `[:app, :operation, :stop]`: duration/count/bytes; operation, outcome (`ok`,
  `error`, `exception`, `skipped`) and a fixed reason vocabulary. Operations include
  `upload`, `download`, `download_variant`, `delete`, `image_primary`, `image_process`,
  `s3_get`, `s3_put`, `s3_head`, `s3_delete`, `s3_list`, `s3_other`.
- `[:app, :database, :query]`: duration/queue_time/count; outcome. No SQL or parameters.
- `[:app, :image, :state]`: count; state and sanitized reason. Emitted after the
  processing-state write succeeds. Primary-encoding admission failures are recorded
  on the upload operation as `image_optimizer_busy`.
- `[:app, :job, :stop]`: duration/queue_time/count; bounded queue, outcome and Oban
  state. `discard` means attempts exhausted. Normal cancellation/snoozing is labelled
  separately and is not presented as execution failure.
- `[:app, :queue, :sample]`: jobs/oldest_seconds; bounded queue/state.
- `[:app, :queue, :collection]`: available (0/1); no tags.

The queue poller runs **one aggregate query every 30 seconds per node**, independent
of browsers. It samples `image_processing` and `storage_cleanup`; no file/application
queries or dashboard refresh loop is added. Queries have a 1s execution and 250ms
pool-checkout timeout. A failure emits availability=0 and leaves old samples stale
rather than falsely zeroing them. Empty states emit zero on the next successful
sample. Future schedules count as scheduled but don't inflate oldest runnable age;
discarded counts cover retained Oban rows (currently pruned after seven days), not
only new failures. Sampling is disabled in automated tests and exercised explicitly
inside their disposable sandbox.

S3 timing includes bounded Req retries and streaming to the server; it is one
logical exchange, not a count of individual retry attempts. Validation/decryption
failures before an HTTP request aren't provider exchanges. Local download duration
is file preparation; actual socket delivery and client cancellation are not measured.
Metadata reads and readiness queries also contribute to database measurements.
One upload may include image and S3 operations: filter by operation rather than
summing these nested counters as independent user requests.

Histograms have fixed millisecond buckets, ready for a compatible exporter to derive
p95/p99 once step 2 stores observations. Percentiles, uptime notifications and durable
error reports are **not configured** by this change.

## Data safety and remaining work

Custom metrics contain no user/application IDs, file IDs/names, object keys, bucket
names, provider URLs, request/query bodies, API keys, credentials, SQL, exception
messages or job arguments. Labels have bounded cardinality; URLs are reduced to
server-defined route templates. Existing framework telemetry remains internal;
future exporters must deliberately whitelist safe attributes, not dump raw events.
Console request IDs support current log correlation. Per-application log correlation,
structured log retention, error tracking, monitoring access control, infrastructure
metrics, external uptime checks and load/correctness testing remain follow-up work.

Implementation: `lib/app/monitoring.ex`, `lib/app_web/telemetry.ex`, storage/S3 service
boundaries and successful image-state transitions. Tests cover real local I/O,
HTTP authorization failures, sanitized provider failures/timeouts, database errors,
image failures, queue zeros/ages and exception propagation without changing results.
