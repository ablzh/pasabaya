# Operating Pasabaya

This guide describes the repository's single-server deployment. It does not
establish that external firewall rules, alert routes, or backup restore drills
have been configured; an operator must verify those outside the repository.

## Credentials and deployment host

Rails encrypted credentials are the source of truth. Edit them with
`bin/rails credentials:edit`. The application reads mail and Skylight credentials
directly; `.kamal/secrets` maps credential paths to the environment names required
by Kamal, Netdata, Litestream, and Restic. It stores commands rather than duplicate
secret values. Required deployment paths are:

- `kamal.registry_password`
- `netdata.claim_token` and `netdata.claim_rooms`
- `r2.endpoint`, `r2.access_key_id`, and `r2.secret_access_key`
- `restic.password`
- `mailtrap.user_name` and `mailtrap.password` for production email
- `turnstile.site_key` and `turnstile.secret_key` for registration
- `skylight.authentication_token` for performance monitoring

Supply the decryption key through `RAILS_MASTER_KEY` or an untracked
`config/master.key`. Do not print resolved credentials or include them in build
logs. `.kamal/secrets` prefers an existing key in the process environment.

Set `DEPLOY_HOST` in the shell or deployment job before invoking Kamal:

```bash
export DEPLOY_HOST=your-deployment-host
```

The same value configures the web server and accessories. Kamal evaluates
deployment ERB before reading `.kamal/secrets`, so placing `DEPLOY_HOST` only in
that secrets file does not supply it to the YAML. Removing an address from current
files does not remove it from Git history or change origin network exposure.

## Local email

Development writes email to `tmp/mails` without SMTP credentials. Use that output
for confirmation and reset links, or inspect the password and welcome mailer
previews at `/rails/mailers`. Set `USE_MAILTRAP_SANDBOX=1` only when intentionally
using sandbox SMTP, with `mailtrap_sandbox.user_name` and
`mailtrap_sandbox.password` in your local credentials. Missing sandbox settings
are an error rather than silently discarding mail. Never copy production keys
into a contributor's setup.

## Public analytics

Production browser pageviews use GoatCounter's documented tracking-pixel endpoint.
Only the home, ride search, hub directory, privacy and terms pages opt in. Search
routes share the fixed `/rides` identifier; account, authentication, individual
trip and chat pages do not opt in, and native clients do not send pageviews.

The application sends only a fixed page identifier, a fixed title and a random
cache-busting value. It omits URL queries, referrers and screen information, sets
the pixel's referrer policy to `no-referrer`, and respects the existing `skipgc`
local-storage opt-out. The third-party `count.js` script is not loaded because it
collects query parameters independently of the configured page path. Browser
regressions intercept the requests so tests never send analytics to GoatCounter.

## Abuse protection

Registration checks the `invisible_captcha` honeypot before validating a
Cloudflare Turnstile token. The trap is hidden from users, keyboard navigation,
and assistive technology. Timing and spinner checks are disabled so autofill
and Turbo-restored forms remain usable.

Production requires a successful Siteverify response for `pasabaya.app` and the
`signup` action before creating a registration request. Solid Cache prevents
immediate reuse of a verified token while Cloudflare's redemption state
propagates. Development and tests use Cloudflare's public test keys.

The registration form sends a neutral email with a one-time link. The signed
proof stays in the URL fragment and the browser sends it in the POST body, so
new links keep the proof out of the proxy's request URLs. The link expires
30 minutes after the request. Successful submission creates the account and
consumes outstanding links for that address in the same transaction.

The registration request records pending email delivery in the primary database.
Solid Queue serializes delivery per request, and a one-minute sweep recovers
pending deliveries until the link expires. SMTP acceptance and the database
update are separate operations, so an interrupted delivery can be repeated.
The recurring cleanup removes expired requests every 15 minutes. Startup and
restore scrubbing also remove them before serving traffic.

