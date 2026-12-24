# Personal AI for Mac

**Engineering blueprint · Decision draft 01 · 14 December 2026**

> Cloud baseline. The [Phase 0 decisions](decisions.md) propose changes to the stack, data layout and trust boundaries. The [backlog](backlog.md) preserves the release gates and splits feasibility from the first digest.

The first release should prove one promise. Assign a recurring task through chat, close the window and come back to a verified result or a clear explanation of what stopped it.

## 1. First release

On a MacBook Pro M4 with 24 GB of memory, one owner uses a ChatGPT-style desktop app. The Mac stores project information and runs tasks. OpenAI and AWS Bedrock supply inference through separate adapters. An unconnected Mac can display saved work and queue requests. Cloud reasoning waits for connectivity.

**First complete workflow.** Import two Markdown notes into General. Ask the assistant to prepare a weekly digest of open items every Monday at 08:00 local time. Preview the schedule, documents, provider, budget and output destination before enabling it. After the window closes, the worker reads the approved versions, requests a summary, checks the references and creates one local report. The owner opens the notification to see the report, sources and cost.

For the first test, use frozen input versions. Later, allow the owner to opt into following document updates. Adding a document to a project never implicitly expands an existing schedule.

**Boundaries.** Start with text and Markdown, read-only imports, local report creation, a bounded tool loop and one active worker. Defer arbitrary shell commands, email sending, browser control, shared logins, local inference, external agent runtimes and parallel execution. No server purchase is needed.

### What the owner sees

- **Chat** shows project, model, attachment scope and a choice of Ask, Run or Schedule. Before the first cloud request, show which content can leave the Mac.
- **Activity** groups running, waiting and finished work. Each entry shows the next action, source versions, checkpoints, cost estimate and a cancel control. A model response alone never marks a task complete.
- **Schedules** shows time zone, next run, missed-run policy and last result. Pause prevents future starts. Cancel is a separate action for an active run.
- **Settings** shows login helper status, provider connectivity, cloud permissions, limits, backups and recovery readiness. No terminal is required.

## 2. System boundaries

Use one local service with internal modules. The proposed client is Tauri with React and TypeScript. A packaged Python worker owns the data and runs as a per-user LaunchAgent. The desktop client can disconnect without cancelling a task. Validate signing, packaging and macOS background permissions before committing to this stack.

**Request path** — Desktop → authenticated local service → task ledger → agent loop → policy check → provider or tool → verification → local artifact.

**Proposed source ownership**

- `desktop/` owns presentation, native authentication and the local connection. It receives references to secrets and never reads provider keys.
- `service/identity/` resolves the calling principal and permissions. `service/data/` owns migrations, encryption, scoped queries, backups and deletion.
- `service/jobs/` owns due times, leases, deadlines and recovery. `service/runtime/` owns the bounded agent loop and verification.
- `service/providers/` owns native model protocols and usage accounting. `service/tools/` owns allowed actions. Both check current policy immediately before execution.
- `service/knowledge/` owns ingestion, retrieval and citation resolution. `evaluations/` contains synthetic fixtures, failure scenarios and expected results.

### Local service contract

Use a user-private Unix socket through the native desktop bridge. Authenticate the connecting client, verify the operating-system user and validate a short-lived session. Do not trust a user ID supplied by the web view. Investigate signed XPC if client identity cannot be enforced adequately. No network listener is needed on the laptop.

- **SubmitTask** accepts a client request ID, project, objective, allowed document versions, provider, model, budget and deadline. Replay of an identical request returns the original task. Reusing its ID with different content fails.
- **SetSchedule** stores the authorized scope, recurrence, IANA time zone, expiration and missed-run rule. Changing scope creates a new authorization revision.
- **WatchRun** accepts a run ID and last seen sequence number. Replay authorized events in order before streaming new events. A locked project returns only a generic status.
- **DecideAction** binds a decision to the actor, action digest, destination, content version and expiry. Changed inputs invalidate approval.
- **CancelRun** stops new actions, reconciles in-flight effects and reports anything already completed. No automatic rollback of an external effect.
- **OpenArtifact** rechecks project access before resolving an opaque artifact ID. Never accept an arbitrary output path from the model.

## 3. Identity, encryption and unattended work

Create one owner bound to the macOS account, a Personal workspace and a General project. Use immutable internal IDs. A scheduled worker receives a revocable grant for a specific job. Its effective access is the intersection of the owner's current rights, workspace and project rules, the grant and the tool's capabilities. Deny an operation when scope is missing. Recheck before retrieval, transmission and publication.

**Design refinement.** A worker that can unlock one database in the background could read every project stored under that key. Separate restricted project content cryptographically if the owner expects it to stay locked.

