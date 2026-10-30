# User service: independent recovery and family review

## Deployment and access checks

Apply migrations through `000046_account_recovery_cases` before deploying this
service. Existing JWT, PostgreSQL, learner handoff and SMS configuration is
unchanged. Recovery does not send email/SMS and cannot be performed by a parent.

`FAMILY_CASE_OPERATOR_IDS` is an explicit comma-separated allowlist of canonical,
nonzero user UUIDs, loaded when `NewUserServer` is constructed. Default: **none**.
Any invalid entry or more than 100 entries disables the entire allowlist.
Restart the service after changing it. Operators must be active authenticated
users, use access JWTs with a real device UUID, and remain within their JWT's
tenant. They cannot adjudicate a relationship in which they participate.
Configuring an allowlist enables staff review; it does not establish a legal
guardian identity, a legal verification channel, or an external helpdesk.

**Required gateway integration:** before accepting protected requests with a real
user access JWT, call `User.Family` operation `session.check` with `{}` and forward
the **original** `authorization: Bearer ...` metadata. Fail closed on denial or
service failure. The success response is `{"valid":true}`. Do not synthesize an
internal/anonymous-device JWT for this check. Existing anonymous-device accounts
and accounts that have never recovered have no new cutoff; existing anonymous
gateway flows must not be forced to manufacture a registered identity.

The gateway checks every nonempty Authorization header, including raw JWTs
accepted by legacy downstream authentication; omitting the scheme cannot skip
revocation. Session validation is read-only and does not acquire the global
family-mutation advisory lock. Recovery and consent mutations remain serialized,
but an account deletion waiting for that account's AI transaction cannot hold up
other accounts' session checks.

Recovery atomically records an account-specific JWT `iat` cutoff, revokes every
refresh token and consumes the entire recovery-code batch. Replacement tokens
are minted strictly after the cutoff (at most one second of waiting). Old access
tokens remain denied even if the same installation logs in again with the new
password. After recovery, the original signed JWT, a real device and a live
refresh session are required. No Redis or shared-auth claim change is required.
`Family`, `GetMe`, `UpdateMe`, `Logout`, and `DeleteAccount` enforce this in the
user service; gateway enforcement is necessary for notebook/other services.
In-flight requests already authorized before recovery are not retroactively
cancelled. Direct downstream service access must remain internal/network-isolated.

Do not expose recovery request/response bodies to access logs, tracing payload
capture, analytics, account export or notebook backup. Set HTTP `Cache-Control:
no-store` for all these endpoints. Keep public recovery behind the gateway's
per-source and normalized-handle rate limits; do not make user-service gRPC a
public ingress. KDF concurrency is bounded to two process-wide operations.

## Recovery RPC JSON contracts

Use the existing `FamilyRequest {operation,payload}` / `FamilyResponse {payload}`
envelope. Authenticated operations use `User.Family`; public redemption uses
`User.LearnerAuth`. Each operation rejects unknown/duplicate/null fields,
non-object/trailing JSON and payloads over 16 KiB.

| Operation | Exact payload | Response |
|---|---|---|
| `recovery.status` | `{}` | `{available,remaining,generated_at,regenerate_required}` |
| `recovery.generate` | `{current_password}` | `{codes,available:true,remaining:8,generated_at,regenerate_required:false}` |
| `recovery.revoke` | `{current_password}` | `{available:false,remaining:0,regenerate_required:true}` |
| `recovery.recover` (public) | `{username,code,new_password,device_id}` | Standard learner `LoginResponse` JSON |

Management requires the learner's own access JWT, real device and live refresh
session. Generation and revocation also require the existing password.
`available` means a nonempty active batch, not an operator/parent entitlement.
For an independent account without codes, `regenerate_required=true`; for an
account without independent credentials it is false. `generated_at` is nullable.

Codes are eight independently random 256-bit base64url strings, without padding.
Only SHA-256 digests are persisted. Codes appear **once** in the successful
generation response and must be saved by the user outside ordinary app
backup/export. Generation replaces any old batch; a lost response cannot be
retrieved and requires deliberate regeneration after the cooldown. Codes do not
expire automatically; explicit revocation, regeneration, successful recovery or
account deletion invalidates them. Ordinary credential changes retain their
existing refresh-revocation behavior and do not silently regenerate codes.

Generation has a 60-second cooldown. Five failed owner-password proofs or public
code attempts lock recovery for 15 minutes; the shared failure counter/audit is
committed on denial. Valid recovery is transactional and concurrent redemption
can succeed only once. Recovery resets the password using the existing
Argon2id parameters and invalidates **all** remaining codes. A new authenticated
batch must then be generated, subject to the generation cooldown.
The handle is normalized using existing ASCII learner rules; the new password
must be valid UTF-8 and 12–128 bytes. `device_id` is a canonical, nonzero UUID;
the existing installation device is supported. Well-shaped unknown-handle and
wrong-code requests pay the same new-password KDF cost and return the same
`Unauthenticated / LEARNER_RECOVERY_FAILED` error. Malformed JSON is rejected by
the normal strict decoder; exhaustion/storage errors remain operational errors.

## Adjudication RPC JSON contracts

All case operations use authenticated `User.Family`. Existing
`dispute.create` / `dispute.list` remain the initial reporting/blocking workflow;
a participant creates a case referencing an existing dispute.