Rack::Attack and Rails controller limits use the application cache, which is
shared Solid Cache in production. Recipient keys use a SHA-256 digest of the
trimmed, lowercase email address; raw addresses are not counter keys.

| Operation | Limits |
| --- | --- |
| Registration email requests | 5 attempts/minute and 20/hour per IP; after Turnstile, 1/minute and 5/hour per recipient |
| Login | Rack::Attack: 5 attempts/20 seconds per IP and normalized email; Rails: 10/3 minutes per IP |
| Password reset | 10 attempts/3 minutes per IP; 1/minute and 5/hour per recipient |
| Membership verification email | 5 attempts/10 minutes per account; 1/minute and 5/hour per recipient |
| Email change confirmation | 5 attempts/10 minutes per account; 1/minute and 5/hour per recipient |
| Avatar replacement | 5 attempts/10 minutes per signed-in account |
| New ride offers | 10 attempts/10 minutes per account |
| Seat requests | 20 attempts/minute per account |
| Route alerts | 20 attempts/10 minutes per account |
| Trip reviews | 10 attempts/10 minutes per account |
| Chat messages | 30 attempts/minute per account |

Limits count attempts, including invalid submissions that reach the limiter.
Registration and password reset recipient limits return the same generic
acknowledgement as requests within their quota. Authenticated forms receive a
429 response; Turbo displays a toast and leaves the unsent form intact.
Cancellation, leaving a hub, and account deletion have no new account quota.

Blocked requests produce JSON application log records for
`rate_limit.action_controller`, `invisible_captcha.spam_detected`, and
`throttle.rack_attack`. These structured records contain only the event and known
controller, action, or limiter names; they omit IPs, email addresses, counter keys,
form data, honeypot contents, request URLs, referrers, and user agents. The deprecated
`rack.attack` event is not subscribed to, avoiding duplicate throttle records.
This describes the added metrics records, not a redaction policy for ordinary
Rails, proxy, or dependency logs. Inspect their logging and retention separately.

Use `bin/kamal logs` and the configured log collection to compare event counts by
operation or limiter. Treat these initial thresholds as a policy to tune against
actual usage, especially registration from shared university or office IPs. Verify
trusted client IP handling and origin restrictions before relying on IP quotas
behind Cloudflare.

## Deployment and rollback

`bin/check-docker-context` uses a running Docker daemon to build a tiny scratch
filesystem with the repository's `.dockerignore` and harmless sentinel files.
It checks that local keys, overrides, research, QA captures and development
metadata are excluded while application sources, encrypted credentials, assets
and runtime placeholder directories remain available. It never sends the real
working tree or credentials to the builder and is part of `bin/ci`.

1. Run `bin/ci` and review migrations for data loss and compatibility with the
   previous application version.
2. Verify a recent backup, current deletion journal, free disk space, and access
   to the deployment host. Record the previous deployed image version.
3. On the first installation, initialize the deletion registry before starting
   the web server using `bin/rails retention:initialize_registry` in a maintenance
   container with the production environment and persistent volumes. Follow
   [the recovery guide](account-deletion-recovery.md); initialization must never
   bypass a missing journal after restoration.
4. Run `bin/kamal deploy` with the host and decryption key available. The web
   entrypoint prepares databases and performs retention scrubbing before boot.
5. Check `/up`, sign-in, an authorized listing, and background delivery. `/up`
   confirms Rails boot health; it does not prove backups, queue processing, or
   outgoing email are healthy.
6. Complete Turnstile on the sign-up form and request a link using an inbox you
   control. Open the link, complete the form, and verify that signing in works
   and the link cannot be reused.

Use `bin/kamal logs` to inspect application failures. Roll back with
`bin/kamal rollback <previous-version>` only after confirming the previous image
works with the current database schema. Image rollback does not undo migrations;
a data restore requires the separate procedure below.

Keep access restricted to trusted operators. The origin firewall/proxy must
enforce the intended Cloudflare-only access policy and trusted forwarding headers.
Verify those rules externally before treating the origin as protected. Do not
assume a repository host change applies network restrictions.

