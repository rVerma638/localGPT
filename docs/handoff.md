# localGPT handoff

**Milestone 4 preview · Separate Digest, Schedules and Activity verified.** Follow the [current plan](backlog.md) and [working agreement](../AGENTS.md). Personal-AI is reference only. The original Cloud handoff below is historical.

- 24 December 2026 · Added localGPT Home step 1: a separate app that runs a family server on this Mac, with an owner account, provider and key management, and streamed browser chat. See [ADR 013](decisions.md). The server's 18 tests passed on Linux with a stand-in provider and stand-ins for Apple's crypto. Independent source review found no key leak or cross-account access. Fixed its findings: look-alike names and made-up names weakened the password wait, a removed provider could return, deep nesting could block a chat, and closing the window quit the server. A real browser completed setup, a refused key, chat, reload during a reply, stop and sign-in there. The Mac build runs in GitHub Actions. No real provider, personal data or production Keychain item was used.
- 24 December 2026 · Closed five review findings in localGPT Home. The session moved from a cookie, which other local ports would receive, to page storage and a header. Failed sign-out hides chats and waits for the server to confirm. A provider's address is fixed. Provider events have byte and line limits. Tab titles no longer show chat titles. 21 server tests passed on Linux, and a browser run stopped the server during sign-out. Sessions from earlier builds end, so sign in again. Models are now labeled as not for chat, not tried, added by hand or no longer listed, because NVIDIA's public list mixes them. NVIDIA's documented chat models come first, and a model that isn't found leads to a new chat, after a tester's NVIDIA model returned 404. The exact model and cause are unknown. New chats prefer a model that has answered with the current key. 26 server tests passed on Linux.
- 24 December 2026 · Added the encrypted knowledge library, PDF import and cited answers from chosen files. See [ADR 012](decisions.md). The storage, search, migration and chat logic passed 60 tests in a Linux harness that replaced Apple-only parts with stand-ins. **Not run:** the Mac build, PDF import, app packaging with the SQLCipher framework, the interface, and the move of the owner's own data.
- SwiftUI app in Sources/Desktop, shared models, encrypted vault and NVIDIA and OpenAI adapters in Sources/ChatCore. See [README](../README.md) for build and normal usage.
- Lead verified ten offline tests, release packaging, ad hoc signature, native demo send, quit, reopen, restored sample and Settings. Independent source review identified draft loss, missing save retry, prompt-derived window titles and account-switch disclosure. Fixed all four. Regression tests cover draft and save recovery.
- 16 December 2026 · NVIDIA Nemotron 3.5 Lightning added. Separate Keychain accounts and provider-bound conversations. Catalog lookup listed the model. Verified local Keychain import, 16 offline tests and release build. Review prompted model-field validation and independent handling of unavailable provider keys. Live OpenAI, billing and cancellation remain unverified. The demo is scripted. This was the foreground-only M1 build.
- After owner approval, the open app showed restored sample history and NVIDIA Nemotron selected for a fresh chat. The owner confirmed a successful live Nemotron response in the app. Ask the owner before further Keychain access.
- 17 December 2026 · Fixed lost submissions. The app saves a prompt before sending and displays unanswered prompts as interrupted after restart. No automatic replay. All 19 offline tests and the signed local build passed. An isolated process running ChatModel with the real vault and synthetic secrets was killed after Send, before the reply. A fresh process recovered one interrupted command. Independent source review found no blockers. No personal history, Keychain, live inference or GUI relaunch tested for this fix.
- 17 December 2026 · M2 uses a short-lived process for each manual Send. Wait for Running in background before quitting. See [ADR 006](decisions.md) for the boundary. One attempt, one active job, encrypted result and a three-minute deadline. No service installation, automatic retries or history migration.
- Verification included 25 passing offline tests, ad hoc release packaging, a separate signed test app with synthetic storage, and an actual ⌘Q while the worker ran. The reopened chat showed the correct second reply. The automated test observed one encrypted receipt while the desktop was absent and no duplicate after two launches. Independent review identified a stop/cleanup race. Added an admission check, atomic directory retirement and cancellation regression tests.
- Live background inference, lock/sleep and login recovery, A1–A4 service and restore checks remain unverified. No personal Keychain access or paid calls for M2. Do not open the owner build for testing without permission. Use `bash scripts/test-background.sh`.

