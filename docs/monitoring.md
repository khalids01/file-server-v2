# Monitoring: what v2 measures

The simple local setup shows **Traffic**, **Response speed**, and **Errors**, with
saved history. The detailed Phoenix charts remain available for investigations.
Nothing here proves capacity or sends email/chat notifications. Existing health
endpoints are unchanged; no database migration is needed.

## Simple dashboard: start here

1. Restart Phoenix once with `bin/dev` (or `mix phx.server`) if it was already
   running before the exporter was added. Development automatically serves metrics
   on **127.0.0.1:9568**, only while the Phoenix server is running. Auxiliary Mix
   tasks do not start this listener or compete for its port.
2. Run `bin/monitoring start` from `v2/`.
3. Open **http://localhost:3001/d/file-server-simple**. Allow about a minute for
   initial samples, then use the application normally in another tab.

No monitoring account or paid service is required. The Linux-only helper starts
an independent Docker Compose project containing Prometheus (history) and Grafana
(the three-panel screen). It does not start/stop PostgreSQL or Phoenix. Containers
restart automatically with Docker unless stopped; `bin/monitoring stop` stops only
these two services. `bin/monitoring status` shows their status. Stopping/restarting
preserves history in named Docker volumes. It records up to 15 days of history,
with a 1 GiB historical-block retention limit (head/WAL storage is additional).
Do not use `down -v` unless you intentionally want to erase monitoring history.

| Panel | Read it as |
| --- | --- |
| Traffic | Requests per minute, averaged over five minutes. Health probes and the dev dashboard are excluded. |
| Response speed | Approximate histogram p95 in milliseconds: 95% of responses finish within this time. No requests means there is no percentile. Upload time is included. |
| Errors | Server 5xx responses, unhandled router exceptions, and failed image processing per minute. Lines may overlap; do not add them together. Client 4xx rejections aren't counted as server errors. |

The charts refresh every 15 seconds. All graphs suppress zero fallbacks when the
scrape target is unreachable. Blank data can mean offline, startup warmup, or no
requests for the latency percentile; it does **not** certify health. Metrics
availability is not a database or S3 readiness test.

**Warnings:** http://localhost:9090/alerts shows rule states for sustained p95 over
one second (with at least 20 requests in five minutes), repeated server errors
(at least five in five minutes, sustained for two minutes), and unreachable metrics
(for one minute). These are conservative starting rules, not measured capacity
limits. Slow uploads can be legitimate; tune rules after observing real workloads.
There is **no email/chat notification receiver configured**. Alerts currently live
in Prometheus; notification delivery needs a chosen destination in a later step.

All three listeners (3001, 9090, 9568) bind to IPv4 localhost. Grafana permits local
read-only viewing; administrative access requires the randomly generated password
stored in ignored `.monitoring.env` (mode 0600). Keep that file alongside the
persistent Grafana volume; do not commit or paste it. No telemetry leaves the host.
Images are pinned by digest in `monitoring.compose.yaml` for reproducibility.

## Production use

Production metrics export is **off by default**. Set `METRICS_ENABLED=true` in the
server's trusted deployment environment and restart the Phoenix server to opt in.
`METRICS_PORT` defaults to 9568; the provided scrape configuration expects that
port. Run the monitoring stack on the same Linux host. Metrics stay on a separate
loopback listener and are never added to the public file API or browser routes.
Keep monitoring on localhost and access a remote server with an SSH tunnel, e.g.
`ssh -L 3001:127.0.0.1:3001 -L 9090:127.0.0.1:9090 your-server`.
Production deployment, external uptime checks, notification delivery and capacity
testing are separate work; this change has not deployed anything remotely.

## Where to look today

In development, open `/dev/dashboard`, then **Metrics → app** for the new HTTP,
storage, image, database and job measurements. Phoenix, VM and Repo groups still
show the existing framework measurements. Produce some requests/uploads after
opening the page: without a history reporter the charts show live observations,
not everything that happened before opening them. The development dashboard remains
disabled in production; it has not been exposed publicly or added to the user UI.

The local Prometheus reporter deliberately exports only the simple HTTP and image
failure signals. Detailed storage/queue/VM instrumentation remains in LiveDashboard.
Console logs and `/health/live` / `/health/ready` remain operational tools. Run
periodic external health checks once an independent uptime service is configured.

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

Detailed LiveDashboard histograms use milliseconds. The simple exporter uses
Prometheus seconds with fixed buckets and Grafana converts p95 to milliseconds.
Notifications, full exception/stacktrace retention and uptime monitoring outside
this host are not configured.

## Data safety and remaining work

Custom metrics contain no user/application IDs, file IDs/names, object keys, bucket
names, provider URLs, request/query bodies, API keys, credentials, SQL, exception
messages or job arguments. Labels have bounded cardinality; URLs are reduced to
server-defined route templates. Existing framework telemetry remains internal;
exporters deliberately whitelist safe attributes instead of dumping raw events.
Console request IDs support current log correlation. Per-application log correlation,
structured log retention, full error tracking, infrastructure metrics, external
uptime checks and load/correctness testing remain follow-up work.

Implementation: `lib/app/monitoring.ex`, `lib/app_web/telemetry.ex`, storage/S3 service
boundaries and successful image-state transitions. Tests cover real local I/O,
HTTP authorization failures, sanitized provider failures/timeouts, database errors,
image failures, queue zeros/ages and exception propagation without changing results.


## Verification commands

```bash
MIX_ENV=test DB_HOST=localhost DB_PORT=5434 mix precommit
docker run --rm --entrypoint /bin/promtool -v "$PWD/monitoring:/config:ro" -w /config \
  prom/prometheus@sha256:e04987641b57704f408e31f6373ba4138ecf27cb4a165d24aabb6c38fddd0f06 \
  test rules alerts.test.yml
```

## Dokploy: simple production monitoring

The optional `monitoring/kuma/compose.yaml` deploys Uptime Kuma with the setup
script. Set a dedicated admin username and password, and connect its monitor
container to the File Server Compose backend network. The setup checks HTTPS
readiness, private PostgreSQL reachability, backup recency and available disk space.
The backup and disk endpoints expose only health status on the private network.
Expose the dashboard through an HTTPS Dokploy domain after administrator setup.
Configure a notification destination in Kuma when you have the recipient details;
Prometheus/Grafana remains available for detailed metrics.
