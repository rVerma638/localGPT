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

localGPT Home is the one app developed from here on ([ADR 014](decisions.md)). It brings over everything localGPT.app does and replaces milestones 5 and 6 above. localGPT.app keeps working, gets only fixes that protect data, and is retired after step 7.

| Step | Outcome | Done when |
|---|---|---|
| 1 · Chat and providers | Owner account, providers and keys, and browser chat on the same Mac. **On a branch.** | A second provider is added without a code change, a model that isn't found leads to a new chat, and no key appears in browser traffic or logs. |
| 2a · People | Invitations, roles, turning access off, passwords, and a printed code that lets an admin take over from the owner. **On a branch.** | A second person joins with a one-time link and can't open the owner's chats. Turning off their access ends their sessions and replies. |
| 2b · Always on, other devices | A service that runs whenever someone is logged in to the Mac, **on a branch**, and a private encrypted connection for other devices, [designed](household-access.md), which the owner turns on in Home. The server and the browser stay separate, so the server can move to another Mac. | A second person signs in from another device after the Mac restarts and logs in, with no window open. |
| 3 · Usage and safety | Usage and monthly limits per person, an activity log, backup and restore, **on a branch**. The demo model, whose page button is still missing. | A message over the limit is not sent. A backup restored on a clean account opens the same chats, with no signed-in sessions. |
| 4 · Children | Child accounts run by a parent, with the controls below. | A child reaches only the models and hours a parent allowed, and a parent sees what was asked. No child message goes to a provider that no parent has confirmed for children. |
| 5 · Knowledge | Private and shared files, search, cited answers, approved facts and memory. **On a branch.** | Two people ask about the same shared file and open the cited page. A private file never appears in the other person's search, answers or citations. |
| 6 · Digests and schedules | Saved digests, schedules that run once, daily or weekly, and Activity with history and results. **On a branch.** | A person schedules a digest, closes the browser and returns to one completed run with cited results. Restarting the service at any point does not run it twice. |
| 7 · Move from localGPT.app | An optional, explicit move of chats, files, facts, digests, schedules and settings. | Counts and contents match on a synthetic copy and the original is unchanged. Each moved schedule is active in only one app, also after an interrupted move. |
| 8 · Agents and tools | Agents, configurable tools, skills and Bedrock, using C, F and G2 below. | Each tool acts only with the person's current permissions and limits. |

### Household assistant

The [household assistant design](household-assistant.md) gives Home a way to follow through for the family. Prove one repair request in Stage, then introduce individual briefings, recurring duties and limited specialist work. Use the existing people, projects, parent controls, voice, task and connector work. The first demonstration needs no live provider or external account. Keep all current release checks.

**Sequence.** Start when the owner opens the milestone. The GitHub issues record ownership and queue status. Read the actual `ask-your-files` branch and check active pull requests before taking a ticket. Use one writer for each shared file and a different reviewer for verification.

- **I · One repair in Stage.** After the private request and handoff are agreed, the browser, local follow-up and scripted specialist can proceed separately. Rejoin them for a private voice check-in and independent review.
- **J · Preferences and routines.** Show two adults receiving different briefings. Prove an unaccepted pickup stays visibly unassigned and reaches the right person.
- **K · Limited delegation.** Use approved evidence to prepare a private warranty draft in the synthetic environment. Stop before any external action.

