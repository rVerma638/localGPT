# Research and decision record

[Overview](../README.md) · [Blueprint](blueprint.md) · [Development plan](handoff.md)

## Product direction from the planning conversation

- Design a general assistant for a personal MacBook Pro M4 with 24 GB unified memory. Use a ChatGPT-style interface with visible task progress and no terminal in routine use.
- Start with one owner and General. Add scoped projects later. A future dedicated Mac Studio should be able to take over execution without changing the client experience.
- Access models through APIs. Start with OpenAI and AWS Bedrock, including Claude where available. Defer local inference. The name localGPT refers to the host and user-controlled state.
- Support interactive answers, immediate tasks, background work and recurring jobs. Distinguish closing the window from sleep, logout, loss of connectivity and expired credentials.
- Preserve options for planning, verification and multiple workers. Development teams can parallelize earlier than runtime agents.

## Findings from six research tracks

### 1. Codex execution

The [turn loop](https://github.com/openai/codex/blob/9abdaac471c7b6ffee86709c7b7a2aba2e576ca8/codex-rs/core/src/session/turn.rs#L729-L925) handles follow-up work and context pressure. The [tool orchestrator](https://github.com/openai/codex/blob/9abdaac471c7b6ffee86709c7b7a2aba2e576ca8/codex-rs/core/src/tools/orchestrator.rs#L112-L181) separates permissions and execution. The [app server](https://github.com/openai/codex/blob/9abdaac471c7b6ffee86709c7b7a2aba2e576ca8/codex-rs/app-server/README.md) exposes thread, turn and item events. Adopt resumable event delivery and independent permission checks. Verify the requested deliverable separately from the final model message.

### 2. Claude and delegated execution

[Bedrock Converse](https://docs.aws.amazon.com/bedrock/latest/APIReference/API_runtime_Converse.html) exposes model capabilities. The [Claude Agent SDK](https://code.claude.com/docs/en/agent-sdk/overview) adds an [execution loop](https://code.claude.com/docs/en/agent-sdk/agent-loop), tools, hooks and sessions. [Claude Code supports Bedrock](https://code.claude.com/docs/en/amazon-bedrock). A delegated worker may bring its own tools and credentials. Evaluate isolation and cancellation before permitting it to act. Consider the [Codex SDK](https://developers.openai.com/codex/sdk/) for coding jobs on the same terms.

### 3. Reuse versus fork

| Candidate | What to reuse or evaluate | Decision draft |
|---|---|---|
| [Goose](https://github.com/aaif-goose/goose#build-an-app-over-acp) | General agent subprocess over ACP, [Apache 2.0](https://github.com/aaif-goose/goose/blob/main/LICENSE) | First external runtime to compare. Check usage, approvals, recovery and restricted tools. Recheck oi-kit maturity before embedding. |
| [OpenCode](https://github.com/anomalyco/opencode) | Plan and execution permissions, [MIT](https://github.com/anomalyco/opencode/blob/dev/LICENSE) | Reference for specialized workers |
| [Open WebUI](https://github.com/open-webui/open-webui) | Chat and model selection UX | Review [branding and distribution terms](https://github.com/open-webui/open-webui/blob/main/LICENSE) before copying code |
| [LiteLLM](https://github.com/BerriAI/litellm) | Additional provider coverage | Compare after two native adapters work |
| [MCP](https://modelcontextprotocol.io/) | Standard tool connections | Gate tools in the host even when connected via MCP |

Own the task ledger, policy, memory and user experience. Start with a bounded native loop. If ACP passes the same safety and quality tests with lower maintenance cost, reconsider which runtime is primary. No upstream code was copied into this archive.

### 4. Model gateway and economics

Keep [OpenAI continuation items](https://developers.openai.com/api/docs/guides/conversation-state/) and [Bedrock signed reasoning blocks](https://docs.aws.amazon.com/bedrock/latest/APIReference/API_runtime_ReasoningTextBlock.html) in provider-specific state. Transfer only approved facts and completed actions at a verified checkpoint. Preserve native reasoning controls when supported. Never silently route a private request elsewhere.

For planning only, at hypothetical rates of $3 per million input and $15 per million output tokens, 50,000 input plus 8,000 output costs $0.27. Thirty such tasks cost $8.10 before extras. Include repeated context, retries, embeddings, tools and review calls. Check [OpenAI](https://openai.com/api/pricing/) and [AWS](https://aws.amazon.com/bedrock/pricing/) for the chosen model and region. No budget or actual rate has been set.

### 5. Mac service and hosting

A per-user [LaunchAgent](https://developer.apple.com/documentation/servicemanagement/smappservice) can outlive the window. [Apple scheduling behavior](https://developer.apple.com/library/archive/documentation/MacOSX/Conceptual/BPSystemStartup/Chapters/ScheduledJobs.html) makes an application-owned missed-run policy important. For a future Studio, migrate encrypted state, reconnect credentials and explicitly select one active scheduler. Remote clients require authenticated transport and separate device registration.

### 6. Recovery, memory and permissions

A crash between an action and its receipt is the highest-risk retry case. Use durable intent and destination reconciliation. Pause uncertain effects. Limit each grant to a project, input versions, tool, provider, budget and deadline. Treat retrieved instructions as untrusted.

Keep approved personal facts, project decisions, conversation history and execution evidence distinct. Start retrieval with FTS5, exact identifiers and structured queries. Add semantic search only after evaluating retrieval quality and egress. Consider [sqlite-vec](https://github.com/asg017/sqlite-vec) first, then [pgvector](https://github.com/pgvector/pgvector) or [Qdrant](https://github.com/qdrant/qdrant) if deployment needs change. Cloud embeddings expose source text and queries. Local embedding APIs, Ollama or MLX can be evaluated later. No inference or vector benchmarks were performed.

## Evidence limits

This is a synthesis of documentation and source review. License terms, account access, pricing, packaging, behavior under lock and provider compatibility require verification before adoption. The blueprint records proposed controls and test criteria. No production security or reliability claim follows from this research.
