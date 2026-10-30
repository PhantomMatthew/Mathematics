# Manual study sessions

`learning.session.current/start/get/heartbeat/command/delete` are owner-only
Notebook operations. They implement a user-requested business timer, not
attention detection or learning-effect measurement. They neither require nor
enable analytics, create report subscriptions, nor contribute data to analytics.
Clearing analytics leaves these independent sessions unchanged.

The server counts only intervals between matching authenticated-device
heartbeats, with a 45-second foreground lease (clients heartbeat every 15 seconds).
A gap longer than the lease is discarded in full and pauses the session.
Reads normalize expired work/break timers but never confirm or extend work.
Commands also never credit unconfirmed intervals. Resume is always explicit,
can take over another device's session, and starts a fresh lease without gap
credit, including explicitly ending a still-running break. Pausing or ending
from another authenticated owner device is allowed.
All other work changes require the current session device.

Work reaching zero only creates a `break_due` prompt. Work can continue if the
user chooses; breaks start only through `start_break`. Breaks count wall-clock
time, never work, and expire into paused `break_complete` with `resume_ready`.
`skip_break` resets a full next work interval; skipping while resting leaves the
session paused. `snooze` resets the next prompt threshold to the chosen 1–30
minutes of subsequently confirmed work. Changing either duration resets the
full next work interval from the configuration command; during an existing
break it also resets `break_until` from that command. Confirmed total work is
preserved. These resets discard any not-yet-confirmed interval.

Prompts use stable IDs per cycle and kind. Delivery rechecks the current review
notification preference, quiet hours, and session switch. Gated prompts wait.
At most one new prompt per owner per 30 seconds is made visible; repeated views
can return the same banner ID and clients must not alert again for that ID.
No push provider, background alert delivery, or report daily cap is used.
Manual controls are available even when reminders are disabled.

Database uniqueness enforces one continuable session per owner, including
paused and resting sessions. Stable start IDs cannot restart existing ended
sessions. Commands require an optimistic revision and stable request UUID with
a canonical payload fingerprint. Safe retries return current state without
reapplying a command. Stale heartbeat revisions conflict without double credit.

Session erase and account soft-delete remove session state and command receipts,
retaining only ID/fingerprint tombstones for a bounded seven-day replay
protection window. Account restore and notebook backup restore never restore
timers. Ended/inactive session state and command receipts expire after seven
days. The always-running report maintenance loop performs bounded cleanup even
with analytics disabled and no subscriptions (500 records per table per sweep).
There are at most 200 retained session IDs and 1,000 command receipts per owner;
at quota, new writes fail rather than evict replay protection. Repeated erasure
does not extend previously erased tombstones. Current/get export only the
owner's live retained state; the older notebook backup format excludes sessions.
