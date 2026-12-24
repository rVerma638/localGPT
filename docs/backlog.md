# Product milestones

Build fresh in localGPT. Personal-AI remains reference material only. Demonstrate each outcome on the Mac before expanding scope. The milestones below supersede the original packet order.

| Milestone | Depends on | Observable outcome and independent check |
|---|---|---|
| 1 · Native chat | None | Configure NVIDIA or OpenAI in Settings, chat and reopen encrypted history. Review key handling, provider boundaries, failure and restart. **Complete.** The local build passed 16 offline tests and the owner confirmed a live NVIDIA Nemotron response. |
| 2 · Autonomous task | 1 | **Quit-and-return preview delivered.** One explicit request continues outside the GUI. Signed offline worker tested. Live background inference and wider A0–A4, D/E release checks remain open. |
| 3 · Knowledge and memory | 2 | **Local preview.** Import PDF and text files, ask about chosen files with citations, and correct approved facts. The full B1, E and G1 scope, including production restore and project policies, remains open. |
| 4 · Scheduling | 2 and 3 | **Offline preview.** Save a digest action, schedule it once, daily or weekly, and inspect cited results in Activity after quitting. Service restart, physical sleep testing, live spending controls and the remaining B2 and D criteria stay open. |
| 5 · Platform | 4 | Add Bedrock, configurable tools, skills and agents. Verify provider parity, authority and spend using C, F and G2. |
| 6 · Studio | 5 | Transfer encrypted state and scheduling authority. Independently attempt duplicate execution on the retired host using G4. |

## localGPT Home

The owner chose a home server for the family on 24 December 2026 ([ADR 013](decisions.md)). It takes priority over milestones 5 and 6.

| Step | Outcome |
|---|---|
| 1 · Admin and providers | Create the owner account, add providers and keys, and chat in a browser on the same Mac. **On a branch.** |
| 2 · People | Invitations, roles, the owner's recovery code, other devices over a private network, and turning access off. |
| 3 · Controls | Models and monthly limits per person, usage, an activity log, backup and restore. |
| 4 · Files | Private and shared files with cited answers. |
| 5 · Child accounts | Only if needed, and before any child uses the app. |

## Engineering reference

Use the relevant portions of the original A–G test matrix below as risks arise. These rows are not separate owner approval requests. The A–E full release criteria still apply. M1 is a development preview. Its manual chat path has no tool execution or autonomous spending. Before enabling autonomous cloud calls, implement and verify reservations and the applicable C1 controls.

### Longer-term service feasibility after the M2 preview

Deliver a minimal signed test app and per-user worker. Submit a synthetic task, quit the entire GUI, allow a delayed deterministic operation to run, reopen and fetch its verified result by ID. Repeat across a crash. The observer should see one result and an ordered record of what happened. The result informs the feasibility decision. Distribution is out of scope. Signing material stays outside Git. Use synthetic Keychain items. No provider credentials, live inference, real documents, vector extension or general tool runner.

Start the worker work with A0. Agree on the state machine, error codes, input bounds and fixture oracles first. The critical path is A0 → A1 and A2 → A3 → A4 → B. A2 can begin with storage tests in isolation. Its packaged acceptance depends on A1. Stop and record the failed assumption before expanding scope.

| ID and owner | Depends on | Deliverable and acceptance | Independent test |
|---|---|---|---|
| A0 · Lead | Build authorization | Minimal target graph, ignore rules, dependency pins, rights review, versioned commands, event and error fixtures, fake clock and stable IDs. Document a clean local build and test command. | QA uses a clean checkout, verifies no provider credentials or network at test time, replays a valid request, changed digest and unsupported protocol. |
| A1 · Mac | A0 | Signed client and sandboxed LaunchAgent with authenticated XPC, minimal Keychain probe and autonomous due check. Show registration status and reconnect after GUI quit, worker restart and login. | Security tests wrong signed client under same user, right team/wrong ID, fake service, stale connection and GUI key access. QA observes real lock, wake, disabled registration and cold launch. |
| A2 · Data | A0, A1 for packaging | Pinned SQLCipher and FTS5 in signed worker. Keyed schema read, scoped migration, byte limits, rollback, search and retrieval of synthetic content succeed. | Security tries wrong/missing key, plain SQLite, cross-project reference, failed migration and forced sort. Inspect link map, live journals, temp files, caches, logs and diagnostics for a synthetic marker. Document inspection limits. |
| A3 · Runtime | A1, A2 | Persist synthetic request, claim fenced lease, verify result and commit report, receipt and event once. Reconnect from last sequence and resolve the same digest. | QA kills before commit and after commit before reply, races identical request IDs with matching and changed content, repeats triggers and replays a stale lease. Changed content must conflict. Require zero partial reports, exactly one final publication on successful recovery and no stale writes. Security revokes just before commit and expects zero publication. |
| A4 · Data | A3 | Full feasibility gate A. Rotate keys and restore a consistent authenticated encrypted snapshot under a clean account. Rebind keys with prior authority disabled. | Security tests wrong secret, missing entries, tampering, WAL-only committed data, interrupted restore and a pre-deletion backup. Verify original survives failure, no credentials restored and no task auto-starts. |

If A1 fails, diagnose signing, Mach name, sandbox and Keychain configuration separately. Do not weaken peer checks. If A2 fails, evaluate an audited SQLCipher build or binding before changing databases. If the helper cannot run while locked, show a waiting state and narrow the promise. Expose no restricted project option.

