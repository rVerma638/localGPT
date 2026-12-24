# Phase 0 · Mac development readiness

**14 December 2026 · Planning complete, implementation unstarted.** The checkout is ready to plan and, once the build is requested, start an offline feasibility test. Signing, encrypted storage, unattended execution and provider compatibility remain unproven. There is no release candidate.

## Recommendation

First prove that a signed, per-user helper can serve the intended desktop app, reject an impostor, remain available after the app quits and commit one synthetic result in encrypted storage across a crash. No model or full chat UI is necessary for that test. A failure here would change the application boundary and packaging. A successful chat demo would tell us little about either.

Keep the Cloud design's one owner, modular service, independent scheduler, explicit grants, native provider adapters and weekly digest. Change the order of work and test these alternatives first.

| Cloud draft | Phase 0 recommendation | What changes the decision |
|---|---|---|
| Tauri, React, Rust bridge, packaged Python, private socket | SwiftUI client, Swift LaunchAgent and authenticated XPC. Both target Macs run macOS. | An unsolved signing, sandbox or SDK constraint, or a real cross-platform client requirement |
| Encrypted database plus separate files from day one | Store bounded Markdown and reports in the same SQLCipher transaction as their receipts. | Measured size, backup or streaming pressure |
| Lock ends all access to restricted content | Offer only explicitly background-enabled General in the prototype. Keep restricted mode unavailable pending evidence. | A separately keyed, user-present boundary passes the full privacy gate |
| First workflow doubles as first milestone | Split platform feasibility, recovery, simulated digest and live parity. Bring adverse tests into each step. | [Backlog and release gates](backlog.md) |
| Select one scheduler after restore | Disable restored authority. Require evidence the old host stopped before enabling another. | A later shared fencing mechanism if both hosts must remain active |

See the [proposed decision records](decisions.md) for evidence, alternatives and shared contracts. These proposals refine the [Cloud blueprint](blueprint.md). They do not retroactively change its release criteria.

## What was inspected