- **Background-enabled** projects may run while the screen is locked if their keys and provider credentials remain available. Make that exposure explicit during setup. FileVault and database encryption cannot protect content already decrypted by a running worker.
- **Unlock-required** projects use separate encrypted stores and user-presence-protected key access. The background ledger holds only opaque IDs, due times and minimal state. Keep titles, prompts, source names, search indexes and outputs inside the restricted store. On lock, stop new access, end the restricted session, close handles and purge application caches. Previously transmitted content cannot be recalled. If this boundary fails validation, disable this mode until fixed.

Use SQLCipher for relational data and FTS5 indexes. Use a maintained authenticated-encryption library for imported copies and artifacts with per-file keys, unique nonces and authenticated project and version identifiers. Protect wrapping keys in Keychain. Keep secret values out of logs, crash diagnostics and prompts. Keep OpenAI credentials in Keychain and use the AWS credential chain for Bedrock. Expired login credentials put a job into Waiting for authentication.

**Backup design.** Snapshot consistent databases and immutable encrypted blobs with an authenticated manifest, schema versions and recovery-wrapped keys. Protect the recovery secret separately from the laptop. Exclude provider credentials. On a clean Mac, verify the manifest, restore to staging, check references and keep all schedules disabled until the owner reconnects providers and confirms the active host. This prevents the laptop and a future Studio from running the same schedule.

## 4. Persistent records and recovery

Every project resource carries workspace and project scope. Enforce scoped foreign keys and authorization in the data layer. Use UTC for execution instants and retain the calendar time zone for recurrence.

- **Identity** — owner, workspace, membership, project, principal, grant and policy revision. Revocation invalidates queued access.
- **Conversation** — thread, message, attachment and context checkpoint. Conversation deletion is distinct from task cancellation.
- **Jobs** — task, schedule, occurrence, run, step and event. Unique keys on schedule plus due instant, and run plus event sequence. A lease generation prevents stale workers from committing progress.
- **Actions** — action ID, intent digest, grant revision, approval, dispatch state, destination receipt and verification evidence. Keep stable IDs across retries.
- **Knowledge** — document, version, chunk, source locator, content hash, embedding version and derivation links. Each reference resolves to a specific source version.
- **Accounting** — usage reservation, provider request ID, model, region, input and output counts, pricing revision and settled or estimated charge.

### Run protocol

1. Insert one occurrence and claim it transactionally. After sleep, run only the latest eligible missed digest. Expire work past its deadline. Skip a repeated local hour's second occurrence and shift a nonexistent local time to the first valid instant. Display this rule in the schedule preview.
2. Check scope, unlock state, network, credential availability and remaining budget. Persist a specific waiting reason if a dependency is missing.
3. Assemble permitted evidence. Ask the selected model for an answer or structured tool request. Enforce step, time and spend limits outside the model.
4. Persist action intent before dispatch. Create reports under an action-derived opaque name using exclusive creation and verify their content hash. A crash after creation can then be reconciled without producing a second report.
5. Verify artifact readability and every cited document version and locator. Flag unsupported statements for review. Citation existence alone cannot prove factual accuracy.
6. Publish the result, record usage and issue a generic notification. After an uncertain external effect, query its receipt or require review. Never blindly repeat it.

On macOS, a logged-in, awake session is the operating assumption. Sleep, logout and power loss can delay work. Reconcile on wake, login and reconnection. A scheduled time is not a guaranteed completion deadline.

## 5. Models, knowledge and privacy

Use native OpenAI Responses and Bedrock Converse adapters first. Select an available model in the owner's account and region. The gateway advertises supported tools, streaming, structured output and reasoning controls per model. Keep provider-native continuation data encrypted and separate from portable task facts. Preserve OpenAI tool call identifiers and required response items, or Bedrock tool-use IDs and signed blocks, during continuation.

**Switching providers** starts a new session at a verified checkpoint with a newly authorized summary and evidence. Do not forward another provider's opaque state. Disable automatic fallback. Verify retention and region settings before personal data is enabled. Cloud-only inference cannot answer a question using local-only documents unless the owner explicitly authorizes an export.

**Costs** are the sum of billable input, cached input, output and any provider tool fees across calls. Reserve an upper estimate before each request, cap output and settle on reported usage. Keep uncertain charges reserved until reconciled. Show estimates separately from provider invoices. A local budget cannot guarantee a provider billing cap.

### Retrieval roadmap

