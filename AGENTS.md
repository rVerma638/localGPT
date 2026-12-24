# localGPT working agreement

- Start with `git --no-optional-locks status --short --branch`, recent history, README and [handoff](docs/handoff.md). Check the [plan](docs/backlog.md) and relevant [decisions](docs/decisions.md). Preserve user changes. GitHub is the shared record. Identify unpublished work.
- Build fresh here. Personal-AI is reference only. Do not modify it or import its code, user data, tickets or approval process.
- Deliver a usable Mac workflow in each milestone. Start with the smallest end-to-end path. Demonstrate it before expanding infrastructure. If repeated reviews or fixes yield no new working behavior, reassess the approach. Measure success by observable outcomes.
- One milestone request authorizes its ordinary implementation and local verification. Avoid per-ticket approvals and duplicate paperwork. Ask before spending, provisioning, publishing, installing dependencies or changing system settings unless already authorized.
- Keep normal use terminal-free. One owner, explicit provider selection, no silent fallback. Separate model adapters from task execution. Treat model and retrieved content as untrusted. Require current permissions and limits for effects. Never blindly retry an uncertain request.
- Use synthetic fixtures and offline tests. Keep secrets in Keychain and encrypted state outside Git. No credentials, private data, transcripts, backups or signing assets in the checkout, diagnostics or handoffs.
- Follow the [workflow](docs/workflow.md) for disjoint specialist work. The lead owns contracts, integration and verification. Require focused independent review of consequential changes. Record unrun checks honestly.
- Run `swift test`, `bash scripts/build-app.sh` and applicable UI checks. Update the handoff and decisions only when status or trade-offs change.
