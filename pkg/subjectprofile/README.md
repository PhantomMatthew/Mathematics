# Subject profiles

`Default()` loads the embedded [`defaults.yaml`](defaults.yaml), which is also the
complete editable YAML example. `Load(path)` **replaces**, rather than merges,
the built-ins. Set `SUBJECT_PROFILES_FILE` on knowledge-svc to load that file at
startup; unset uses built-ins. Invalid configuration stops startup.

The top-level `profiles` list requires `code`, `name`,
`generation_instructions`, `verification_instructions`, `grading_instructions`,
and `comparison` (`math` or `strict`). `aliases` is an optional string list.
`partial_credit` is an optional boolean (default `false`, so files written before
this field existed keep working unchanged). When `true`, LLM-graded subjective
answers of that subject receive per-rubric-point partial credit
(`score_ratio` 0..1 plus `rubric[]`); single-choice and deterministic exact-match
items stay all-or-nothing regardless. Built-ins enable it for 语文/英语/物理/化学
and keep it off for 数学 and unknown (generic) subjects. Malformed partial-credit
LLM output falls back to whole-answer grading. Review scheduling treats a partial
score as a pass at `PARTIAL_CORRECT_THRESHOLD` (review-svc, default 0.6); see
ARCHITECTURE.md “过程分/部分分判分”. The flag reaches practice-svc through
knowledge-svc's `GetSubjectProfile.partial_credit`.
Codes must match `[a-z][a-z0-9_-]*`; `generic` is reserved. Names, codes and
aliases must be unique after outer-whitespace trimming and case folding,
including within a profile. Unknown fields, extra YAML documents, empty lists,
empty instructions, unsupported comparisons and configured nonzero `id` fail.
Copy the defaults and modify them; omit a redundant alias equal to the code/name.

`Resolve(id, name)` matches actual catalog names or aliases, never numeric ID
conventions. Returned `ID` and `Name` are exactly the supplied metadata.
Unknown names resolve to `code: generic`, `comparison: strict`; missing IDs are
not fabricated. Metadata case folding must never be applied to answers.
For strict deterministic comparison, trim outer whitespace only and preserve
internal spaces, case and punctuation. This package does not implement a comparator.

`Provider.GetSubjectProfile(context.Context, uuid.UUID, int16) (Profile, error)`
is the shared service-client interface. Knowledge's authenticated
`GetSubjectProfile({subject_id})` RPC accepts IDs 1–32767, returns `NotFound` for
absent catalog subjects, and returns actual catalog ID/name plus resolved code,
instructions and comparison. It accepts normal authenticated users and internal
service identities (including a nil acting-user UUID), using existing auth.
No database schema change or subject-specific scoring schema is required.
