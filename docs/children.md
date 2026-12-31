# Children's accounts

The rules for children's accounts in localGPT Home, for [#49](https://github.com/rVerma638/localGPT/issues/49). The reasons are in [ADR 040](decisions.md). **No app offers child accounts yet.** Turning them on is the owner's decision, after an independent review.

## The test for everything else

The owner's picture of Home is a butler. When these rules don't settle something, choose what a good one would do:

- He serves the family and **answers to the parents**.
- He helps the children, **within the limits that the parents set**, and makes no choices beyond them.
- He **tells the parents when something needs a look**, and leaves the rest to them.
- He **doesn't talk to outsiders** about the family unless the parents ask him to.

Home can keep the last one only for itself. Questions still go to the AI provider that a parent chose.

## Where to change it

The words, topics, presets and what parents get for a worry are in one file, [children.md](../Sources/HomeServer/children.md). A parent changes a home's own copy on the settings page or in Home's data folder, without code and without a restart. How that works is in [ADR 046](decisions.md). The tables below describe the version that ships.

## Decisions

| Rule | Whose choice |
|---|---|
| Every control is a default that a parent can change, like Screen Time on a laptop. Nothing is locked against parents. | Owner, 26 December 2026 |
| There are controls for hours, messages, internet access while the AI answers, and sensitive topics. | Owner |
| Restricted topics go to a parent, like adult sites in a web filter. The child's question counts more than the answer. The rules are part of the child's profile. | Owner |
| Starting presets by age, asking for more time, pausing now, and alerts to parents about worrying chats. | Owner, from a proposal |
| The profile can hold a birth year. Month and day are optional. | Owner |
| Home is a family app that the parents own. It doesn't judge, accuse or report. A worry about someone at home gives parents only a hint to check in with the child, self-harm always gives an alert, and a helpline is shown only if a parent picks one. | Owner, 27 December 2026 |
| The words and choices are in a text file that parents can change. | Owner, 27 December 2026 |
| Everything else below, including each starting value | Working choice. Easy to change |

A **parent** here means the owner or an admin. They manage a child's account like any member's, and each of them can change every rule.

## Who can do what

| | Child, before a parent sets anything | Child, once a parent allows it | Parent | Other members |
|---|---|---|---|---|
| Sign in, change the password, sign out other browsers | Yes | Yes | Resets it with a link | Own account |
| Read, rename, pin, archive, search and sort own chats into folders | Yes | Yes | Own chats. A child's: see "What parents see" | Own chats |
| Delete own chats | No | Yes | Decides | Own chats |
| Ask a model | No | The models a parent chose, in the allowed time | Chooses them | As today |
| Shared files, projects, files and facts, memory | No | Not built yet | As today | As today |
| Digests, scheduled questions and saved templates | No | Not built yet | As today | As today |
| See or change the rules | Sees those that concern them, without topics or the birthday | The same | Yes | No |
| People, providers, usage of others, activity, backup | No | No | As today | No |

A new address of the server refuses children until someone lists it in `ChildTests`.

## The controls

| Control | Starts as | Built in |
|---|---|---|
| Deleting chats | Not allowed | #49 |
| Models | None. A parent picks each one | #51 |
| Provider | Off for children until a parent has read a note about its terms and confirmed. It is a warning, not a block | #51 |
| Internet | Off. Home gives no model a web search today. Models that search by themselves are refused too | #51 |
| Hours, messages and minutes a day | From the preset for the age | #54 |
| More time, pause now | A child can ask. A parent can pause at any time | #54 |
| Topics | From the preset for the age. Without one, violence and scary news are answered with care, and the others are for a parent | #118 |
| Alerts | On. A parent sees that a chat looks worrying. For a sad child or a worry about someone at home it is only a hint to check in | #118 |
| Helpline | None. A parent picks one or enters another | #118 |
| Emergency number | Shown, 911. A parent can change it or turn it off | #118 |
| How the AI talks | From the preset for the age. Without one, easy words | #118 |

## The birthday

A parent enters it. A year is enough. When the month or day is missing, Home takes the youngest age that is possible. It picks the starting preset. The presets are in the file. When a child reaches the next one, Home suggests it to the parents and changes nothing by itself. The birthday stays in this home's encrypted file and in its backups. It isn't sent to a provider, shown to the child or written to the activity log.

## Questions about restricted topics

1. The server checks each question before it is answered. The child's instructions guide the model as well, but they aren't what stops it.
2. A restricted question isn't answered. The child sees one short, kind line, with no topic and no warning.
3. Parents see the question, its topic and why it was held. They can allow it once, always allow the topic, or keep it restricted.
4. A question that suggests danger or self-harm is not just held. The child gets a kind, general reply that suggests talking to a grown-up they trust, and the parents get an alert. If it seems to be about someone at home, the reply is the same, and the parents only read "You may want to check in with your child", without a reason. A sad child gives the same hint. An AI's guess can be wrong, and Home doesn't judge or report. Self-harm alerts the parents in every case, and that alert never shows the message.
5. Each question costs one more short request to the same provider. If the check fails, nothing is answered.

No filter catches everything. That is one reason why parents can read a child's chats.

## What parents see

Parents can read a child's chats and change nothing in them, and the child's page says so. If an account was an adult's before, the chats from that time stay private. The screens and the exact words are [#56](https://github.com/rVerma638/localGPT/issues/56), and child accounts stay off until they are built. The server's part is in [ADR 045](decisions.md).

## What Home can't change

Providers have their own safety rules and age terms. Home can't switch them off, and a provider could close an account that breaks them.