- M3 adds a Knowledge screen for UTF-8 Markdown and text imports, owner-entered facts, selected-source search and exact line citations. The library is encrypted in the local history snapshot. Chat requests never attach library content. See [ADR 007](decisions.md).
- Verified 29 offline tests, signed release packaging and the isolated quit-and-return regression. In the isolated native app, imported two notes, selected one and saw its cited line with the decoy excluded. Added and corrected a fact, confirmed process exit, and verified the corrected value after relaunch with source selection reset. Automated tests covered deletion, old-version citation invalidation, a same-key ciphertext copy and provider isolation.
- Expanded the file picker to common UTF-8 structured formats. Verified JSON and CSV import and their original line citations in the isolated Mac app. All 29 offline tests, signed packaging and the quit-and-return check passed again.
- Independent source review identified file-open and downgrade issues. The revised import checks the opened descriptor before reading. Older app builds reject snapshots that contain Knowledge rather than rewriting them. Independent recheck passed. Production restore, project permissions, fact expiry and the broader release checks remain open. M1 through M3 work is local and unpublished.

- M4 adds Digest Activity with one weekly offline schedule, up to four selected notes, a 20-second first-run test option, stop control and recent results. The worker holds selected input in memory and writes encrypted line locators. See [ADR 008](decisions.md).
- Passed 34 offline tests, the signed release build and the extended background regression. The native probe started the digest from the GUI, quit with ⌘Q and confirmed the desktop exited before the deadline. One new receipt appeared while it was closed. Reopening showed the new cited permit item, with the completed task and unselected decoy excluded. The test schedule was stopped. The prior run was retained.
- Independent source review caught races at startup and directory retirement. The lock and retirement fixes passed independent recheck. Calendar tests covered the spring gap and repeated autumn hour. A full week of elapsed recurrence, physical sleep and logout, service installation and restart, and the remaining B2 and D checks were not run. M4 work is local and unpublished.

- M4 follow-up separates reusable, named Digest actions from Once, Daily and Weekly schedules and from completed Activity results. Schedules shows the next run and fixed time zone, and a completed one-time schedule shows no next run. Earlier weekly tickets and receipts migrate in place. See [ADR 009](decisions.md).
- All 36 tests passed, including cadence, daylight-saving and legacy receipt coverage. The signed probe passed the background suite. In the Mac UI, saved a new action, verified distinct daily and weekly next-run previews, scheduled a one-time run, quit with ⌘Q and observed exactly one new encrypted receipt before reopening. Schedules showed completion and Activity showed one result for that action with the correct source line. Independent source review and recheck passed. The preview still supports one active schedule and requires the macOS session to stay signed in.

- Live NVIDIA and OpenAI sends now capture the Mac’s timestamp and time zone. **Settings → Admin** edits the shared instructions, stored encrypted and sent separately from chat history. Offline demo and scheduled digests do not use this context. Verified both provider payloads, fresh time on consecutive sends, 39 passing offline tests, signed release packaging, and background chat and digest regressions. Verified save, tab switching, relaunch persistence, and reset in the isolated Mac app. Independent source review and recheck passed. Live provider replies were not tested.

- Home is the main window. My workspace shows the encrypted library, saved digest actions and Activity results. The assistant and expanded Chats share a thread per note or digest run. Explicit inclusion applies to follow-ups in that thread. See ADR 011 for current scope and legacy restrictions.
- 41 offline tests passed. Verified signed packaging, independent review, one background reply and one digest with the desktop absent, plus reopening twice. In the synthetic Mac app verified Home, workspace, completed digest, line navigation, OpenAI Settings routing and an offline panel reply saved to Chats. Verified live-provider request construction with synthetic keys only. No production library, Keychain or billable provider calls used for this change. Local and unpublished.