### Account links, private logs and avatar rollout

1. **Ship log protection first.** Run the full `bin/ci` gate on the release.
   Keep production Rails at `info` or higher. The production formatter masks
   token-bearing paths and URL queries, and Rails filters private form fields.
   The container disables Thruster request logging with `THRUSTER_LOG_REQUESTS=0`.
   Kamal Proxy, Cloudflare, mail delivery, APM and any log forwarding each have
   their own configuration.
   Configure them to omit request bodies, full URLs, referrers and response
   locations on sensitive endpoints before reopening traffic. Where a collector
   cannot omit these fields, disable that request capture at its source. Review
   the proxy's local container output as well as exported records. A downstream
   filter cannot protect an upstream copy.
2. **Switch account web and worker versions together.** Close account writes
   and pause mail workers during the switch. Prepare the new database schema,
   replace every old web and worker process, and then resume jobs and traffic.
   Migration `20261210054952` clears pre-release pending email changes.
   The new workers discard old reset and confirmation deliveries.
   Ask members with earlier reset mail to request a fresh link. For an earlier
   email change, sign in and submit the address and current password again in
   Settings. Disable click tracking or URL rewriting for account mail. Verify
   the recurring `maintain_credential_link_requests` task is running every
   minute to retry pending deliveries and clear expired requests. Delivery jobs
   run one at a time per request and clear its pending flag after SMTP accepts
   the message. A worker exit between acceptance and acknowledgement can resend it.
3. **Check both account flows with an operator-controlled mailbox.** Check HTML
   and plain-text mail. Opening a fresh link must leave the account untouched.
   Complete a reset and a new email confirmation, check that each link works
   once, and confirm that reset ends every session and cancels a pending
   email change. A pre-release link must lead to the appropriate fresh request.
   Use a synthetic secret and private-text marker to check Rails, proxy and
   monitoring output, including rejected requests. Record pass/fail, request ID
   and status only. Never paste a real link or member text into a ticket.
4. **Check the avatar cutover through the deployed ingress.** Confirm existing
   profile images and thumbnails still load. Choose a small test image, leave
   without saving, and confirm the browser sent no upload. Repeat and save to
   replace it. Confirm a rejected image preserves the current photo. Verify the
   5 MiB file limit, the 6 MiB whole-request limit including chunked bodies,
   and the two retired Active Storage write routes. Review profile traffic and
   set `AVATAR_UPLOADS_PER_10_MINUTES` in the deploy environment if the default
   of five attempts per member needs adjusting. An ordinary profile edit must
   still work after the avatar quota is reached.
5. **Review abandoned uploads before enabling deletion.** Run
   `bin/kamal app exec --reuse 'bin/rails retention:abandoned_uploads'`.
   The count and recorded bytes cover unattached database rows older than
   `ABANDONED_UPLOAD_GRACE_HOURS` (48 hours by default). Legacy clients declared
   those sizes, so they are estimates. Choose the grace period using normal
   upload duration and available disk space. Set it in the deploy environment
   and check the report with that setting. Wait at least that long after every
   old upload writer has stopped. To enable the scheduled sweep, set
   `PURGE_ABANDONED_UPLOADS=1` in the deploying environment and redeploy. Omit
   the setting or use `0` and redeploy to return to reporting. The daily 04:00
   Manila sweep queues at most 250 of the oldest candidates. It also resumes
   interrupted physical deletes from `pending_blob_purges`, even in reporting
   mode. Each row records the storage key and service until the original and
   its variants have been removed. SQLite databases,
   deletion records and uploads share infrastructure. Never purge by filesystem
   age or directory size.

**Rollback boundary.** Record a fallback image that retains log redaction,
retired-link handling and closed upload writes. Keep the new schema in place.
If that image is unavailable, close the affected endpoints and pause account
mail while rolling forward. A pre-cutover binary can accept old tokens and
signed upload URLs again. A database restore also rewinds session IDs. Follow the
[offline account recovery procedure](account-deletion-recovery.md) before
reopening sign-in.