IDs and `request_id` are canonical nonzero UUIDs. Mutation retries must reuse the
same request ID, body, actor and operation; they return the **original** response,
even after later revisions. Changed bodies with reused IDs conflict.
All non-create mutations require integer `expected_revision` equal to the latest
revision. `external_reference` is optional (default empty) and accepts only
`[A-Za-z0-9._:-]`, maximum 200 ASCII characters: use an opaque helpdesk reference,
not a URL, identity number or uploaded document. Required reasons are nonblank
UTF-8, at most 2,000 characters, with no control characters except newline/tab.
Do not enter identity documents in free text.

| Operation | Exact payload |
|---|---|
| `case.capabilities` | `{}` |
| `case.create` | `{id,request_id,dispute_id,reason,external_reference?}` |
| `case.list` | `{cursor?,limit?}` |
| `case.get` | `{id}` |
| `case.submit_info`, `case.appeal` | `{id,request_id,expected_revision,reason,external_reference?}` |
| `case.operator.list` | `{cursor?,limit?}` |
| `case.operator.accept` | `{id,request_id,expected_revision}` |
| `case.operator.request_info` | `{id,request_id,expected_revision,reason}` |
| `case.operator.decide` | `{id,request_id,expected_revision,reason,external_reference?,decision}` |

`case.capabilities` returns
`{human_review_ready,is_operator,blocked_message,legal_identity_verified:false,shared_access_restored:false,retention_days:365}`.
When no operator is configured, reports/cases can still be submitted, but
operator actions fail with actionable `FAMILY_HUMAN_REVIEW_UNAVAILABLE`; no fake
acceptance or legal review is reported.

Create and mutations return a case:
`{id,dispute_id,relationship_id,reporter_id,parent_id,child_id,status,revision,reason,external_reference,decision,appeal_count,created_at,updated_at,expires_at,legal_identity_verified:false,shared_access_restored:false}`.
The top-level reason/reference describe the original request. Subsequent
information and decision reasons are immutable audit entries.
`case.get` adds `audit:[{revision,actor_id,action,reason,external_reference,decision,created_at}]`
in revision order.
List responses are `{items:[case...],next_cursor}` with UUID keyset cursors,
default limit 50 and maximum 100; empty `next_cursor` means end. Participant
lists/get expose only their own relationships; configured operators have
tenant-scoped list/get without private notebook access. An operator's own cases
are excluded from the operator queue and cannot be adjudicated by that operator.

State transitions:

- `submitted` or `appealed` → operator acceptance → `accepted`.
- Assigned operator: `accepted` → `information_requested`; a participant's
  information submission returns it to `accepted`. Information can also be
  added while `submitted`, `accepted`, or `appealed`.
- Assigned operator: `accepted` → `decided`, using `uphold_restriction` or
  `close_no_finding`. Both are administrative decisions, never legal identity
  verification.
- Participant: `decided` → `appealed`, once per participant (two total).
  Acceptance after appeal starts a new review. The previous decision remains
  visible in audit.

Creating/reviewing/appealing a case keeps all pair grants revoked and invalidates
pending handoffs/invitations. No decision reactivates a grant or allows parent
credential reset. `close_no_finding` only removes that report's block on **new**
learner-confirmed consent; every other unresolved report still blocks it.
An appeal withdraws that eligibility and revokes even a subsequently consented
grant. Staff cannot use this API to obtain learner or notebook credentials.

## Bounds, retention and deletion

One case per dispute; at most 20 retained cases for either participant; maximum
20 information submissions per participant, 100 immutable case events/revisions
and one appeal per participant. The information limit reserves audit capacity
for operator decisions and appeals. Additional
events require an explicit conflict/limit response, not silent truncation.
Case detail/readability expires 365 days after creation. Audit cascades with the
case and with physical learner-account purge. Snapshot participant/operator UUIDs
have no foreign key to a parent/staff user: deleting that user does not erase
the learner's report or turn it into shared access.

The user-service entrypoint runs a one-minute retention sweep: at most 500
expired cases, 500 expired recovery-audit rows and 500 old dispute-reason
redactions per sweep, with a ten-second timeout. There is also bounded
opportunistic case cleanup on successful case operations. Expired cases are
unreadable regardless of cleanup backlog. Operators can invoke
`PruneAccountGovernance` from an internal maintenance harness if needed.
After 365 days, original dispute reasons are redacted; minimal identity/reference
tombstones and the fresh-consent eligibility flag remain to prevent a dispute
bypass. This is a restriction record, not proof of guardianship.

Recovery audit contains only account reference, action and time, maximum 100
events per account and 365-day retention; no password, code, digest, handle,
device or IP is stored there. Soft account deletion revokes recovery codes and
existing consent. Physical account purge cascades recovery and learner-owned
case data. No recovery secret is included in account reads or backups.

## Deferred validation

No tests, builds, lint or database validation were run during implementation.
New focused scenarios are in `account_governance_test.go` and
`account_governance_smoke_test.go`: strict operation schemas, fail-closed operator
configuration, owner-proof denial counters, explicit code revocation, one-time
concurrent redemption, entire-batch invalidation, old-password/refresh/access
denial, same-device login without old-token revival, anonymous-account behavior,
configured operator queue/action authorization, stable idempotent retries,
revision conflicts, request-information, fresh-consent-only closure, appeal
reblocking, bounded audit and expiry. Existing handoff/credential/deletion suites
must also be run in the parent's final validation phase after migrations.
