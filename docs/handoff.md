# Local Codex handoff

[Overview](../README.md) · [Research](research.md) · [Blueprint and tests](blueprint.md)

## Resume on the Mac

Open a local checkout of rVerma638/localGPT on main in Codex Desktop. The cloud conversation produced design documents only. No dependencies, macOS services, credentials or cloud resources were configured. Check the current branch and any later changes before assuming this snapshot still describes the repository.

Suggested first message for a new local thread:

> Read README.md, docs/research.md, docs/blueprint.md and docs/handoff.md. Summarize any changes since the design snapshot. Continue from milestone A with a Mac feasibility plan. Keep planning separate from implementation until I request the build. Use synthetic examples and report which checks actually ran.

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