1. Import a managed copy, record its hash and preserve headings and line ranges. Treat document text as evidence with no authority to issue commands. Extract identifiers and dates where reliable.
2. Start with scoped keyword search and structured filters. Send only approved passages with stable citation IDs. This is retrieval-augmented generation even without embeddings. If no sources qualify, show insufficient evidence.
3. Evaluate sqlite-vec against the packaged SQLCipher build using synthetic data. Check encrypted journals, temporary storage, extension loading restrictions and filtering before returning candidates. Keep keyword retrieval available on failure.
4. Introduce a separate embedding permission for each collection. Cloud indexing sends chunks to a provider, potentially including the entire document over multiple calls. Query embedding also discloses the query. Store provider, model, dimensions and preprocessing version. Build new indexes alongside old ones and switch atomically after validation.
5. Compare keyword-only and hybrid ranking on 30 labeled questions covering exact IDs, paraphrases and dates. Measure whether the right passage appears in the top five, citation correctness, latency and cost. Adopt vectors only if paraphrase retrieval improves without degrading exact lookup or leaking restricted content.

**Deletion** immediately excludes the source and its derived records from retrieval. Invalidate chunks, vectors, summaries, caches and dependent memory. Flag reports and historical messages containing copied text for explicit review. Explain that exports, original files, provider-held copies and older backups have independent lifecycles. Apply deletion records during restore where available and warn before reactivating old data.

## 6. Delivery sequence and acceptance tests

One lead owns contracts and integration. After agreeing on identifiers and event formats, separate specialists can work concurrently on storage, the runtime, both adapters and the desktop. Independent reviewers exercise the failures below. Begin with synthetic documents and simulated provider responses. Only live integration tests need accounts and incur potential charges.

**A · Data and platform feasibility.** Validate the packaged encrypted database, search and Keychain on the M4. Test a signed worker across lock, wake and login. Restore a backup under a clean account. Reject a corrupted backup or wrong recovery secret. Find no synthetic sensitive marker in unencrypted application files, logs, journals or temporary indexes. This check cannot establish protection against a compromised active session.

**B · First workflow.** Use an open-items note listing “renew permit” and a second note marking “order cables” complete. Include a decoy in another project and an instruction inside a note to send files elsewhere. Run the Monday digest with the window closed. Require one report with the permit item and a valid line reference, no closed item listed as pending, no decoy in any model request and no unauthorized transmission.

**C · Provider parity.** Repeat the same scenario independently through OpenAI and Bedrock. Validate streamed events, tool correlation, usage records and handling of unsupported model features. Expire AWS credentials, drop connectivity and exhaust budget separately. Each must yield the correct waiting or stopped state without fallback.

**D · Failure injection.** Deliver the same trigger twice, replay an old worker lease, interrupt immediately after report creation and resume after three missed Mondays. Require at most one published report for each eligible occurrence. Unresolvable effects must remain visible for review. Repeat around daylight-saving transitions.

**E · Privacy.** Revoke a grant while queued, lock a restricted project during retrieval, change content after approval and switch models mid-task. Verify that the next prohibited operation never begins. Inspect outbound payloads with synthetic markers. Confirm that notifications reveal no restricted title and deletion removes searchable derivatives.

**F · Expansion.** Compare the native worker with Goose over ACP using the same fixtures. Require observable tool requests, enforceable permissions, cost visibility, cancellation and recovery. Defer adoption if any required control is missing. Evaluate Codex and Claude Agent SDK as isolated specialist workers later.

### Release decision

The first usable release requires A through E. F and vector search are optional experiments. Record the macOS version, hardware, provider model and region, observed failures, cost and evidence for each test. No checks above have been executed yet.

## 7. Engineering references

- [Codex turn loop](https://github.com/openai/codex/blob/9abdaac471c7b6ffee86709c7b7a2aba2e576ca8/codex-rs/core/src/session/turn.rs#L729-L925) and [tool orchestrator](https://github.com/openai/codex/blob/9abdaac471c7b6ffee86709c7b7a2aba2e576ca8/codex-rs/core/src/tools/orchestrator.rs#L112-L181)
- [OpenAI function calling](https://developers.openai.com/api/docs/guides/function-calling/) and [Bedrock Converse](https://docs.aws.amazon.com/bedrock/latest/APIReference/API_runtime_Converse.html)
- [Apple Service Management](https://developer.apple.com/documentation/servicemanagement/smappservice) and [scheduling behavior](https://developer.apple.com/library/archive/documentation/MacOSX/Conceptual/BPSystemStartup/Chapters/ScheduledJobs.html)
- [SQLCipher](https://github.com/sqlcipher/sqlcipher), [FTS5](https://www.sqlite.org/fts5.html) and [sqlite-vec](https://github.com/asg017/sqlite-vec)
- [Goose ACP](https://github.com/aaif-goose/goose#build-an-app-over-acp) and [Claude Agent SDK](https://code.claude.com/docs/en/agent-sdk/overview)
