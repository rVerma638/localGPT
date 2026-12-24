# Development and independent review

[Agent agreement](../AGENTS.md) · [Backlog](backlog.md) · [Handoff](handoff.md)

## Milestone delivery

Use one owner request per milestone. Define scope, critical checks and ownership briefly in the working session. A packet is a unit of work within that request. No ticket register, separate approval cycle or permanent review file is required. Demonstrate a working path, review material risks, fix and retest. Keep only changes to status and decisions in the handoff. Use the detailed guidance below for larger parallel changes.

## Ownership

The lead chooses the critical path, resolves trade-offs, approves shared interfaces, sequences merges and independently checks the integrated result. Development agents may work concurrently. The product initially runs one worker.

| Lane | Primary scope | Independent check |
|---|---|---|
| Architecture and runtime | Core state machine, jobs, tools, verification | QA challenges replay and uncertain effects |
| Providers | One adapter per packet, synthetic protocol traces | QA checks parity and failure accounting |
| Data and knowledge | Encryption, migrations, scoped retrieval and lineage | Security tests isolation, deletion and restore |
| Mac platform | Worker entry, XPC, signing, registration and lifecycle | Security tests peer identity. QA tests a physical Mac. |
| Desktop and UX | Chat, Activity, Schedules, Settings and accessibility | QA verifies terminal-free recovery |
| Security and privacy | Threat review, permissions, egress and negative tests | A different reviewer checks changes authored by this lane |
| QA and evaluation | Independent oracles, fault injection and regression | Lead reproduces decisive results and resolves discrepancies |

## From packet to merge

1. Inspect the current branch, diff, handoff and applicable decisions. Choose a [backlog ID](backlog.md) with satisfied prerequisites. Agree on versioned interfaces, synthetic examples and negative cases before dispatch.
2. Record each packet's ID, reviewer, owner, base revision, objective, sources, dependencies, exact writable paths, read-only boundaries, allowed commands, acceptance criteria, security limits and required evidence. Track agent ID, known model if surfaced, status, handoff and closure in the working session. Keep private session details out of Git.
3. Dispatch only disjoint writes. Use isolated branches or worktrees for parallel implementation. One writer at a time for contracts, schema versions, migrations, lockfiles, entitlements, shared UI state and policy. Return proposed interface changes to the lead before dependent work continues. Cloud work uses fabricated data and portable tests. Keep signing, Keychain, login, lock and wake tests on the Mac.
4. Collect the diff, commands, observed versus expected results, limitations and open defects. Inspect for scope drift and private data. Integrate in dependency order and rerun affected tests. Pass the integrated revision, source criteria and fixtures to a reviewer who did not author the change. A summary from the author is insufficient.
5. Independent QA attempts to falsify the acceptance criteria. Require separate Security review for trust boundaries, key handling, IPC, storage, permissions, provider transmission, logging, new tools and restore. Reviewers report findings with reproduction, severity, evidence, affected revision and reviewer identity. The owner fixes defects and the reviewer retests the changed revision.
6. Close completed, failed, cancelled or superseded packets. Release agent resources when supported. Record the final revision, files, checks, review provenance, defects, residual risk, decisions and next ready packet. Update the handoff and relevant status before ending. Use GitHub review for shared changes when publishing is authorized.

## Evidence and failures

Label a separate non-author pass **independent agent review** or **independent human review**. Label lead fallback **Orchestrator-simulated**. Use **not run** with a reason for missing evidence. Simulated providers test integration logic only. They cannot prove real service behavior. A fallback does not satisfy an independent gate. Preserve the exact failure and structured fields privately when safe, along with operation, agent ID, active count or stated limit if known and attempted remedy. Avoid guessing causes. Retry once after a material change, otherwise keep the packet pending and advance independent work.

Block integration for disclosure, authority bypass, data loss, duplicate effects, unbounded spending or failed required acceptance criteria. Track lower-impact issues with owner and retest. Evidence should include base commit, OS and hardware where relevant, fixture version, command, expected and observed result, sanitized failure detail and reviewer. Add model, region, usage and estimated cost only when actually measured. Do not commit raw transcripts, personal identifiers or unredacted diagnostics.

## Phase 0 tabletop checks

These walkthroughs exercise the process on paper. No application tests ran.

- **Parallel work.** After C1 contracts freeze, one packet owns OpenAI adapter and fixtures, another Bedrock adapter and fixtures. A new shared usage field returns to the lead. Both resume only after the contract and expected traces agree.
- **Independent review.** A3's author hands off the integrated revision. QA interrupts immediately after commit. Security revokes immediately before commit. The required observations are one recoverable report in the first case and none in the second.
- **Failed dispatch.** If a service explicitly reports a concurrency limit, retain the exact error and packet, close finished work if supported, then retry once after capacity changes. A sequential lead pass is recorded as simulated. Independent acceptance remains outstanding.