**Historical log review.** The production operator owns the review. Inventory
Rails web and job stdout, Docker log drivers and rotations, Kamal Proxy and
Thruster, Cloudflare exports, Mailtrap tracking and event logs, Skylight, Netdata,
and any forwarders, snapshots or backups containing those records. For each
destination record the affected date range, fields collected, people and service
accounts with read or export access, retention of originals and copies, and the
owner and due date for follow-up. Restrict access while reviewing. Preserve
material under incident or retention hold. Record approved expiry or removal
and verify it in each destination.

## Backups and operational checks

### Ride matching and cancellation recovery

`RidePostDispatchRecoveryJob` runs every five minutes in production. It retries
all outstanding route matching and cancellation refresh work, including work that
committed while the queue was unavailable or whose worker stopped unexpectedly.
Matching and broadcasts recheck the current ride; duplicate matching jobs share
the existing subscription and notification deduplication rules. Refreshes may
repeat after partial publication. Completed work is deleted.

In the production console, inspect backlog age and recorded failures with:

```ruby
RidePostDispatch.group(:operation).count
RidePostDispatch.minimum(:created_at)
RidePostDispatch.where.not(failed_at: nil).order(:failed_at)
                .pluck(:id, :operation, :failure_count, :last_error, :failed_at)
```

The error field contains only the exception class, without message contents or
trip details. Check the queue worker and Cable health when the backlog grows.
After restoring service, run `RidePostDispatchRecoveryJob.perform_now` to enqueue
outstanding work immediately. Keep the recurring scheduler running; enqueueing
alone does not acknowledge work, and a stopped worker leaves rows outstanding.

### Backup checks

`config/litestream.yml` configures primary database replication with a one-minute
sync interval. `config/kamal-backup.yml` configures daily Restic snapshots of the
databases, uploads, and deletion registry, with repository checking and retention.
These are configured schedules, not measured recovery guarantees.

Check replication freshness, last successful Restic snapshot/check, disk usage,
overdue/failed Solid Queue jobs, and undelivered notifications. Verify Netdata alert
delivery and an external uptime check through their actual provider settings.
Skylight measures request performance; it does not replace these checks.

Before relying on a backup, restore it into an isolated maintenance environment,
preserve the latest deletion journal, run `bin/rails db:restore:finish`, and verify
deleted accounts remain anonymized and expired chat content is unavailable.
Record the backup date, restore duration, data loss window, and result. Keep the
application offline if reconciliation fails. See the complete
[account deletion recovery procedure](account-deletion-recovery.md).

The [local verification record](verification-evidence.md) includes a reproducible
synthetic SQLite restore drill and history-request baseline. It exercises
application reconciliation; production backup-provider retrieval and upload
restoration still require a separate isolated operational drill.

Accessory images currently retain their existing `latest` tags. Pinning them
requires verifying compatible Litestream/Restic formats and a successful restore;
do not select replacement versions from tag names alone.

## Moderation

Administrators sign in with the existing application account and open `/admin`.
The area provides read-only trip reviews and a no-show incident queue. Review
filters distinguish trip outcomes; incident filters distinguish pending,
confirmed, dismissed, and existing appealed cases. Lists are not paginated.
An incident's detail page brings together the reported participant, route and
departure, historical participation, related reviews, current restrictions, and
decision history. Reports are evidence to review, not confirmed strikes.

The migration preserves the latest known pre-history decision, including its
operator, reason, and recorded time. Its previous outcome and booking restriction
are unknown; earlier unrecorded decisions are not reconstructed.

The available actions confirm or dismiss a no-show, including correcting a
previous decision. Each requires a meaningful reason and an active administrator
who was not involved in that trip. The service records the operator and result,
updates the existing 60-day strike count and booking freeze policy, and notifies
the reported user of either result. The recipient can read the result through
their own notification. Deleted accounts are not notified or restricted again;
anonymized evidence and reasons remain scrubbed.