- Follow-up build verified with 43 offline tests, signed Mac packaging, background regression and independent review. The isolated app recalled turn one on turn two, preserved the draft between Expand and Back, and restored the digest conversation after opening a citation. Simulated both providers including reload, scope mismatch and deleted sources. No live inference or production data checks. Changes remain unpublished.

## Original Cloud handoff

Open a local checkout of rVerma638/localGPT on main in Codex Desktop. The cloud conversation produced design documents only. No dependencies, macOS services, credentials or cloud resources were configured. Check the current branch and any later changes before assuming this snapshot still describes the repository.

The division of work and original gates below provide background. Use the [current packet order](backlog.md) for dependencies, including the early recovery and privacy checks.

## Division of work

Keep one lead responsible for shared interfaces, trade-offs and integration. Use parallel specialists on independent work once boundaries are agreed. The first version of the product itself runs one worker. Multi-agent development does not require concurrent runtime agents.

| Workstream | Primary responsibility | Evidence for integration |
|---|---|---|
| Data and knowledge | Scope checks, encryption, migrations, citation lineage | Wrong-key rejection, scoped search, deletion and restore results |
| Mac platform | Signed helper, local IPC, wake and login recovery | State transitions on a physical Mac |
| Runtime | Plans, leases, action receipts, limits and verification | Replay and crash tests |
| Providers | OpenAI and Bedrock adapters | Synthetic protocol traces with no credentials |
| Desktop | Chat, Activity, Schedules and Settings | Keyboard access, clear waiting states and reconnect behavior |
| Security and QA | Independent review and adverse cases | Reproduction steps, expected and observed results, unresolved risks |

Keep GitHub as the shared record. Use separate branches or worktrees for independent changes. Cloud workers can exercise portable logic with fabricated fixtures. Test Keychain, signing, LaunchAgent behavior and actual sleep/wake on macOS. Keep secrets and real user data out of Git, CI logs and support bundles.

## Delivery sequence

Follow the [blueprint acceptance tests](blueprint.md#6-delivery-sequence-and-acceptance-tests).

1. **A — Feasibility.** Establish whether the packaged SQLCipher build supports FTS5, authenticated IPC works and a locked session enforces the intended key boundaries. Test an encrypted restore on a clean account. Document alternatives if any assumption fails.
2. **B — One complete outcome.** Use a simulated provider and two synthetic notes. Schedule a Monday digest, close the UI and reconnect. Verify exactly one report with a resolvable citation and no data from a decoy project.
3. **C — Provider parity.** Replay fixtures first. With authorized credentials and a spend limit, repeat on OpenAI and Bedrock. Record region, model, failures, usage and elapsed time. No automatic fallback.
4. **D and E — Recovery and privacy.** Interrupt after writing but before recording success. Repeat triggers, revoke grants and lock restricted projects mid-run. Verify safe recovery and inspect outbound synthetic payloads.
5. **F — Optional experiments.** Compare Goose over ACP. Evaluate vectors separately against 30 labeled retrieval questions. Track task success, latency, interventions, duplicate effects, disclosure failures and cost per success.
6. **Later releases.** Add specialized projects, richer file ingestion, explicit memory management and reviewed tool integrations. Evaluate parallel read-only workers, local model endpoints and a dedicated Studio host only as needs justify them.

## Open decisions

No implementation stack has been validated. Resolve worker packaging, Keychain access under lock and backup recovery before real data. Choose the initial AWS region, enabled models, retention settings and spend caps before live calls. Decide whether restricted projects need a separate user-present process. Revisit shared accounts and remote device authentication before expanding beyond one owner.

For each decision record the date, options, evidence, rationale, owner and conditions for revisiting it. Keep planned tests distinct from results. The snapshot contains no executed application tests.
