# Account deletion and database recovery

Account deletion writes a minimal deletion-intent journal (user ID, account
creation time, deletion time) before changing the primary database. In production,
`ACCOUNT_DELETION_REGISTRY_PATH` points to `/rails/deletion_registry/accounts.jsonl`
on the separate `pasabaya_deletion_registry` volume. Account creation time prevents
an ID reused after restoration from being mistaken for the deleted account.

On the first installation or upgrade to this registry, while the current database
is still authoritative, run `bin/rails retention:initialize_registry` once before
starting the web server. This creates the journal and imports existing deleted
accounts. Initialization refuses to overwrite an existing journal. Never use this
command to bypass a missing journal after restoring a backup.

For database recovery:

1. Stop the web server and workers before restoring anything.
2. Preserve the current deletion-registry volume. Restore database files and
   uploaded files without replacing `/rails/deletion_registry` with an older copy.
   Restic backs up the registry separately from database snapshots; after a host
   loss, recover the latest available journal first. If the current deletion
   history cannot be recovered, keep the application offline until it is reconciled.
3. Run `bin/rails db:restore:finish`. A missing or invalid journal, or a failed
   anonymization, causes the command to fail. Do not serve traffic on failure.
4. In a maintenance console on the restored primary database, retire the
   restored account links, sessions and pending email changes in a transaction.
   Reconcile credential changes made after the snapshot before reopening sign-in.

   ```ruby
   User.transaction do
     CredentialLinkRequest.delete_all
     Session.delete_all
     User.where.not(unconfirmed_email: nil).update_all(unconfirmed_email: nil)
   end
   ```

5. Rotate the Rails `secret_key_base` using the deployment secret store and
   apply it to every web and worker process. Retire the previous signing key
   from cookie verification. A restored SQLite sequence can issue an earlier
   session ID again, so clearing the rows alone cannot retire every signed
   cookie. Rotation also expires existing signed account and asset URLs.
6. Start the application with public traffic still paused. The container
   entrypoint runs retention scrubbing before starting Rails. Verify an old
   browser session is signed out and a fresh login works, then reopen traffic.

Detached avatar blob IDs, storage keys, and service names remain in database
cleanup records until their files are removed. This also allows recovery when
storage deletion fails after a blob row has already been removed. Cleanup enqueue
failures do not undo account deletion; the hourly cleanup task and retention scrub
retry pending purges.

## Pending requests and rollout

Deploy the web and worker versions together while traffic is stopped. Keep the
same separate journal mounted on both. A development checkout also needs a
journal. On a new installation only, run `bin/rails retention:initialize_registry`
before the first sign-in. Never recreate a missing journal to bring a site up.

After the password check, the current session and credential snapshot are checked
under the account lock. Recording intent immediately blocks the account across
processes. The first primary commit revokes sessions, pauses schedules, cancels
outstanding participation and records anonymous notices. A second commit scrubs
personal data. Completed participation survives. Physical avatar deletion retries
separately. A pending confirmation means the request has been accepted and a
worker retries every minute. If confirmation is uncertain, reconcile the journal
before attempting another request.

Each process checks file identity and length under a file lock and reads appended
entries. If a journal is missing, malformed, replaced or truncated, stop traffic
and workers, reconcile against the latest independent backup and restart all
readers. Verify recovered records against deletion history before startup.
A replacement made while the service is stopped cannot be detected from the
primary database alone.

With the queue unavailable, run `bin/rails retention:retry_deletions`. This
executes outstanding cancellations and cleanup inline. Check the exit status
and the completed and pending counts. After restoring delivery, run
`bin/rails runner 'NotificationRecoveryJob.perform_now; RidePostDispatchRecoveryJob.perform_now'`
to resubmit outstanding notices and refreshes. Monitor failed deliveries,
dispatch failures, pending avatar blobs and deletion replay counts. Inspect IDs,
counts and exception classes only. Keep traffic stopped if restore reconciliation
fails. Never roll back to a reader that ignores the journal or reinstate
canceled trips, credentials or erased data.