## Product path · B through E

| ID and owner | Depends on | Deliverable and acceptance | Independent test |
|---|---|---|---|
| B1 · Knowledge | A4 | Import two frozen Markdown notes with hashes and locators. Filter by authorized versions and return exact IDs, dates or insufficient evidence. | QA adds a higher-ranking decoy project, stale version and embedded send instruction. Check every retrieved ID and simulated outbound byte. No decoy or extra action. |
| B2 · Runtime + Desktop | B1 | Ask, Run and Schedule on the same contracts. Preview Monday 08:00, IANA zone, missed-run rule, scope, destination, simulated model and budget. Quit GUI and reconnect through Activity. | QA verifies one report with “renew permit” and correct source line, no pending “order cables”, no injected action, visibly simulated cost and no connectivity required. Test keyboard use, VoiceOver, denied notifications, pause versus cancel and visible repair paths. |
| C1 · Providers | B2 | Separate Responses and Converse adapters use recorded synthetic frames. Test capability negotiation, native replay, reservations, usage and waiting reasons. Only mock transports. | QA splits and duplicates frames, corrupts arguments, drops final usage, replays tool IDs, requests unavailable features and expires auth. Require one effect for duplicate valid calls and zero for malformed, incomplete or denied calls. No double charge, fallback or send over budget. |
| D · Runtime | B2, C1 | Recover interrupted jobs and uncertain sends. Persist deadline, cancellation, retries, lease generation and missed-slot decisions. | QA injects failures at every durable transition and after dispatch before receipt. Cancel, restart and deliver a late receipt twice. Require one reconciliation and no new dispatch or publication. Test three missed Mondays, clock rollback, spring gap, autumn fold, time-zone edits, sleep and logout. One eligible publication at most. Ambiguous remote effects remain visible and unresent. |
| E1 · Security + Knowledge | C1, D | General privacy gate. Immediate grant revocation, deleted-source exclusion, revisioned approvals, consent preview, redacted notifications, logs and watch replay. | Independent Security changes inputs after approval, revokes while queued and mid-stream, deletes a source, changes models within a provider, switches providers and inspects captures. Require renewed consent and no old continuation reuse on either switch. No new prohibited read, send, replay or commit. Disclose already-sent effects. |
| E2 · Mac + Data | A4, E1 | Restricted privacy gate. Separate user-present boundary, key domain and indexes. Only minimal opaque metadata while unavailable. | Independent Security locks during retrieval, streaming and publication. Test cached handles, cold start, fast user switching, remote session and unlock. Reject stale access and require fresh presence. If guarantees are unresolved, keep disabled and E open. |
| C2 · Providers + UX | C1, D, E1 and explicit live authorization | Select models, account, region, retention, pricing revision and maximum spend. Run B2 independently on Responses and Converse with synthetic inputs. Show permission, usage, cancellation and terminal-free reauthentication. | QA checks source support and receipts against the same oracle, verifies request IDs and reported usage, exercises offline, expiry and budget stops. No account or access means blocked, never a simulated pass. |

**Release rule.** A through E, including A4, C2 and E2, are required by the Cloud blueprint. No full release or personal data while these gates remain open. A General-only prototype can demonstrate progress. A narrower release requires a recorded scope amendment and independent security review. Bring D and E failure cases into each earlier packet as applicable. The rows above describe final integrated reruns.

## Optional work and expansion

| ID and owner | Depends on | Acceptance and independent evaluation |
|---|---|---|
| F1 · Runtime | B2, C1, D, E1 | Compare Goose ACP to the native loop on identical fixtures, then isolated Codex and Claude workers only for a concrete specialist need. QA measures successes, latency, interventions, upgrade effort and cost per success. Security tries policy bypass, transcript escape, restart and late cancellation. Any unmediated access, duplicate effect or unknown cost blocks adoption. |
| F2 · Knowledge | B1, E1 | Freeze 30 labeled questions, proposed split of 10 each for IDs, dates and paraphrases. Compare keyword, scoped exact vector and hybrid top-five hit counts, citation correctness, p95 latency, index size and cost. QA requires better paraphrase hits, no exact/date or citation regression and zero leakage. Test more than five closer unauthorized matches, missing extension, independent index/query consent and rebuild rollback. No dynamic extension loading from arbitrary paths. |
| G1 · Product + Data | A–E | Add editable, expiring, owner-approved memory and additional projects. QA checks provenance, conflict, expiry, correction, deletion, restore quarantine and no cross-project recall. |
| G2 · Runtime + UX | A–E | Add versioned agent and skill definitions with explicit model, tools and limits. Security tests malicious instructions, changed skill versions and revoked permissions. A skill can only narrow authority. Gate each additional tool separately. |
| G3 · Providers | C2, E1 | Optional local API adapter. QA verifies declared capabilities, endpoint pinning, no unintended network traffic and measured memory pressure on the actual Mac. |
| G4 · Mac + Security | A–E | Studio transfer starts disabled. Reconnect credentials, verify old host retired, reconcile effects and explicitly activate one scheduler. QA restores an old snapshot and attempts dual activation. Block transfer without evidence of retirement. Remote access additionally requires paired devices, authenticated transport and revocation tests. |

F1 and F2 are independent experiments. Neither blocks the digest. Live experiments require separate authorization and limits. A small retrieval corpus guides a local decision and does not establish broad model quality.