The initial tree was clean on `main`. HEAD, the local tracking branch and [GitHub main at inspection](https://github.com/rVerma638/localGPT/commit/54a5dc28b292ddbaeed0f221482275132ab21c3c) agreed at `54a5dc2`. Four commits and four tracked files, all read in full. Only README, research, blueprint and handoff existed. No manifests, application, tests, CI, dependency pins, agent instructions, ignore rules or root license were present. Public visibility alone does not settle redistribution intentions. Decide licensing before distribution.

Read-only checks used Git status with optional locks off, history, tracked files, GitHub commit lookup, OS and hardware queries, PATH discovery, version and package metadata, selected SDK headers and SQLite in memory. No account contents, signing identities, secret values, private documents or environment dumps were inspected. Results are limited to this session and the locations checked.

| Observed locally | Implication |
|---|---|
| macOS 27.2.1 arm64, Apple M4 Pro, 12 CPU cores, 24 GiB unified memory, about 95 GiB available on the project volume | Compatible target for a native API-first trial. No local-model performance inference. Hardware probe required a read-only sandbox exception. |
| Selected Xcode 27.2, macOS SDK 27.2, Apple Swift 6.4.2, Apple Clang 21.0.0, command line tools 27.2 | SDK headers expose LaunchAgent registration, XPC signing requirements, peer user/session IDs and data protection Keychain options. Version checks emitted file-event/cache warnings in the sandbox. No build, registration or signing test ran. |
| Git 2.54.0, GitHub CLI 2.96.0, Homebrew, make, codesign, security, launchctl and plutil available | Local development tools present. No publishing, account or certificate access inferred. |
| System SQLite 3.54.0 reports FTS5 enabled. In-memory cipher version query returned no value. No SQLCipher CLI or matching Homebrew keg found. | System SQLite is unsuitable as proof of encryption. Test the **linked** SQLCipher build with FTS5. A global CLI install is unnecessary. |
| arm64 Node 22.22.0, npm 10.9.4. Rust, Cargo, rustup and cargo-tauri absent from PATH. pnpm points into a managed app runtime. | The [Tauri prerequisites](https://v2.tauri.app/start/prerequisites/) are incomplete. Do not depend on app-bundled tools for builds. |
| arm64 Python 3.14.3 with SQLite 3.53.0, Homebrew 3.11.15 also present. Bare pip3 points to command line tools Python 3.9.6. | If Python returns, pin an isolated interpreter and use its module-bound pip. No PyInstaller, sqlcipher3, pysqlcipher3, boto3, openai, sqlite_vec or pytest visible to the default interpreter. |
| AWS CLI, Goose, Claude CLI, cmake, ninja, pkg-config and uv absent from PATH. A Codex binary is bundled with the desktop environment. | None required for the native offline test. CLI presence says nothing about SDK integration, provider access or credentials. |

**Not tested** — developer team and profile eligibility, deployment floor, clean build, entitlements, caches outside the sandbox, idle resource use, system power transitions, SQLCipher features, backups, API access, regional models, charges and retrieval quality. The SDK headers mark both proposed registration and signing-requirement APIs available from macOS 13. The product minimum remains open until all selected dependencies and the oldest supported target are tested.

## Proposed repository layout

Create directories only as work lands. Start with one Xcode project and a small number of Swift targets. Each path identifies an area of responsibility. Several can share one build target.

```text
apps/Desktop/             SwiftUI, import picker, client, accessibility
apps/Worker/              signed LaunchAgent entry, XPC listener, composition
macOS/                    app project, packaging, entitlements and agent plist
Sources/Contracts/        versioned commands, events, errors, typed IDs
Sources/Core/             jobs, policy, execution, verification, accounting
Sources/Storage/          encrypted store, migrations, Keychain, backup
Sources/Knowledge/        ingestion, search, citation resolution, memory
Sources/Providers/        simulated, OpenAI and Bedrock adapters
Sources/Tools/            declared inputs, constrained effects, receipts
Tests/                    unit, contract, integration and Mac-only suites
evaluations/              synthetic scenarios, adversarial fixtures, rubrics
docs/                     research, blueprint, decisions, backlog, handoff
```

Desktop imports Contracts only from the shared service code. Core depends on value types and narrow interfaces for time, storage, models and tools. Worker wires implementations. Keep SwiftUI, XPC, SQL and SDK types outside Core. Only the worker owns the live store. Keep runtime data in private application storage outside the checkout. Add ignore rules and a staged-file check before the first build. Store shared build settings and dependency pins in Git, never local signing identities, profiles, generated user state or data.

## Risk register and decision deadlines

| Priority and risk | Accountable lane | Evidence required before advancing |
|---|---|---|
| Critical · wrong peer or unavailable helper keys | Mac + Security | A1 rejects impostors and demonstrates the signed worker's intended access after GUI exit. No unsigned fallback. |
| Critical · plaintext, broken recovery or overbroad lock promise | Data + Security | A2 and A4 verify packaged storage and restore. E2 must pass for restricted mode. Stop at synthetic data on failure. |
| Critical · duplicate publication or paid retry | Runtime + Providers | A3, C1 and D cover both sides of commits and uncertain transmissions. Unknown effects require review. |
| High · renewal depends on a shell, or content leaves the approved region | Providers + UX | Before C2, select account, models, geography, retention, authentication path and limits. Demonstrate graphical renewal. |
| High · retrieval or persistent memory exceeds consent | Knowledge + QA | B1 and E1 prove scope before ranking and invalidation across derived state. No implicit learning. |
| High · two Macs execute the same schedule | Lead | Before migration, demonstrate quiescence, transfer and disabled restore. Stay single-host if the old machine cannot be fenced. |

Independent read-only reviews covered platform and UX, runtime and providers, and security and data. The lead checked the checkout, Mac, primary documentation and SDK headers and integrated the recommendations. These are design reviews. No application acceptance test has passed. See [current handoff](handoff.md) for the next packet.
