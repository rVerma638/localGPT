# localGPT Home as a household assistant

**Product direction and high-level design · 1 January 2027**

Home should take responsibility for the things a family asks it to look after. Each person should feel known. The owner should know what needs a decision, what someone is already handling and what might fall through. Nobody should have to remember to ask Home for an update.

**Keep the Home architecture and demonstrate one household responsibility that spans people, conversations and time.** Show that Home follows through while it continues to help each person privately.

The owner endorsed this direction for [localGPT Home on `ask-your-files`](https://github.com/rVerma638/localGPT/tree/bebc77540f880b6975e1fb7d901a3a6f5e77ef15). The examples describe intended behavior. Implementation remains in the backlog. Existing permissions and release checks stay in place.

## What it should feel like

An adult tells Home, “The kitchen tap is dripping again. Could you look after it? I’m in meetings until three.”

Home asks, “May I tell the owner ‘Kitchen tap dripping again’? I’ll keep your meetings private and check back with you after three.” The member agrees.

The owner has already authorized a local plumbing specialist to check specific maintenance records for repeat repairs and report findings to the owner alone. Home starts that check and stays available for the member’s next question. Without that permission or current access, the owner gets only the agreed report.

The owner gets one decision. “The last repair may still be covered. I found the warranty but the receipt is missing. Shall I prepare a draft for you? Nobody has been contacted.” Home tracks who agreed to find the receipt and when to check back. If the owner does nothing, the issue remains open.

When someone says the repair is done, Home asks the original reporter whether the drip has stopped. “Still dripping” keeps the same request open. A confirmed fix ends the reminders. Under the owner’s maintenance rule, Home records the repair date. The private reason for the member’s availability never enters that history.

**On an ordinary morning** the owner might hear, “One decision today. Nobody has accepted Thursday’s pickup. The kitchen repair is being handled. I’ll check again at four.” The second adult hears only the pickup request they were invited to accept, at their preferred time. A parent’s review of a child’s held question stays in the private parent area. The family gets the benefit of coordination without everyone receiving the same briefing.

## How close are we?

The [Home plan](https://github.com/rVerma638/localGPT/blob/bebc77540f880b6975e1fb7d901a3a6f5e77ef15/docs/backlog.md#localgpt-home) already replaces the old desktop roadmap. The [children’s design](https://github.com/rVerma638/localGPT/blob/bebc77540f880b6975e1fb7d901a3a6f5e77ef15/docs/children.md) uses the butler analogy. The opportunity is to extend that thinking to everyday service for everyone.

| Area | Current position | What still needs design |
|---|---|---|
| People | One owner, admins, members, child rules, private chats and projects with named members | Who takes responsibility for a shared request, who can see each part and what happens when that person is unavailable |
| Personalization | People choose exact facts for chat. Project facts stay in their project. | Learn preferences with permission, apply them only where relevant and explain why Home acted |
| Follow-through | Digests, approved scheduled questions, usage limits, run history and in-app notices | A continuing goal, handoffs, a next check and evidence that the family’s need was met |
| Interaction | Talk, Dictate and spoken replies share the chat path | Short private briefings, interruptions, safe use in a shared room and a clear way to take over |
| Delegation | [Personal connections](https://github.com/rVerma638/localGPT/pull/161) and [MCP and direct adapters](https://github.com/rVerma638/localGPT/pull/163) use simulated services. Model tool use is [proposed](https://github.com/rVerma638/localGPT/issues/167). | Give a specialist a limited assignment, review its result and retain responsibility for the whole job |

This assessment uses the branch and GitHub record. Release checks are still open. The [decision records](https://github.com/rVerma638/localGPT/blob/bebc77540f880b6975e1fb7d901a3a6f5e77ef15/docs/decisions.md) describe the current boundaries, especially ADRs 014–016, 026–029, 033, 035, 045, 048, 051, 053, 057 and 058.

## One Home, personal service for each member

Lead with voice. An adult can ask “What needs my attention?” or say “I’ll take that.” The private screen shows details, evidence and consequential approvals. Three roles can share the existing Home service on the Mac. Start with one application and run specialist work only when needed.

    Owner sets household rules                    Adults set preferences
                │                                            │
                ▼                                            ▼
     Household coordinator ◀── agreed updates ──▶ Personal assistants
                │                                            │
                └────────── do directly or delegate ─────────┘
                                      │
                         Home checks permissions,
                         limits and current state
                                      │
                   Local action · specialist · approved tool
                                      │
                   Evidence back to the assigning assistant

**The household coordinator** answers to the owner. The owner chooses the duties, limits, decision makers and escalation rules, and can pause any shared automation. The coordinator maintains the shared plan and briefs the owner on exceptions and commitments using only information authorized for that purpose.

**Each personal assistant** serves one signed-in member, including the owner. For an adult, it can handle a request privately, ask a specialist for help or involve the household coordinator when shared resources or decisions are needed. The adult can ask “What did you share, and with whom?” Children keep their existing parent-managed experience. New learning, shared work and delegation start with adults only.

**A specialist** gets one question or job with an end point. A plumbing specialist might compare the approved repair entry against warranty terms and return the relevant lines, missing information and a recommendation. It has no general family history, standing access, independent budget or right to hire another helper. A real plumber is an outside party. Contacting one is a separate decision.

People grant authority. Home enforces it and keeps the record. Treat model suggestions, documents and tool results as evidence to check. Reserve capacity for conversation, cancellations and time-sensitive notices so a slow specialist cannot block them. Start with one specialist at a time. Stop its work when the request is cancelled or its deadline passes.

## What Home keeps track of

| Record | Example | Who controls it |
|---|---|---|
| Personal preference | “Give me one short briefing after three.” | The individual. They can review, edit, pause or forget it. |
| Household knowledge | The kitchen tap’s service date and warranty document | The people authorized for that shared space. Sharing one fact leaves the source private unless separately shared. |
| Standing responsibility | Review unresolved repairs on Friday and ask the owner about overdue ones | The owner sets the rule, allowed inputs, audience, timing and limits. Affected members authorize use of their resources. |
| Open request | Get the kitchen tap fixed | A named accountable person, a requesting member, permitted viewers, next step, next check and a condition for closing |
| Assignment and evidence | Check warranty terms against a specific repair entry | The assigning account defines the permitted inputs, recipient, time and cost. It keeps the result and its source. |

A standing responsibility can produce many requests. One request can require several assignments. A scheduled run is one attempt to do some of that work. **The request survives the end of a chat, a completed run and a failed assignment.** Each record and job stays tied to a real account. A handoff requires acceptance and a fresh check of permissions. It never transfers credentials or approvals. Losing access pauses affected work.

For each open request Home can answer “Who is handling this? What happens next? When will you check? How will you know it’s done?” A draft, a sent request, a confirmed appointment and a completed repair are four different facts. If an outside action has an unknown result, Home checks for evidence or asks a person before doing anything further.

### How it learns

Start with explicit preferences. Later, if someone opts in, Home can notice a pattern in that person’s permitted interactions and ask once, “You moved the last three briefings to after school. Should I make that your usual time?” Offer **Just today**, **Remember for me** and **Don’t suggest this again**. A household default needs a separate deliberate choice.

Keep the source, scope, confirmation date and expiry with each preference. Show “Why this?” beside a suggestion. A correction changes future use. Explain any old copies left in chats or exports. A learned preference can shape a briefing. It can never grant access, authorize a purchase or change a child’s rules. Neither preferences nor household routines can change an approved scheduled question. Changed timing, inputs, provider, model or limits require a new approval by the account holder.

Keep operational preferences local when possible. Today, selected personal facts can accompany every eligible chat question. Reusing that entire context for a specialist, a household briefing or a scheduled job would disclose too much. Give each only the information approved for its purpose.

**For a child, the eventual goal is personal help within parent-set rules.** A child might prefer one hint at a time when learning. Home could offer that style in the current conversation and, after a separate review of child memory, let the parent and child see and change the saved preference. A child could ask a parent to take on a household request through a reviewed handoff. The parent would decide whether to start the work. Neither capability is assumed available today.

## Who gets told, and when

| Situation | Proposed behavior |
|---|---|
| Adult asks for private help | Keep the conversation, task and results with that person. Admins retain existing usage and management visibility. |
| A shared repair needs a decision | Show the member the exact update and recipients. Send only the agreed fields. An owner outside a project receives no project data or derived findings. |
| A child’s question needs attention | Follow the existing parent rules, including held questions, limited check-in hints and disclosed read-only access to eligible child chats. Keep these separate from household summaries and specialist work. |
| Two people give conflicting directions | Keep the disputed action on hold. Ask the designated decision maker for the shared resource. Each adult retains control of their own account and data. |
| Nobody responds | Follow the agreed reminder time, then the named backup if authorized. Otherwise show who is needed and keep the work open. Silence grants nothing. |
| The speaker or audience is uncertain | Give a generic prompt to continue privately. Verify the signed-in person before disclosure or approval. Voice alone cannot establish identity. |

Keep one technical owner. Today the owner and all admins count as parents. If the household later wants a technical helper who cannot read child chats, separate that role before granting access. Adult privacy here describes ordinary Home access. Account recovery and control of the host Mac remain trust boundaries.

**Being proactive starts with agreed duties.** Use an explicit report, an authorized event or a due time. Bundle routine updates at each person’s preferred time. Interrupt only under a defined rule with a named recipient. For example, if nobody accepts a pickup by noon, flag it to the designated parent immediately, keep it visibly unassigned and follow the agreed backup plan until acknowledged. The parent must still arrange pickup. Show when a check last succeeded and when Home was unavailable. The Mac can sleep and in-app notices can go unread. Home cannot promise continuous protection or assume somebody saw an alert.

**Control stays outside the model.** Before reading, delegating, sending, acting or showing results, Home checks current identity, membership, consent, destination, explicitly chosen provider and model, limits and expiry. There is no silent fallback. Count all specialist work against the assigning account and job limits. Revocation stops further use, including late results. Information already sent cannot be recalled. Owner approval for an expense cannot authorize use of another adult’s account. Contact, booking, payment and physical device control each require their own permitted action.

## How to get there

1. **Prove follow-through in Home Stage.** Use a fictional household, simulated speech and a scripted local specialist. Start with one repair request, a handoff, a timed follow-up and confirmation. No external account, live model, payment or device control is needed.
2. **Make it personal and repeatable.** Add the preference conversation, individual briefings and one recurring duty. Show one adult’s approved preference taking effect the next day, leaving another adult’s briefing unchanged. Correct it and show the change. For a pickup, keep the handoff unconfirmed until the other adult accepts.
3. **Delegate real work gradually.** Start with read-only evidence and drafts. Add one reviewed connector for an eligible adult on the Mac. Treat external actions as separate expansions with exact previews, personal consent and verifiable receipts. Keep child, scheduled and remote tool use excluded under the current [tool proposal](https://github.com/rVerma638/localGPT/issues/167).

### What to keep and where to change course

- **Keep the split in personal connections.** The owner makes a service available. Each adult connects their own account. Delegating a job must preserve both decisions. Carry forward the checks on [account isolation](https://github.com/rVerma638/localGPT/issues/37), [task recovery](https://github.com/rVerma638/localGPT/issues/53), [device revocation](https://github.com/rVerma638/localGPT/issues/144), [Stage onboarding](https://github.com/rVerma638/localGPT/issues/148) and [connector isolation](https://github.com/rVerma638/localGPT/issues/155).
- **Give requests a life outside chat.** The proposed [tool picker](https://github.com/rVerma638/localGPT/issues/167) and [approval screen](https://github.com/rVerma638/localGPT/issues/168) cover a single question. Keep that boundary. Let Home track what is outstanding, ask for the next decision and verify the outcome independently of the chat. Never carry one turn’s tool access into background work.
- **Let household needs decide which specialists to add.** A simple reminder needs a timer. Checking conflicting warranty documents may justify a specialist. Defer a general [plugin format](https://github.com/rVerma638/localGPT/issues/170) until repeated tasks show what would be useful to package.

### How to demonstrate success

An adult reports the drip once. The owner sees one useful decision without the adult’s private context. A second person gets help while the specialist is busy. Close the browser, restart Home and let the check-in come due. In a private voice session, Home picks up the same request with one follow-up. Interrupt it and resume privately. Decline the proposed fix and it stays open. Confirm the fix and the reminders stop.

Repeat with the owner outside the repair project, then with access withdrawn midway. In both cases the owner gets only the independently shared report. Keep any late specialist answer hidden. An uninvolved account sees no title, count or notification. A shared room hears no private details. No contractor is contacted. Simulated speech leaves [real microphone](https://github.com/rVerma638/localGPT/issues/147) and [phone checks](https://github.com/rVerma638/localGPT/issues/171) open.

Measure how often people have to chase Home, how often it interrupts unnecessarily, how many handoffs go unacknowledged and how many requests close with evidence. Any unauthorized disclosure or duplicate action fails the demonstration.

The [backlog](backlog.md#household-assistant) starts with the owner as the default decision maker for shared work, explicit agreement for each new kind of sharing, and routine updates bundled unless the family has chosen otherwise. These are working defaults for the first demonstration.

## Far future · Learning through model weights

Home could eventually learn **how to help** by training additional model weights. For example, an adult might consistently prefer to hear the decision first, followed by two options and a short explanation. A future experiment could compare examples in the prompt with a small, private adapter trained to produce that style on unfamiliar tasks.

[LoRA](https://arxiv.org/abs/2106.09685) trains additional weights while keeping the base model fixed. [QLoRA](https://arxiv.org/abs/2305.14314) uses a quantized base to reduce training memory. Both would require access to a compatible model and permission to train it. [Self-hosted inference](https://github.com/rVerma638/localGPT/issues/172) is separate work.

Keep the repair date, current schedule, personal facts and permissions in editable records. Use retrieval for the evidence a person may see at that moment. A learned style can never decide who has access. Models can [memorize training examples](https://arxiv.org/abs/2012.07805), so removing a source record cannot be assumed to remove its influence from weights.

Revisit only when suitable hardware is available and the owner asks to investigate. Begin with synthetic adult examples, isolated and removable adapters, explicit version selection and rollback. Compare with the same base model using approved preferences and retrieval alone. Measure helpfulness on unseen requests, privacy across accounts, response time and memory use. Reject any cross-account disclosure or loss of user control. No training, collection of examples, hardware purchase or child data is part of the current plan.