| Issue | Lead | Outcome | After |
|---|---|---|---|
| [I01 · #175](https://github.com/rVerma638/localGPT/issues/175) | Codex | Keep one repair request open until the reporter confirms the fix | First |
| [I02 · #176](https://github.com/rVerma638/localGPT/issues/176) | Claude | Share a chosen update with the owner and accept a handoff | I01 |
| [I03 · #177](https://github.com/rVerma638/localGPT/issues/177) | Claude | Let adults report a problem and owners see the decisions they owe | I02 |
| [I04 · #178](https://github.com/rVerma638/localGPT/issues/178) | Codex | Follow up once when a household request is due | I02 |
| [I05 · #179](https://github.com/rVerma638/localGPT/issues/179) | Claude | Try a local warranty specialist while Home stays available | I02 |
| [I06 · #180](https://github.com/rVerma638/localGPT/issues/180) | Claude | Resume a repair by voice and continue privately when needed | I03, I04, I05 |
| [I07 · #181](https://github.com/rVerma638/localGPT/issues/181) | Codex | Independently verify the household repair in Home Stage | I06 |
| [J01 · #182](https://github.com/rVerma638/localGPT/issues/182) | Claude | Let each adult choose how and when Home gives a briefing | I07 |
| [J02 · #183](https://github.com/rVerma638/localGPT/issues/183) | Codex | Let the owner set a recurring duty and an escalation rule | I07 |
| [J03 · #184](https://github.com/rVerma638/localGPT/issues/184) | Claude | Give each person a private briefing and the owner a short decision list | J01, J02 |
| [J04 · #185](https://github.com/rVerma638/localGPT/issues/185) | Claude | Suggest a personal routine only after an adult opts in | J03 |
| [K01 · #186](https://github.com/rVerma638/localGPT/issues/186) | Codex | Use approved evidence for one bounded specialist assessment | I07, J03 and applicable connector checks below |
| [K02 · #187](https://github.com/rVerma638/localGPT/issues/187) | Claude | Prepare a warranty draft for the responsible adult to review | K01 |

**Existing work to reuse**

- Project and account isolation [#37](https://github.com/rVerma638/localGPT/issues/37), task recovery [#53](https://github.com/rVerma638/localGPT/issues/53), voice privacy [#147](https://github.com/rVerma638/localGPT/issues/147), Stage onboarding [#148](https://github.com/rVerma638/localGPT/issues/148) and phone access [#171](https://github.com/rVerma638/localGPT/issues/171) retain their own checks. I07 verifies the combined repair scenario.
- Personal connections and adapters [#150](https://github.com/rVerma638/localGPT/issues/150)–[#154](https://github.com/rVerma638/localGPT/issues/154) stay with their existing owners. K01 depends on the applicable isolation [#155](https://github.com/rVerma638/localGPT/issues/155), single-question tool [#167](https://github.com/rVerma638/localGPT/issues/167) and approval [#168](https://github.com/rVerma638/localGPT/issues/168) controls. Live connectivity [#169](https://github.com/rVerma638/localGPT/issues/169) and plugin design [#170](https://github.com/rVerma638/localGPT/issues/170) remain separate.
- Self-hosted inference [#172](https://github.com/rVerma638/localGPT/issues/172) is separate from [future training](household-assistant.md#far-future--learning-through-model-weights). Model adaptation has no implementation ticket or hardware commitment.

### Children and parental controls

Home will support children under 13, so step 4 is firm. No child uses the app before it is done and reviewed. The controls, and who decided what, are in [children.md](children.md). Parents can change every one of them.

Each provider is off for children until a parent has seen a warning about its terms and confirmed. What the terms say was checked on 24 December 2026, and is to be checked again before release:

| Provider | What its published terms say | For children under 13 |
|---|---|---|
| Google Gemini API | [Terms](https://ai.google.dev/gemini-api/terms), effective 23 March 2026: not for an app directed at people under 18 or likely to be used by them | No. Read strictly, Gemini shouldn't be connected to a Home that children use, even for adults. |
| NVIDIA hosted trial API | [Terms](https://assets.ngc.nvidia.com/products/api-catalog/legal/NVIDIA%20API%20Trial%20Terms%20of%20Service.pdf), version 19 September 2025: testing and evaluation only, and no personal information | No. It isn't for everyday use by adults either. |
| OpenAI API | [Under-18 guidance](https://developers.openai.com/api/docs/guides/safety-checks/under-18-api-guidance): no personal data of children under 13 without zero data retention, plus filters, monitoring and legal compliance | Only with zero data retention set up on the OpenAI account. |
| Anthropic API | [Guidelines for organizations serving minors](https://support.claude.com/en/articles/9307344-responsible-use-of-anthropic-s-models-guidelines-for-organizations-serving-minors): extra safeguards, telling users it is an AI, and compliance with child privacy law. No separate rule for under 13 | Possible with those safeguards. Whether they cover a private household is unclear, so ask Anthropic first. |
| A model running at home | No provider receives the messages. The model's own license still applies | The simplest fit for privacy. Safeguards are still needed. |

### What moves from localGPT.app

Existing logic is reused where the code allows. Anything that assumes one person changes first: each store, search and job must belong to an account.

| Feature today | Reuse | Step | Check in Home |
|---|---|---|---|
| Chat with NVIDIA and OpenAI, encrypted history, shared instructions, date and time | Done in Home, with streaming and more providers | 1 | Reopen a chat after quitting the app |
| Restore the standard instructions | Done in Home | 2a | The standard text returns and is used after saving |
| Offline demo | Rebuilt as a demo model that sends nothing | 3 | Someone tries a chat with no key and no network |
| Replies that finish after quitting | Replaced by the always-on service | 2b | Close the browser during a reply and return to the full answer |
| Reply interrupted by a restart, then copied to the composer | Rules in `Conversation` | 2a | An interrupted question is shown and never resent |
| Import of PDF and text files, with a reason for each refusal | `FileImport`, `DocumentReader` | 5 | A mixed upload keeps the good files and names the bad ones |
| Encrypted library, passages and word search | `Library`, `Passages`, one library per person plus a shared one | 5 | Search never crosses a permission |
| Ask selected files, with citations that open the page or line | `Evidence` | 5 | A missing or unknown citation shows a warning |
| Approved facts | `Knowledge` | 5 | A correction is used in the next answer |
| Workspace, and chats beside a note or digest | Rebuilt as web pages | 5 and 6 | A deleted source stops further sends in its chat |
| Saved digests with cited lines | `DigestContent` | 6 | Every line links to its source |
| Once, daily and weekly schedules, time zones and catch-up after sleep | `ScheduleTiming` | 6 | Clock changes and three missed slots cause at most one catch-up run |
| Test run 20 seconds after saving a schedule | `ScheduleTiming` | 6 | One result appears with the browser closed |
| New chat (⌘ N) and send (⌘ Return) from the keyboard | None. Browsers keep ⌘ N for themselves | 5 | New chat and send work from the keyboard with other keys |
| Activity, with the results of earlier runs | `DigestActivity` as reference | 6 | Deleting a source hides its excerpts from earlier results |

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