This area does not edit or delete reviews, grant roles, manage other accounts,
change bookings, or provide a user appeal submission workflow. Existing appealed
records remain readable and can receive a final decision. Private chats keep
their existing access and retention rules. Infrastructure, recovery, and queue
operations continue to use the tools described above.

### Granting and revoking access

Use `bin/kamal console` in production. Identify the intended existing account
before setting its ID below; production seeds do not create operator accounts.
The `admin` attribute is read-only for ordinary model updates, and HTTP forms do
not accept it. A targeted console update deliberately bypasses that protection:

```ruby
admin_user_id = 123 # Replace with the verified operator account ID.
changed = User.where(id: admin_user_id, deleted_at: nil, banned_at: nil)
              .update_all(admin: true, updated_at: Time.current)
raise "Expected exactly one active operator account" unless changed == 1
User.find(admin_user_id).admin?
```

Revoke access from the specific account with the same console boundary:

```ruby
changed = User.where(id: admin_user_id)
              .update_all(admin: false, updated_at: Time.current)
raise "Expected exactly one operator account" unless changed == 1
```

Administrator access is rechecked on each request; revocation applies to an
already signed-in account on its next request. Decisions also recheck the
operator's current eligibility inside the write transaction. Demo moderator
accounts are local-only. Production seeds do not remove accounts that may exist
from older deployments; an operator must review those separately.

### Console decisions

The console may use the same domain service. Check the trip's review evidence and
historical participation before deciding; do not change incident status directly.
Use a real, active administrator account independent of the trip:

```ruby
incident = NoShowIncident.find(incident_id)
reviewer = User.find(reviewer_id)
incident = NoShowIncidents::AdjudicateService.call(
  incident, status: :upheld, reviewer: reviewer,
  reason: "Reviewed participant reports and acceptance/cancellation timestamps.",
  expected_version: incident.lock_version
)
```

Use `:dismissed` for a dismissed case. `expected_version` defaults to the supplied
incident's `lock_version`; a stale case raises
`NoShowIncidents::AdjudicateService::Conflict`. Reload the incident and review the
new decision before deciding again. Do not automatically retry a conflict.
The service returns a fresh incident; keep that return value or reload before
another transition. Changed decisions append history and use a distinct
notification key, so confirmation, dismissal, and a later correction are each
reported once. An unchanged result adds no new decision.

The old waitlist no longer accepts subscriptions. Existing Subscriber records
and anonymous signed unsubscribe links are retained for compatibility and account
deletion cleanup; this is not an active newsletter signup feature.

## Upgrading trip chat

Stop traffic and old workers. Migrate first, then run `bin/rails retention:review_chats`
before reopening. The migration marks only conversations with existing messages
or read markers as unclassified. Both unclassified and restricted conversations
deny access. Restore and startup scrubs repeat the inventory without reclassifying
later withdrawals or clearing holds. Reports contain ride IDs, reasons and counts.

Review the original trip, acceptance and withdrawal timestamps and cancellation
records in a restricted console. Record the ID, evidence, reviewer and decision
in the incident log. Leave uncertain cases restricted. Only after confirming
the same journey and original unexpired deadline, set the reviewed ride's
`chat_review` to `:cleared` under lock. Never read message bodies to infer
a route. Retention continues during review. A known cancellation plus 31 days
is an upper bound for cleanup when the departure is missing. Escalate unknown
deadlines for manual resolution. Do not extend deadlines or roll back the
column in production. If the fallback cannot enforce these rules and the
first-acceptance lock, keep chat and trip edits offline.

## Deletion recovery

Deploy all web and worker processes together with the same journal. Use the
[deletion recovery procedure](account-deletion-recovery.md#pending-requests-and-rollout)
for pending requests, queue failures and restore. Keep protected operations
offline if the journal is untrusted. Require a successful restore scrub and
zero outstanding deletions before reopening traffic. Do not use a fallback
that ignores pending requests.
