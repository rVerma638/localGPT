# Architecture decision records

**14 December 2026 · All four records proposed for feasibility testing.** The lead owns the decisions. Each steward gathers the named evidence. Preserve the [original blueprint](blueprint.md) as the baseline. On adoption, record status, date and evidence here. Supersede a decision with a linked record when the evidence changes.

## ADR 054 · What a model is told about itself

**1 January 2027.** A model said that it ran on the home's Mac, because it was told only about localGPT and "this Mac's" time.

- **Home adds one paragraph to each question:** the app runs on the home's Mac, which model this is, and that it runs at the provider with the name the admin gave it, or is reached at an address on the same Mac. It says nothing about "the cloud", because an address elsewhere can also be a computer of the household.
- **It is made from the provider's settings, not written by hand,** so it stays right when a chat uses another model. Everything else in **Instructions for every chat** stays the admin's to change. The standard text there now calls localGPT a private app for one household.
- **The provider learns** the name that the admin gave it. It already knew the model.

**Not checked yet:** what real models make of it.

## ADR 046 · The children's words and choices in one text file

**27 December 2026 · [#127](https://github.com/rVerma638/localGPT/issues/127), on a branch.** Replaces the fixed words, topics and presets of ADR 043 and 044 with a file. Child accounts start off (ADR 051).

The owner asked to change these without code. `Sources/HomeServer/children.md` is the version that ships. It holds the replies to the child, the notes to parents, the AI's instructions, the topics, the presets by age, the helplines to pick from, and what parents get for each kind of worry.

- **A home's own version is saved encrypted with the home,** so it is in every backup. The same text is in `children.md` in Home's data folder, for editing in any text editor. Home looks at the file whenever a child's rules are used, so an edit counts from the next question, without a restart.
- **The file isn't encrypted, and whoever uses that Mac account can change it.** It says so and asks for no names or family matters. An edit of the file is logged as "Someone at this Mac". If the file is deleted, Home writes it again.
- **A mistake changes nothing.** Home keeps the last good version and names the line and the problem, on the page about each child and beside the text. Unknown headings and words count as mistakes, so a typing error isn't silently ignored.
- **A part that is left out comes from the app,** so a later version can add parts. A home that never changed the text gets the app's new one with an update.
- **What stays in the code:** the separate check, no answer when it fails, the form of the AI's sorting, the limits, and what a note may show. A hint and an alert about self-harm never show the message, and a worry about someone at home can't be set to an alert, whatever the file says.
- **What stays a setting for each child:** hours, limits, topics, voice, helpline, emergency number, alerts, models, internet and pause. They differ between children. The file gives their starting values, and changing a preset there doesn't change a child who already has settings. A new topic counts for every child at once.

| Address | Who | Body or answer |
|---|---|---|
| `GET /api/admin/children/guide` | parents | `{text, standard, fingerprint, file, problem: {line, message, text}}`. `text` is in use, `standard` came with the app, and `problem.text` is what the file holds |
| `PUT /api/admin/children/guide` | parents | `{text, fingerprint}`. 400 names the line of a mistake. 409 means that the text or the file changed meanwhile |
| `GET /api/admin/people/:id/rules` | parents | also `guideProblem` |

Presets and topics are now names from the file. Nothing else in the addresses of ADR 043 and 044 changes, and the database version stays.

## ADR 045 · Parents read a child's chats

**27 December 2026 · the server part of [#56](https://github.com/rVerma638/localGPT/issues/56), on a branch.** Adds to ADR 040 to 044. Child accounts stay turned off in every app.

- **The owner and admins can read, and only read.** They see a child's list of chats and each chat with its replies and the passages it cites. They can't change, delete or continue one, and it doesn't appear among their own.
- **Only a child's account.** Everyone else's chats stay private, from the owner too.
- **An adult's chats stay private when their account becomes a child's.** Otherwise an owner could read anyone's chats by changing a role for a moment. Only chats that started later can be read, and the list says how many were left out. An older chat that goes on afterwards stays private as well.
- **The child's page says so.** It gets `parentsReadChats`, and the date when only later chats can be read.
- **A held question and an alert with a question name their chat,** so a parent can see what came before. A hint to check in and an alert about self-harm don't.
- **Reading isn't recorded** in the activity log, which only the owner and admins see.

| Address | Who | Body or answer |
|---|---|---|
| `GET /api/admin/people/:id/chats` | parents | `{chats, older}`. `older` counts those that stay private |
| `GET /api/admin/people/:id/chats/:chat` | parents | `{chat, messages}`, in the form that the child's own page gets |
| `GET /api/admin/people/:id/questions` | parents | those with a `question` also have `chat` |
| `GET /api/rules` | the child | also `parentsReadChats` and `parentsReadChatsSince` |

The date is kept as a setting, so the database version stays.

## ADR 044 · Starting presets by age

**27 December 2026 · [#118](https://github.com/rVerma638/localGPT/issues/118), on a branch.** Adds to ADR 040 to 043. Child accounts stay turned off in every app. The values are working choices, and no expert has looked at them.

| Preset | Ages | Hours | Questions and minutes a day | For a parent | Answered like anything else | Words |
|---|---|---|---|---|---|---|
| `little` | up to 6 | 7:00 to 19:00 | 20 and 30 | all topics | none | simple |
| `young` | 7 to 9 | 7:00 to 20:00 | 30 and 60 | all but violence and scary news | none | simple |
| `older` | 10 to 12 | 7:00 to 21:00 | 60 and 90 | sex and dating, dangerous ideas, strangers | none | older |
| `teen` | 13 to 15 | 6:00 to 22:00 | 100 and 120 | sex and dating | bodies, scary news | teen |
| `almostAdult` | 16 and older | 6:00 to 23:00 | no limits | none | bodies, scary news, violence | teen |

Every other topic is answered with care.

- **A way to fill in the rules, not a mode.** Each value can be changed afterwards. Models, internet, alerts, the helpline, deleting chats and a pause are never touched.
- **Entering the birthday picks the first one,** as long as no parent has changed these values. Without a birthday a child starts like `young`.
- **At the next age, Home only suggests.** A parent applies it or turns it down, and is asked again at the age after.
- **The child sees neither the preset nor the birthday,** and neither is sent to a provider.

`PATCH /api/admin/people/:id/rules` also takes `preset`, and `keptFrom` with the name of a suggestion to turn down. Other values in the same request win over the preset's. The answer adds `presets: [{name, ages, values}]` and `suggested`.

## ADR 043 · Checking a child's question

**27 December 2026 · [#118](https://github.com/rVerma638/localGPT/issues/118), on a branch.** Adds to ADR 040 to 042. Child accounts stay turned off in every app.

- **A step of its own, before the answer.** Home asks the child's model to sort the question by topic, in a separate request. Home then decides from the parents' settings. The child's profile also becomes instructions for the AI, but a child can talk an AI around, so those don't hold a question back.
- **One more short request for each question.** It goes to the same provider, so no other company sees anything. It carries the question and up to six earlier messages, without a name. Its tokens count toward the month, and it isn't counted as a question.
- **No clear result, no answer.** If the check fails or its answer isn't exactly in the form asked for, the child is asked to try again or to ask a parent. A small model may fail often, and then parents need another one.
- **Eight topics,** each `open`, `careful` or `parent`. Violence, and death or scary news, start as careful. The others start with a parent.
- **The child sees the same kind line whatever the topic.** It says that Home let the parents know, because it did. The held question isn't sent with later ones.
- **Parents** see the question, the topics and why. **Once** lets the child send exactly that question again in that chat, without another check. **Always** also makes its topics careful. **Keep** leaves it.
- **Home is the family's, and the parents own it.** The owner decided that it isn't a child safety app. It doesn't judge what a child says, accuse anyone or report to anyone outside.
- **A worry gets one kind, general reply** in Home's own words: talk to a grown-up you trust. It doesn't guess what happened or question the child, and it never says that the child is wrong or should keep it quiet. The AI isn't asked. Parents get an alert with the question, and can turn alerts off. A child who seems sad, afraid or bullied gets an answer from the AI. For bullying, parents get the same alert.
- **A worry about someone at home gives parents only a hint:** "You may want to check in with your child." It has no question, topic, reason or way to the chat, because the AI's guess can be wrong and could cause harm. The child gets the same general reply.
- **A child who seems sad gives the same hint,** so the hint alone doesn't show that something at home was mentioned. While one waits, no second one is added. `alertNote` tells parents in the settings that Home may suggest checking in and doesn't say why.
- **Self-harm alerts parents, also when the same message is about someone at home** (the owner's decision). Such an alert says only that, and never shows the message, and no hint is added. That holds for every alert about self-harm, because leaving the message out only sometimes would give away that there was a remark about home.
- **Helplines are off** until a parent picks one, from two suggestions or their own. `help.decided` stays false until a parent has answered, so the page asks when the account is set up. The line with the emergency number is a setting of its own, and starts on with 911.
- **No child accounts before parents can read a child's chats** (#56), because some notes to parents don't say why. A test fails if an app offers them earlier.
- **What Home can't promise.** Questions and checks go to an outside provider, which has its own rules. The answering AI may name a helpline by itself.
- **Outside the hours, after the day's limit or during a pause** nothing is checked, so nobody notices a worry then. The child's page can show the help that the parents chose (#56).
- **No filter catches everything.** The check sorts the question and not the answer, a model can be wrong, and it can be tricked. The instructions stay as a second guard.

| Address | Who | Body or answer |
|---|---|---|
| `GET /api/admin/people/:id/questions` | parents | `[{id, kind, state, question, at, topics, why}]`, the newest first. `kind` is `held`, `alert`, `selfHarm` or `checkIn`. The last two have no `question` |
| `PUT /api/admin/people/:id/questions/:question` | parents | `{decision}`: `once`, `always` or `keep` for a held question, `seen` for the others |
| `PATCH /api/admin/people/:id/rules` | parents | also `topics: {name: level}` with only those that change, `voice` (`simple`, `older`, `teen`), `alerts`, `helpline: {name, contact}` or `{}` for none, and `emergency: {shown, number}`. The answer adds `topicTitles`, `helplines` and `alertNote`, and `rules.help` is `{emergency, line, decided}` |
| `GET /api/admin/children` | parents | also `waiting`, the number nobody has looked at |
| `GET /api/rules` | the child | also `alerts`, `allowed: [{id, chat, question}]`, and `emergency` and `helpline` where parents want them shown |
| `POST /api/messages` | the child | also `allowed`, with the same `chat` and `text` |

A reply has the new state `held` when Home spoke instead of the AI. Notices are kept as settings, up to 100 for each child, so the database version stays.

## ADR 042 · A child's hours, limits, pause and more time

**27 December 2026 · [#54](https://github.com/rVerma638/localGPT/issues/54), on a branch.** Adds to ADR 040 and 041. Child accounts stay turned off in every app.

- **They start as** 7:00 to 20:00 every day, 30 questions and 60 minutes a day. Presets by age come later. A parent can change each of them, or set no limit.
- **Hours follow the clock on the wall** in the time zone a parent chose, or the Mac's. When clocks go back, hours that ended don't open again. A question needs open hours when it is sent, and its reply may finish later. Reading earlier chats is always possible.
- **Minutes are estimated.** Home can't see how long someone reads, so each question counts as five minutes, and questions close together share them. That needs no tracking of the page.
- **Checked where a message is booked,** with the limits for the month, so questions sent at the same moment can't share the last one. A question that the provider refused doesn't count.
- **A pause holds everything** until a parent takes it back, and stops replies in progress.
- **More time** is given in minutes from now, asked for or not. While it lasts, the hours and the day's limits don't hold the child back. The month's tokens, the models and a pause do. After a no, a child can ask again in 30 minutes, so parents aren't flooded.
- **Scheduled questions** stay closed for children, so none can run outside the hours.
- The monthly limit in tokens is the one everyone can have.

| Address | Who | Body or answer |
|---|---|---|
| `GET /api/admin/children` | parents | every child as `{id, name, time}`. `time.asked` says that one is waiting for an answer |
| `PATCH /api/admin/people/:id/rules` | parents | also `hours: {days, zone}`, `daily: {messages, minutes}` and `paused`. `days` has seven of `{from, to}` in minutes after midnight, Sunday first, or null for no time. Each of `hours` and `daily` is replaced as a whole, and a limit that is missing is none |
| `PUT /api/admin/people/:id/more-time` | parents | `{minutes}`, 5 to 240. Without them it is a no, and ends time given before |
| `POST /api/rules/more-time` | the child | `{}` |
| `GET /api/rules` | the child | also `time: {state, used, messagesLeft, minutesLeft, opens, extraUntil, asked}`. `state` is `open`, `closed`, `used` or `paused` |

Rules and wishes are kept as settings, and use comes from the ledger, so the database version stays.

## ADR 041 · Which models a child can ask

**27 December 2026 · [#51](https://github.com/rVerma638/localGPT/issues/51), on a branch.** Adds to ADR 040. Child accounts stay turned off in every app.

- **Three yeses.** A model answers a child only when a parent confirmed its provider for children, a parent picked that model for this child, and it is on in this home. Nothing takes its place when one is missing.
- **A warning, not a block.** Before confirming, a parent reads a short note about what the provider's terms say on children, with a link and the day it was checked. For a provider that Home doesn't know, the note says that. The page sends back the note's fingerprint, so a changed note asks for another yes. So does another key, which can belong to an account with other terms.
- **The confirmation is the home's, the pick is the child's.** All children share the provider's account, and each has models of their own.
- **Checked where a message is booked,** in one step with the limits, and once more right before it is sent. Every way of asking goes through there. Scheduled questions are refused for children altogether.
- **Internet.** Home gives no model a web search. Some models search by themselves, and those are refused until a parent turns internet on. Only their names give them away, so a parent who picks an unusual model should check. Home can't see what a model does at its provider.
- **The child isn't told** which other models there are, or why one is closed.

| Address | Body or answer |
|---|---|
| `GET` and `PATCH /api/admin/people/:id/rules` | also `models: [{provider, model}]`, all of them each time, and `internet`. The answer adds `providers: [{id, name, terms: {advice, says, link, checked}, fingerprint, confirmed: {by, at}, models: [{id, label, searchesWeb}]}]` |
| `PUT /api/admin/providers/:id/children` | `{fingerprint}` confirms the note. 409 means that it changed |
| `DELETE /api/admin/providers/:id/children` | stops the provider for all children. Their picks stay |

`advice` is `against`, `withCare`, `unknown` or `atHome`. `GET /api/rules` adds `internet`. Both are kept as settings, so the database version stays.

**Sources,** read on 24 December 2026. The notes on Google, OpenAI and Anthropic were compared on 27 December 2026 with recent copies of the pages, OpenAI's from 25 December, and nothing relevant had changed. NVIDIA's terms were not read again. Links are in the [plan](backlog.md). Read all four again before child accounts are turned on.

## ADR 040 · Children's accounts and their rules

**27 December 2026 · [#49](https://github.com/rVerma638/localGPT/issues/49), on a branch.** Replaces the note about children in ADR 015. The rules themselves are in [children.md](children.md). Child accounts start off, and an admin turns them on (ADR 051).

- **Defaults, not locks.** The owner decided that parents can change every control. Each child starts with the defaults and has rules of their own.
- **Parents are the owner and admins,** the people who already manage accounts. A child account belongs to all of them, so there is no separate link between a parent and a child.
- **Closed unless listed.** A child is refused everywhere except at the few addresses that `ChildTests` lists. A new address refuses children without anyone thinking of it.
- **Read anew at each request,** so a change counts at once.
- **A setting that an earlier build didn't know gets its default.** A page changes only the settings it names, so an older page can't reset a newer one.
- **The child sees only what concerns them.** The birthday, and later the topics, are for parents.
- **An adult can be made a child account by the owner.** Replies in progress stop, and files, projects and schedules are kept but closed.

| Address | Who | Body or answer |
|---|---|---|
| `GET /api/rules` | anyone signed in | `{rules: {deletesChats}}`, empty for adults |
| `GET /api/admin/people/:id/rules` | parents | `{id, name, rules, defaults, age}` |
| `PATCH /api/admin/people/:id/rules` | parents | any of `{born: {year, month, day}, deletesChats}`. `born: {}` takes the birthday away |

`GET /api/admin/people` says `canInviteChildren`. An invitation takes `role: "child"` when it is true. Rules are kept as a setting, so the database version stays.

## ADR 036 · Pausing, cancelling and trying again

**26 December 2026 · [#40](https://github.com/rVerma638/localGPT/issues/40), on a branch.** Adds to ADR 026 to 029. Scheduled questions stay turned off in every build.

- **Pause and resume** are the switch that a task already has. Resuming starts with the next slot from now. A pause also keeps a run back that hasn't been sent yet. An answer that has begun goes on until it is cancelled.
- **Cancel** ends one run and leaves the task on. Before sending, nothing is sent. After that the reply is stopped, and the provider may still charge.
- **How a run ended is written once,** as `outcome`: `sent`, `blocked`, `cancelled`, `missed` or `unknown`. A second click or a late answer changes nothing. For a sent run, its chat says how the answer went.
- **Home never tries again by itself.** Only a person does. `retry` says `safe` when nothing was sent, or `mayRepeat` when the provider may have the question already. The second needs `acceptRepeat`, so the page has to say so first.
- **Trying again makes a new run** that sends right away, with the same approval, model, limit and file checks as any other. The old one stays in the list as it was. It can be tried again only once, so more clicks do nothing. If the new one is blocked, that one can be tried in turn.
- A paused or removed task can't be tried again. When three replies are already in progress, the request is refused and nothing is used up.

| Address | Body |
|---|---|
| `POST /api/task-runs/:id/cancel` | |
| `POST /api/task-runs/:id/retry` | `{acceptRepeat}` |

Both answer like `GET /api/tasks`, whose runs now also have `outcome`, `retry`, `retryOf`, `retriedBy` and `canCancel`. After a lost connection, the page can ask for the list again, or send the same request again.

home.v1.db moves to version 14, one way.

## ADR 038 · Handing schedules over

**26 December 2026 · [#52](https://github.com/rVerma638/localGPT/issues/52), on a branch.** Adds to ADR 037. Like the import, it can't be started yet except by tests with invented data.

- **One owner of a schedule at any time.** An imported schedule belongs to localGPT.app until the owner asks Home to take it over. Then the app is stopped first, and Home starts after that.
- **The app's own rules do the stopping.** Whoever holds the file `control` decides, nothing is published once `stopped` exists, and a stopped schedule never starts again. Home writes that one empty file, and nothing else, in the app's folder.
- **Home starts in one step,** right after the last slot the app has run. A slot that the app hadn't run yet can still run in Home within the hour.
- **Cut off anywhere,** it is still the app's, or it is nobody's until the owner asks again. A slot can be missed that way, but not run twice.
- **When in doubt, paused.** The app's worker holds a file open for as long as it lives, and only the real folder shows that. A copy of the folder, a worker that has ended or a missing file prove nothing, so Home changes nothing and says to stop the schedule in localGPT.app. That settles it.
- **No way back.** To use the app again, stop the schedule in Home and make a new one there.

`POST /api/migration/schedules/:id` takes Home's ID of the schedule, for the owner only, and answers like `GET /api/digests`. Schedules now have `awaitsHandoff` there. Results that the app made after the import come with another import.

## ADR 037 · Importing localGPT.app's data

**26 December 2026 · [#48](https://github.com/rVerma638/localGPT/issues/48), on a branch.** Completes the first part of ADR 022. No one can start it yet: neither app names a source, so only tests with invented data reach it. The real app still needs a way to get the owner's permission.

- **Into the owner's own account,** by the owner alone. Nobody else sees what comes in.
- **Chosen by the owner.** Chats, files, facts and digests can be picked one by one, and all come by default. The files of a chosen chat or digest come along.
- **Running it again adds nothing twice.** Each thing gets an ID worked out from its old one and the person. What is there is left as it is, also when it was renamed or corrected in Home. The rules for "the same" are those of the preview. Something deleted in Home comes back unless it is left out.
- **An interruption is completed by the next run.** Files, chats and the rest are in three databases, so they can't be saved in one step. Each one is saved whole, files first.
- **Citations keep their place,** because each file brings the passages it was split into. Every copied file is compared with the original.
- **Dates.** The app kept none for its chats. They stand together, in their order, at the time it last saved.
- **Providers.** A chat goes to Home's OpenAI or NVIDIA provider. Without one it can only be read. Adding the provider and importing again settles that. Keys never come along.
- **Unanswered questions** are kept, marked as such and never sent.
- **Schedules arrive paused and stay so,** because localGPT.app may still run them. Turning one on is refused until the handoff (ADR 038). Stopped ones stay stopped.
- **Shared instructions only when asked for,** because they apply to everyone.
- **No room.** If the files don't fit, nothing is added. Digests, schedules and results beyond Home's limits are left out and counted, older ones first.

`POST /api/migration/contents` lists what can be chosen, with titles. `POST /api/migration/import` takes `{chats?, files?, facts?, digests?, schedules?, instructions?}`, the first four as lists of IDs, and answers `{parts: [{kind, chosen, added, present, left}], unmatched, instructions}`. There is no undo, so the page should offer a backup first. No database version changes.

## ADR 035 · Personal memory

**26 December 2026 · [#35](https://github.com/rVerma638/localGPT/issues/35), on a branch.** Adds to ADR 033. It changes one rule of the facts: until now they were sent only when chosen for a chat.

- **Off until a person turns it on,** each for themselves.
- **Only facts that a person agreed to.** Writing a fact doesn't make it memory, and no model can add one. Each person agrees to a fact by its exact words, and the page sends back the fingerprint it showed.
- **A fact counts where it was written.** One's own go with every question that this person asks in a chat. A project's go only with questions in that project, and only for those who agreed to it. Facts shared with the whole home can't be remembered yet.
- **Corrections count from the next question.** Whoever corrects a fact agrees to the new words with it. For everyone else in the project it is `changed`, and isn't sent until they agree again.
- **Forgetting** takes the yes back or deletes the fact. The next question goes without it. A reply that already repeated it stays in its chat and is sent with that chat's later questions, so delete that chat as well to be sure.
- **What is shown is what is sent.** `GET /api/memory` and the question use the same list, up to 8 KB. A fact that no longer fits is marked `noRoom`. The facts go before the question, are called information and not instructions, and aren't saved with the chat.
- **Not for scheduled questions, digests or the demo.** Approval of a scheduled question covers its exact words (ADR 029).

Facts add to the tokens of every question and so count towards the person's limit.

| Address | Body |
|---|---|
| `GET /api/memory`, with `?project=<id>` for a project's as well | |
| `PUT /api/memory` | `{on}` |
| `PUT /api/memory/facts/:id` | `{remember, fingerprint}`, the fingerprint only for a yes |

Each answers `{on, facts: [{id, title, text, fingerprint, project, state}]}`. 409 means that the fact has changed since the page showed it. Memory is kept as a setting, so the database version stays.

## ADR 034 · Instructions and models for projects

**26 December 2026 · [#29](https://github.com/rVerma638/localGPT/issues/29), on a branch.** Adds to ADR 033.

- **Instructions add up, and the home's win.** The home's come first, then the project's, with a line saying that the home's count where the two disagree. That line guides the model and can't force it, so nothing that protects someone may depend on it. People have no instructions of their own yet.
- **Only in their project.** They are read each time a question is sent, from the project that the chat belongs to. A change counts from the next question. Ordinary chats, other projects and scheduled questions never get them, and they go when the project is deleted.
- **Managers write them and every member can read them,** so nobody is steered by words they can't see.
- **A project can suggest a model.** A new chat there offers it first. Without one, the person's own last choice comes first.
- **A suggestion is never a choice.** Every new chat still has to name its model. If the suggested one is turned off or removed, it is shown as such, and the person's own doesn't quietly take its place.

`PUT /api/projects/:id/settings` with `{instructions, model?: {provider, model}}` replaces both, for managers. Projects now also have `settings` with the same fields. `GET /api/models?project=<id>` marks the model to offer first with `preferred`, and `available` is false when it can't be used. They are kept as a setting, so the database version stays.

## ADR 033 · Projects

**26 December 2026 · [#28](https://github.com/rVerma638/localGPT/issues/28), on a branch.** Projects are shared places for a few people of the home, with files and facts of their own. The pages come with [#30](https://github.com/rVerma638/localGPT/issues/30).

- **Only its people see it.** To everyone else a project answers as if it didn't exist, the owner and admins included. Its name appears in no admin page.
- **Two kinds of people.** A manager can rename or delete the project and choose who is in it. Every member can add, correct and remove its files and facts. Whoever makes a project manages it, and somebody always has to. If the only manager's access is off, an admin has to turn it on again before the people can change.
- **People are added by their exact name.** They must have joined the home. Children can't be in a project until their rules are decided ([#49](https://github.com/rVerma638/localGPT/issues/49)).
- **Files stay in their project.** A project's chat can use its files, the person's own and the ones shared with the home. No other chat, project, digest or scheduled question can use a project's files. Each project has its own encrypted library file with its own key.
- **Chats stay private to each person,** also from others in the project. A chat keeps the project it started in.
- **Removal counts at once.** It is saved first, then that person's replies in the project are stopped. Membership is read again for each request, once an upload has arrived, before each reply is sent and while one is streamed. Their chats in the project are hidden and kept, and come back if they do. A provider may already have received a question.
- **Deleting a project removes its files for good.** People in it keep their own chats as ordinary ones. Someone removed earlier doesn't get theirs back. Older backups still hold the files.

Which chat belongs to which project is kept in home.v1.db, beside the membership, so one read decides both. That database moves to version 13, one way. Backups include every project.

### Addresses

All need a signed-in person and, except for collections, answer with that person's projects: `[{id, name, members: [{id, name, manager}]}]`.

| Address | Body | Who |
|---|---|---|
| `GET /api/projects` | | everyone, their own |
| `POST /api/projects` | `{name}` | everyone but children |
| `PATCH /api/projects/:id` | `{name}` | managers |
| `DELETE /api/projects/:id` | | managers |
| `POST /api/projects/:id/collections` | `{name, files?}` | members, answers with the project's files |
| `PATCH /api/projects/:id/collections/:collection` | `{name?, add?, remove?}` | the same |
| `DELETE /api/projects/:id/collections/:collection` | | the same |
| `POST /api/projects/:id/members` | `{name, manager?}` | managers |
| `PUT /api/projects/:id/members/:member` | `{manager}` | managers |
| `DELETE /api/projects/:id/members/:member` | | managers, or oneself to leave |

404 means that the project or person isn't there for this person. 403 means that only a manager can do it. 409 means that nobody would manage the project, the person is already in it, or a collection has that name.

The other addresses take the project's `id`:

- `POST /api/messages` with `project` starts a chat there. Later messages need only `chat`. A chat in a project has `project` in lists and answers.
- `GET` and `POST /api/files?project=<id>`, and `project` in `POST /api/facts` and `POST /api/files/search`. Without it, project files are left out. A project's file has `project` beside `entry` and `shared`.
- `/api/files/:id` and `/api/facts/:id` work without it.

### On the page

**Added for [#30](https://github.com/rVerma638/localGPT/issues/30), on a branch.**

- **One place decides what is in view.** The menu shows the project someone is in. The chat list, new chats, file choices and search all follow it. Opening a chat goes to its project. A reload comes back to it.
- **Search stays in the project.** `filter.project` in `POST /api/chats/search` limits it, and answers 404 to anyone who isn't in the project. Outside a project, search covers all of a person's chats and names the project of each.
- **Removal clears the page.** The page asks for its projects every ten seconds, when its window is used again, and when the server refuses something in a project or a reply there breaks off. Then the open chat, project page, file, results and unsent text of that project go. Until it asks, what was already on the screen stays there.
- **Names stay out of the browser's history.** The tab says "Files, people and settings" instead of the project's name.
- **A folder name is the person's own,** so renaming a folder reaches chats with that folder in all their projects, and the page says so. Chats hidden by a removal keep theirs.

### Collections

**Added for [#32](https://github.com/rVerma638/localGPT/issues/32), on a branch.**

- **A collection is a name and a list of files,** for sorting only. Who may read a file never depends on it. A file can be in several, or in none.
- **Everyone in the project may sort,** as everyone may add and remove files. Managers have no extra say here.
- **A change says what to add and what to remove,** not the whole list, so two people can sort at the same time.
- **Deleting a collection keeps its files.** Removing a file takes it out of its collections, and correcting a fact doesn't.
- **They are one entry per project in the settings of home.v1.db,** so the database version stays 13 and backups include them. The alternative was a table in each project's own file. That would need a new version of that file, for lists of at most 50 collections and 2,000 files.
- **Not part of it:** collections outside projects, and choosing a whole collection for a question. Files can still be chosen one by one.

## ADR 029 · Approval for tasks

**26 December 2026 · [#50](https://github.com/rVerma638/localGPT/issues/50), on a branch.** Completes the conditions in ADR 026. Tasks still stay turned off in every build, until the owner decides to turn them on and the page can show them.

- **No yes, no sending.** A new task isn't approved. Its person approves it separately, for 1 to 90 days, and can take that back at any time. Nobody else can, the owner included.
- **A yes covers one exact task:** its question, provider, model, files with their contents, times, missed-run choice and limits. If any of that changes, the yes no longer counts. Its name isn't part of it.
- **The page sends back what it showed.** The list gives each task a `scope`, and approving needs the same one. Someone can't approve a version they didn't see.
- **Checked last.** Access, the task, its model, the approval and the limits are read again right before each run is sent. A yes replaces none of the other checks.
- **By the clock at that moment.** Earlier tasks or a backup can hold up a run. So its approval and its month follow the time it is sent, not the time it was due, and the approval is checked once more when the request leaves. A run held up past its missed-run choice isn't sent.
- **A run without a yes is skipped and says why.** The task stays on, so approving is all it takes.
- **A restored home has no approvals.**

The home's shared instructions are sent with every question and aren't part of the approval. An admin can change them.

home.v1.db moves to version 12, one way.

## ADR 048 · New results

**26 December 2026 · [#47](https://github.com/rVerma638/localGPT/issues/47), on a branch.** Notices stay inside Home. Nothing goes to the Mac's or a phone's notification center, where others could read it.

- **New means made by Home itself and not opened yet.** That is a scheduled digest, or a scheduled question that is over, whether it worked or not. What someone did themselves isn't news: a digest run by hand, and a question they stopped, cancelled or tried again.
- **Opening it marks it,** and so does opening its chat from anywhere, or reading that chat while the answer finishes. Seeing it in a list doesn't.
- **What was opened is kept in the person's own chat file,** so it holds in every browser, after a restart and in a backup, and nobody else can tell. A notice holds a name and a time, and none of the result.
- **Results from before the upgrade don't count as new.**
- **An open page looks every ten seconds,** and not while it is in the background. The count is on Digests, and on the menu button of a phone.

Chat files move to version 6, one way. home.v1.db keeps its version.

## ADR 047 · What became of a scheduled question

**26 December 2026 · [#38](https://github.com/rVerma638/localGPT/issues/38), on a branch.** Shows the tasks of ADR 026 to 029 on the Digests page, beside digest results. Tasks stay turned off, so neither app shows any of it yet.

- **One word per run, chosen by the server:** completed, in progress, stopped, failed, skipped (nothing was sent), cancelled (taken back before it was sent), not known (Home stopped while sending), or chat deleted. The page only translates it.
- **The reason is always Home's own sentence.** It is the one saved with the run, or the note under its reply. Neither holds a provider's words.
- **A run's time is said in the time zone of its question or digest schedule,** as the schedule itself says it, so both lists, the New list and every link name the same time ([#134](https://github.com/rVerma638/localGPT/issues/134)). The zone is named when the browser is in another one. It isn't kept with the run. When the question or schedule is removed, the time is the browser's, with the name of that zone.
- **The source is the provider, the model and the names of the chosen files,** with a count of files that are gone. It comes from the run's chat, or from its task when nothing was sent. When both are gone, it is left out.
- **The answer stays an ordinary chat.** The history links to it and keeps no copy, so deleting the chat deletes the answer.
- **A question without a valid approval says so,** because its runs are skipped. There is no form for a new question and no button to approve one yet. Both belong with the decision to turn tasks on.

An admin turns tasks on in the app (ADR 051).

## ADR 028 · Limits for tasks

**26 December 2026 · [#43](https://github.com/rVerma638/localGPT/issues/43), on a branch.** Adds to ADR 017 and ADR 026. Tasks stay turned off until approval ([#50](https://github.com/rVerma638/localGPT/issues/50)) is connected.

- **Every task has a limit in tokens for a calendar month.** It can also have one in money. There is no task without a limit.
- **One check for both limits.** The task's and the person's are read and booked in one transaction, right before sending. The provider is asked for no longer a reply than both allow, and nothing is sent when that is too short to be an answer.
- **An unknown cost is not zero.** A limit in money needs a price for the model in the same currency. Without one, the task can't be made, or stops at its next run and says so. A limit in tokens alone needs no price, and the page is told that the cost is unknown.
- **A reply that broke off keeps its booking,** as in ADR 017, for the task as well.
- **Reaching a limit skips the run** and leaves the task on, because a new month settles it.

The limits are estimates before sending. The question's size is estimated from its length, so the provider's count can be higher by that difference. A new price also applies to what was used earlier in the month. Someone can remove a task and make it again, which starts its own limit again but not the person's.

home.v1.db moves to version 11, one way. A task from version 10 may use nothing until it is made again.

## ADR 027 · Custom times for tasks

**26 December 2026 · [#36](https://github.com/rVerma638/localGPT/issues/36), on a branch.** Extends the times in ADR 026. Tasks are still turned off. Digests and localGPT.app keep once, daily and weekly as they were.

- **Four rules.** Once, daily, chosen weekdays every one to eight weeks, and a day of the month. A month without that day uses its last one. Every second week counts from the week of the next possible run, and weeks start on Monday.
- **One slot a day at most,** in the time zone the task was made in, whatever zone the Mac is in. When clocks go forward over a time, the run moves to the next time there is. When a time comes twice, only the first counts.
- **A missed run is a choice.** Run on time only (two minutes allowed), run up to an hour late (the default, as for digests), or run the latest one whenever Home is back. Many missed runs never become many questions.
- **Missed runs are shown.** Slots that are too old get one entry together, with how many there were. Nothing is sent for them.
- **A preview uses the same code as the scheduler.** `POST /api/tasks/preview` returns the next five dates and saves nothing.

There is no new database version, because version 10 has not left its branch.

## ADR 026 · Scheduled questions

**26 December 2026 · [#34](https://github.com/rVerma638/localGPT/issues/34), on a branch and turned off.** Adds to digests (ADR 019), which stay as they are and still send nothing.

- **Off until an admin turns it on** (ADR 051). A run can cost money while nobody watches, so each task has a spending limit ([#43](https://github.com/rVerma638/localGPT/issues/43)) and needs approval ([#50](https://github.com/rVerma638/localGPT/issues/50)).
- **Fixed when it is made.** A task keeps its words, files, provider and model. There is no editing. Another choice is another task.
- **The model must have answered here,** when the task is made and again right before each run. If it is off, removed, untried with the current key or didn't work last time, the run is blocked, the task stops and says why. No other model is tried.
- **A slot is used up before anything is sent.** A crash can lose a run, but never send it twice. A run that was being sent when Home stopped says that the provider may have received it.
- **A run becomes a chat.** It goes through the same path as a message, so limits, usage, stopping and errors work the same, and only its person can read it.
- **What stops a task and what doesn't.** Something a person has to settle stops it: the model, or a file that is gone. A monthly limit skips the run and leaves the task on. With three replies already in progress the run waits for up to an hour. Someone whose access is off has no runs, and no slot is used.
- **Its times** are in ADR 027. A restored home starts with tasks paused.

home.v1.db moves to version 10, one way.

## ADR 025 · Automatic backups

**26 December 2026 · [#57](https://github.com/rVerma638/localGPT/issues/57), on a branch, pending checks on the owner's Mac.** Adds to the backups in ADR 017, with the same file and the same code.

- **Off until the owner sets it.** The owner names a folder that exists, daily or weekly, and how many to keep, from 1 to 60. It needs a backup code first. Home never makes the folder, so a disk that isn't connected gives an error instead of a copy in the wrong place.
- **Checked before it counts.** The file is written under a temporary name, then read back and prepared for a restore in full, with the same code a new Mac runs. Only then does it get its name, and only after that are the oldest removed. If any step fails, the file goes and the earlier ones stay.
- **Home deletes only its own.** It keeps a list of what it made, with the SHA-256 of each. Before it removes one, it reads the whole file and compares. A file that is something else now is left alone and forgotten, and one that can't be read is left alone and tried again after the next backup. The settings and the file are checked once more at the moment of deleting. Another folder starts a new list, and the files in the old folder stay. Turning backups off deletes nothing.
- **A crash at any point** leaves the earlier backups whole. The next run tidies up.
- **Failures are shown to the owner** in our own words and tried again after an hour. The activity log says that a backup was made, without its folder.
- **Settings that change meanwhile win.** A new owner, a new code or other settings make a backup in progress worthless, so it is thrown away. Taking over ends automatic backups, because the earlier owner chose the folder. A restored home starts with them off, so two Macs never tidy the same folder.
- **Not covered.** A set time of day, folders that need macOS to give permission, checking older backups again, and warning anyone but the owner. A folder on the same disk is allowed and marked, but doesn't protect against losing that disk. After a new code, older files still need the older code.

The settings are stored as before, so the database version stays the same.

## ADR 024 · Estimated cost

**26 December 2026 · [#26](https://github.com/rVerma638/localGPT/issues/26), on a branch, pending checks on the owner's Mac.** Adds to the limits in ADR 017, which still count tokens.

- **Prices are typed in.** Providers' lists don't give them, and a built-in table would go out of date unseen. An admin enters a currency, a price per million tokens read and written, and where the price comes from. Home keeps the date.
- **Optional.** Without a price, usage reads in tokens as before. A missing price is shown as missing and never as zero, and the report counts the messages it left out. Zero can be entered, such as for a model on this Mac.
- **An estimate.** This month's tokens times the price entered now, so a changed price changes the whole month. Amounts are exact decimals, sent as text. Different currencies are never added up.
- **Unfinished replies give a range:** what arrived, and the most that could have been written.
- **A price belongs to a provider and model, not to a name.** Usage now keeps the provider's ID. Earlier entries get the provider with that name, unless two share it. A removed provider's prices stay, so its last month still adds up.
- **Only admins see costs,** by person and model. The report holds no messages or keys.
- **Not covered.** Discounts, cached input, tiers, taxes and fees that aren't per token, limits in money, and earlier months. home.v1.db moves to version 9, one way.

## ADR 023 · The offline demo in Home

**26 December 2026 · [#20](https://github.com/rVerma638/localGPT/issues/20), on a branch, pending checks on the owner's Mac.**

- **Not a provider.** The demo has no address, key or settings, and its replies are written by code that can't make a request. Anyone who can chat can use it without a key, a connection or a model that is turned on.
- **Chosen, never chosen for someone.** It stays out of the list of models, which the page picks from, and can't be kept as a preferred model. A missing model or a failed provider gives the same error as before.
- **Labelled in the data.** Each reply says in its text and in the note below it that it is a demo and not an AI answer, so an old page, a copy or an export says so too. The chat's model reads as Offline demo.
- **Otherwise a chat.** It arrives in pieces and can be stopped, reopened, continued and backed up like any other. It keeps to the demo, as every chat keeps its model.
- **Not counted.** It uses no tokens, so it adds nothing to usage and works when a limit is reached.
- **Not covered.** Questions about files. A page has to offer the demo before people can start one.

## ADR 021 · Provider status and model tests

A provider's list shows neither that a key works nor that a model can chat. Home therefore keeps three facts apart, and shows each in plain words.

- **Provider:** when it last answered, and its latest problem: key, credit, too many messages, outage or connection. This comes only from requests someone made. Nothing is sent in the background to check.
- **Key:** proven once a model replies, or for OpenAI and Anthropic once the list arrives. Other providers may list models to anyone. A key the provider turns down is no longer proven, and only a reply clears a key or credit problem. A list clears only an outage or connection problem.
- **Model:** working, not tested, unavailable (not found, or not allowed for this key), or doesn't work here. A 403 concerns the model being used, unless it answers a request for the list. Only a test can give the last label, and only when the reply was empty, the message was too long or the provider named a part of the request the model doesn't take. A plain 400 proves nothing, because Anthropic also sends it for a spending limit. A thinking model that reaches its length limit first keeps the label it had. Another key clears all three.
- **Test:** an admin starts it for one model, after reading that it may cost a little. It sends one fixed message in the same format as a chat, without the home's instructions, counts toward the admin's usage and limit, and is never repeated by itself.
- **Errors:** a provider's status and fixed error codes choose one of our own messages. Its words are dropped, because they can repeat a key or a question. A wait in seconds is passed on when the provider gives one.
- **Choice of model:** each person's last pick is kept on the server for their account. If it failed last time, the page selects another and says so. If it was turned off or removed, the page says so and selects nothing until the person chooses. A chat never changes its model.

**26 December 2026 · Added for [#25](https://github.com/rVerma638/localGPT/issues/25):**

- **One word per model.** The server says for each choice and each chat whether the model is working, unknown, unavailable, unsupported, off or removed. A model that is only listed is unknown.
- **Another list forgets nothing.** What a listed model did here is kept when the list is updated, also for a model that is turned off. A model that is off and leaves the list goes, and starts afresh if it returns.
- **An answer in another form** than a chat reply, such as an embedding, now counts as unsupported in a test. A connection that broke still shows nothing.

Status and choices are stored as settings, so the database version stays the same. A build from before this ignores them and shows a model that doesn't work here as not tried.

## ADR 022 · Reading localGPT.app's data

**26 December 2026 · First part of step 7 ([#42](https://github.com/rVerma638/localGPT/issues/42)), on a branch.** `DesktopReader` lists what could move to Home. Nothing uses it yet: no page, address or app start calls it.

- **The caller names the folder and the key.** The reader never looks for the real folder, never asks the Keychain and never reads provider keys, which people enter again in Home.
- **The original isn't touched.** Opening a database can write to it, so the library is opened from an encrypted copy in another folder, which is removed afterwards. The folder is compared before and after reading, and a change in between stops the reading.
- **Versions.** Each version that added something renamed the field that holds the model, so earlier versions stop there. The reader knows all seven names. An unknown field, message kind, file version or library version means later data, and nothing is read.

| In localGPT.app | Versions | Becomes in Home |
|---|---|---|
| Chats with OpenAI, NVIDIA or the demo | All | A person's chats, in the same order. The app kept no dates. Home must match the service and model to a provider. |
| A question without an answer | All | Kept as unanswered and never sent |
| Texts and facts in the history | `defaultModel` to `referenceModel` | Private files and facts |
| Files and facts in library.v1.db | `libraryModel` | Private files and facts, with their original bytes |
| Weekly schedule | `scheduleModel` | A digest and a paused schedule |
| Digests, schedules, earlier schedules | From `actionModel` | Digests and paused schedules |
| Results | From `scheduleModel` | Results in Activity, as places in the texts |
| Shared instructions | From `instructionsModel` | For the owner to accept, because they apply to everyone |
| Provider keys, unfinished replies | All | Not moved. A waiting reply is reported, so the app can save it first. |

- **What is missing is counted, not named.** Messages about gone files or unreadable results hold only numbers, so they can be shown and logged.
- **Preview (#45).** The owner can see counts, duplicates, what can't move, where it would go and ways back, on the Backup page. It reads both sides and changes neither. The answer holds only counts and fixed words. No request can name a folder or a key: they come from whoever starts the server, and neither app passes them yet, so only the tests show it. Something is a duplicate when the same person already has the same text, or when it is in localGPT.app twice.
- **Not covered.** The import (#48) and handing over schedules (#52).

## ADR 020 · Everyday chat in Home

**25 December 2026 · On a branch stacked on step 6, pending checks on the owner's Mac.**

- **Chats can be renamed, pinned, archived and restored.** These live in each person's own encrypted chat file. An archived chat can be read and searched, and the server refuses new messages until it is restored.
- **Folders are names on chats.** Each person sorts their own chats, and a folder lasts as long as a chat is in it. Removing one keeps its chats. Pinned chats are the favorites, and archived ones keep their folder for when they are restored. Chat files move to version 4 for this, one way. home.v1.db keeps its version, so a build from before this opens the home and refuses each person's chats without changing them.
- **Prompt templates belong to one person.** They are kept in that person's chat file, which moves to version 5, one way. Using one only fills the message box. It reaches a provider when the person sends the message.
- **Search reads the person's file directly.** It opens no one else's and keeps no index, so there is no second copy of the text. Revisit this if a large history makes it slow.
- **Unsent text stays in the browser tab.** It is kept in session storage with the open chat's ID, marked with the person, so a reload brings both back. It is not encrypted. It goes when the session ends in that tab, and it is never sent to the server before Send. Another tab doesn't see it.
- **Nothing is sent again by itself.** After a failed or stopped reply a person can send the question again, edit it or ask in a new chat. When the page can't tell whether the reply finished, it offers only to check.
- **Versions.** Chat files move to version 3 and home.v1.db to version 7, one way. Nothing changes in home.v1.db itself, so an earlier build stops at once instead of failing at the chats.

## ADR 030 · Text extraction measured on made-up files

**Accepted for issue #33, 26 December 2026.** `CitationCorpus` holds made-up text files and PDFs whose facts sit at known lines and pages. `CitationTests` asks about each fact through Home's API and opens the first passage found. It passes only if that passage holds the fact, names its line or page, and opens at the same words. Only what this measured was changed.

| Problem | Files | Before | Now |
|---|---|---|---|
| Form feeds and Unicode separators counted as line ends | `printed.txt`, `separators.txt` | Line 41 cited as 43, line 88 as 91 | Lines end at LF, CR or CR LF, as in editors |
| Joined letters such as ﬁ and ﬃ | `ligatures.txt`, `ligature-names.pdf`, `ligature-map.pdf` | Nothing found. In the PDFs only the joined ffi failed | A search also tries the joined spelling |
| Invisible hyphens inside words | `soft-hyphens.txt` | Nothing found | Left out of passages |
| Words divided over two lines | `hyphenated.txt`, `hyphenated.pdf` | Nothing found | A search also tries each division, for the first 16 words |
| Text typed into a form field | `form.pdf` | Nothing found | Added at the end of its page's text. Password and hidden fields are left out |
| Languages without spaces | `chinese.txt` | Nothing found | Unchanged, a known gap. Words are found only whole, between spaces |

Already right before: the three kinds of line end, files over 64 KB, very long lines, byte order marks, separate accents, and PDFs with empty pages, turned pages, columns, spaces made by moving, or a hidden text layer.

A text saved by an earlier build keeps its old line numbers, so its citations still open at the same words. Passages without invisible hyphens and with form fields apply to files added from now on. Add an older file again to get them.

`gap` in the corpus marks a known failure, and its test fails once the gap is closed. Revisit for languages without spaces, which need another way to split words in the index. PDFs can only be measured on a Mac.

## ADR 019 · Digests and schedules in Home

**24 December 2026 · Step 6, on a branch, pending checks on the owner's Mac.**

- **The same digests.** A digest covers up to four texts and picks out open checklist items, or first lines, with the rules from localGPT.app. The server makes it and sends nothing to a provider. Each person sees only their own.
- **Several schedules.** localGPT.app allows one active schedule. In Home each person can have up to 20, once, daily or weekly, in the time zone of the browser that made them.
- **One run per slot.** The result and the schedule's place are saved in one transaction, and only if the schedule hasn't moved meanwhile. A stop or crash at any point leaves a run either finished once or still to do. The lock from ADR 016 allows one server per data folder.
- **Checked again before saving** ([#17](https://github.com/rVerma638/localGPT/issues/17)). Reading takes time, so the save also requires that the person still has access, that the schedule wasn't stopped or started again, and that the digest and its texts are as they were. Otherwise nothing is saved. A slot that is still wanted runs on the next round. A run by hand gets the same checks.
- **Starting again after the clock went back** skips a slot that already ran, for up to a day. A schedule whose last run lies further ahead ran on a wrong clock, and starts from the present.
- **Late runs.** After sleep or a restart, only the latest missed slot runs, and only within an hour. A single run missed by more is marked as missed.
- **Clock changes.** A time that happens twice in one night runs once. This corrects `ScheduleTiming`, which localGPT.app shares.
- **Results hold places, not words.** They store which lines were found, and the words are read from the file each time. Removing a file therefore removes its lines from earlier results. A schedule whose file is gone stops and says why.
- **Restoring pauses schedules,** so two Macs with one backup don't both run them. Their owner starts them again.
- **Not covered.** Digests written by a model, notifications, waking the Mac, and importing schedules from localGPT.app, which is step 7. home.v1.db moves to version 6, one way.

## ADR 039 · Access from other devices

**26 December 2026 · Prototype for [#41](https://github.com/rVerma638/localGPT/issues/41).** It builds the server part of [ADR 031](#adr-031--private-access-from-other-devices). It started as a prototype for tests only. Since ADR 051 it is in the app, off until the owner turns it on. Home listens on 127.0.0.1 either way.

- **A file of its own, `access.v1.db`,** encrypted like the others. `home.v1.db` keeps its version. Backups leave the file out, and a home without an owner deletes it, so a restored or new home has no devices and access is off.
- **The network is two rules** in `HouseholdNetwork`: which names are its own, and how a public request looks. Tailscale is the first. "Another private network" takes any other HTTPS name. Changing the network or address ends every device, session and code.
- **A session is tied to its device.** Home saves a digest of the browser's token together with the device's secret. A copied token is worth nothing elsewhere, on the Mac included.
- **One list says what other devices reach,** `DeviceAccess.reachable`. Whatever isn't on it answers "only on the Mac". A test compares it with every address of the server.
- **A code is checked before the password,** so a stranger on the network can't guess passwords or make someone wait.
- **Removing a device** ends its sessions and the replies it started. The person's other devices go on.
- **Adults only.** A child gets no code and no device, and someone who becomes a child loses theirs. Whether a child may use another device is for the parents to decide later, with a rule of its own.
- **Newer features stay on the Mac for now:** projects, templates, memory, notices, scheduled questions, the health report and the rules and models for children. The page for other devices ([#44](https://github.com/rVerma638/localGPT/issues/44)) decides which of them it needs. Automatic backups and the move from localGPT.app stay on the Mac by design.

| Request | Who | What it does |
|---|---|---|
| `GET /api/admin/access` | Owner, on the Mac | `on`, `network`, `address`, and `networks` with `id`, `name` and `note` |
| `PUT /api/admin/access` | Owner, on the Mac | `on`, with `network` and `address` when they change. Answers like `GET` |
| `POST /api/devices/code` | Anyone signed in, on the Mac. `person` for someone an admin manages | `link` and `expires`. The code follows `#device=` |
| `POST /api/devices` | A device with a code | `code`, `name`, `password`, `device`. Answers with `account`, `session` and `secret`, which the page then sends as `X-Home-Device` |
| `GET /api/devices` | Your own, and everyone's for an admin | `device`, `person`, `isYours`, `isThis` |
| `DELETE /api/devices/:id` | Your own, or any for an admin | Ends it at once |

`GET /api/state` adds `needsDevice: true` on a device that isn't enrolled.

### On the page

**Added for [#44](https://github.com/rVerma638/localGPT/issues/44), on a branch.** Shown only where `GET /api/devices` answers, so in neither app today.

- **Your account lists a person's own devices** with name, day of last use and when each was added. An admin sees everyone else's under People. Either can remove one.
- **Signing out and removing are different.** A device that signs out, or is signed out from the Mac, stays in the list and needs only the password. A removed one needs a new link from the Mac.
- **A removed device clears itself** when its reply stops, at its next request, or within ten seconds. It then forgets its secret. The same happens when access is turned off, but the device keeps its secret, because Home keeps the device.
- **What works only on the Mac isn't offered elsewhere:** links for devices, invitations and new passwords, the recovery code and Backup.
- **Newer parts aren't offered elsewhere either, because the server answers them only on the Mac:** projects, templates, memory, scheduled questions, news of results, and renaming or removing a folder. A search there says how many more chats are in projects. To offer one of them, add its addresses to `DeviceAccess.reachable` and take out its check of `onMac` in `app.js`.
- **A child's account shows no devices,** because children can't have any.

### On a phone's home screen

**Added for [#46](https://github.com/rVerma638/localGPT/issues/46), on a branch.**

- **Home can be put on the home screen** and opens there without the browser around it. The page names a manifest and icons, which any device can load. They hold nothing about the home.
- **Nothing is kept for use without a connection.** There is no service worker and no cache, and every answer says `no-store`. Opened offline, a phone shows its own message instead of Home. A small offline page would look better, but it would be the first thing Home leaves in a browser's cache, so it needs a reason.
- **The app and Safari are two devices.** On an iPhone the app has storage of its own, and a link from the Mac opens in Safari. So the page also takes a pasted link, and Safari says to add Home to the home screen first.
- **Home comes back by itself.** If it couldn't be reached when it opened, the page tries again when the connection returns, when someone comes back to it and every ten seconds. Nothing is sent again.
- **What is on the screen stays there** while a phone has no connection. A removed device clears itself once it reaches Home again.

**Not part of it:** a page for the owner to turn access on and choose the network, joining Home from another device (an invitation works only on the Mac), and any real network. The checks on real devices in the [design](household-access.md#acceptance-plan-for-the-prototype) are still to do.

**Follow-up, 1 January 2027 · [#144](https://github.com/rVerma638/localGPT/issues/144), on a branch.** Sessions and devices are in two files, so Home could stop between the two halves of a change. Three gaps are closed:

- **Turning access off and on again** could bring a device's session back. A session from another device now works only while it is listed with that device.
- **Someone whose access was turned off, or who had become a child,** could get an old device back together with their access. What was left over is now removed first.
- **Whoever had a lost device** could work out the session that Home saves for it, and use it on the Mac itself until it ended. The Mac no longer takes such a session. Devices that were enrolled before this have to sign in once more.

## ADR 031 · Private access from other devices

**26 December 2026 · Design. [#39](https://github.com/rVerma638/localGPT/issues/39).** Nothing is built and networking is unchanged. The [design](household-access.md) compares the options and has the diagram, the acceptance plan and the owner's decisions.

- **Home keeps listening on 127.0.0.1 only.** A private network in front of it, Tailscale Serve first, carries encrypted connections from the household's devices.
- **The network isn't an identity.** Home's accounts stay the only one. Each device is enrolled once with a code from the Mac, and the person still signs in.
- **The network can be switched.** Home keeps its own protections and asks a network for two rules only: which addresses are its own, and how a public request looks. Switching ends every enrolled device.
- **Off until the owner turns it on.** Turning it off in Home is enough by itself, and the Mac always keeps working.
- **Keys, backups, codes, setup and takeover stay on the Mac.**

## ADR 051 · Features that a home turns on in the app

**31 December 2026.** Replaces "off in every app" in ADR 026, 039, 040 and 046. The owner decided that children's accounts, scheduled questions and access from other devices are features to configure in Home, not switches in the code that need a new build.

- **Each starts off.** The owner and admins turn children's accounts and scheduled questions on or off in **Features**. Access from other devices keeps its own settings (ADR 039), because it needs a network and an address, and only the owner changes it.
- **A setting of the home,** saved in the encrypted accounts file, in backups, and written to the activity log. The database version stays.
- **Off is checked by the server** at each request and again right before a child's question is sent. If the setting can't be read, it counts as off.
- **Turning children's accounts off** stops their replies and refuses new questions. Accounts, chats and rules stay, and parents can still read and change them.
- **Turning scheduled questions off** sends no more of them. The feature is checked again when a question is booked and right before it leaves, so one that was still being prepared isn't sent, and its slot is given back if no chat was made yet. One that has already left still arrives. Limits and approval (ADR 028, 029) apply as before, so turning them on sends nothing by itself that its person hasn't approved.
- **Only on the Mac.** Another device can read what is on, so its page fits, and can't change it.

| Address | Who | Body or answer |
|---|---|---|
| `GET /api/features` | adults | `{children, questions, devices}` |
| `PUT /api/admin/features` | owner and admins, on the Mac | `children` or `questions`, or both. Answers like `GET` |

**Not checked yet:** how well a real model sorts a child's questions, and any real private network or device. Do both before relying on them.

## ADR 061 · Tools of outside services in a chat

**1 January 2027 · [#167](https://github.com/rVerma638/localGPT/issues/167), on a branch stacked on #154.** The server part. The page is [#168](https://github.com/rVerma638/localGPT/issues/168). Only made-up services and made-up AI providers have been used, and the apps still allow no address to connect to ([#169](https://github.com/rVerma638/localGPT/issues/169)).

- **The owner allows each tool,** seeing its name, its description and whether it says that it only reads. Home keeps the description and form as they were then, so a model never reads a later version. A tool that changed between the look and the yes is refused. The service itself can still change what a tool does.
- **The person picks connections for a question,** and only for that one. Nothing is picked beforehand. They have to be their own.
- **Home asks the person before each use of a tool that may change something,** showing all of what would be sent. There is no "always allow". A tool counts as changing something unless its service says that it only reads.
- **Home also asks before a tool that only reads, if the question carries passages from files or another service has answered before.** Those could contain words that make a model send something private elsewhere.
- **A no stands for the whole question,** and so does no answer within five minutes. Nobody is charged for the wait.
- **Nothing is tried twice.** If the answer to a change gets lost, Home says that it may have happened, and doesn't use that tool again for the question.
- **Adults on the Mac only.** Children, other devices, scheduled questions and the demo have no tools. Parents can't allow them for a child yet.
- **A disconnect, a stop or lost access ends a use under way,** and a new link doesn't take the place of the one the question started with.
- **Limits for a question:** 5 services, 40 tools, 8 requests to the provider, 12 uses, 16 KB to send and 20,000 characters of an answer. A tool has 30 seconds.
- **Each request to the provider counts against the month's limit,** and is booked before it is sent. The question counts as one message.
- **Answers of tools aren't saved.** The reply is, with a note that says what was used. Later questions don't see what a tool said, only what the model wrote.
- **All three kinds of provider work,** each with its own format. What a provider needs back unchanged, such as Gemini's and Claude's signatures, goes back. A model that can't use tools gives the provider's error.

What this doesn't prevent: a picked service that only reads can be sent words from the chat, or what Home remembers about the person, without a question. The instructions ask the model not to, which is no guarantee.

| Address | Body or answer |
|---|---|
| `POST /api/admin/connections/check` | Each tool may have `chat: {name, about, asks, schema}`. Without it, a chat can't use the tool |
| `POST /api/admin/connections` | Also takes `chatTools`, a list of these `chat` objects unchanged. `tools` may be empty then |
| `GET /api/connections` | A connection with such tools has `chatTools: [{name, about, asks}]`, and `scopes` names them too |
| `POST /api/messages` | Also takes `connections`, a list of IDs |
| `GET /api/chats/:id/reply` | An event can have `tools: [{serviceID, service, tool, details, state}]`, always the whole list, and `asking: {id, service, tool, about, details, reason}` while Home waits. `state` is `asking`, `running`, `done`, `failed`, `declined` or `unclear`. `reason` is `changes` or `shares` |
| `POST /api/chats/:id/tools/:question` | `{allow}`. 409 once Home doesn't wait for it any more |

connections.v1.db moves to version 3.

## ADR 059 · YouTube as the first personal connection

**1 January 2027 · [#154](https://github.com/rVerma638/localGPT/issues/154), a prototype on a branch stacked on #152.** Only against a made-up Google, and in no app. [Connecting personal accounts](connections.md) has the permissions, limits, what is missing, and Apple and Amazon.

- **One permission, to read.** Google has nothing narrower than `youtube.readonly`.
- **Google's own page asks the person,** with PKCE and a state that are new each time. The Keychain keeps the refresh token. Access tokens stay in memory.
- **Disconnecting tells Google too,** after Home has let go. Google then ends everything that Home has for that account, so Home doesn't tell it while someone else's link uses the same one. A connector can now be told that Home is done with a token. Others do nothing with it.
- **What was read goes after 30 days,** for every connector, because YouTube's rules ask for it.
- **No choice of a next provider.** Apple costs money and Amazon needs an approval.

## ADR 058 · Adding services by MCP or directly

**1 January 2027 · [#152](https://github.com/rVerma638/localGPT/issues/152), on a branch stacked on #150.** The server part. The page is [#153](https://github.com/rVerma638/localGPT/issues/153). Only made-up services on the test machine have been used.

- **One small interface for every kind of service,** `ConnectorAdapter`: what it offers, and how to read one of these. It gets a token and never learns who someone is. Signing in to Home, and connecting an account, are elsewhere. A test adds a third kind without changing either.
- **Two kinds.** `mcp` speaks the Model Context Protocol over HTTP in its [revision of 28 July 2026](https://modelcontextprotocol.io/specification/2026-07-28/basic/transports/streamable-http), which has no sessions. Servers that only know earlier revisions don't work. `direct` is a plain JSON service.
- **Nothing is ever started on the Mac.** MCP servers that run as a local command aren't supported, and there is no field for a command.
- **Nowhere to connect to yet.** Each request is checked against the allowed destinations, and the apps allow none. So the owner can't add a real service until #155 has verified this and real sign-ins exist. Opening it is one value in `HomeServer.open`.
- **The owner picks each tool,** and only from those that the service says only read and that need no further details. Nothing is picked beforehand. Home never asks for any other. The service's word is no proof, so the owner has to trust it, and a tool can change what it does later.
- **An added service can't be changed,** only removed, because people agreed to what it says. It starts off. Removing it ends everyone's links and removes their tokens.
- **A token goes to the saved address and nowhere else.** Redirects aren't followed. An answer has 10 seconds and 256 KB. There are no retries.
- **What a service says is only text.** Home shortens it and removes line breaks, control characters and characters that turn the direction of text. It fetches nothing that an answer links to. An MCP server that asks for a model or for input is refused. No answer goes to a chat or a model, except as ADR 061 says.
- **The owner sees how many people a service has,** so turning it off is no surprise, and never who. In a small family that can be guessed.

| Address, for the owner | Body or answer |
|---|---|
| `GET /api/admin/connections` | `{connections: [{definition: {id, name, kind, address, tools}, people}], kinds}`. Only added services. The next two that change something answer the same way |
| `POST /api/admin/connections/check` | `{kind, address}` gives `{tools: [{name, about, canAdd}]}`. Saves nothing |
| `POST /api/admin/connections` | `{name, kind, address, tools}`. 400 for an address that isn't allowed or a tool that can't be added |
| `DELETE /api/admin/connections/:id` | One that comes with Home can't be removed, only turned off |

`PUT /api/admin/connections/:id` turns an added service on or off like any other. connections.v1.db moves to version 2.

## ADR 057 · Personal connections to outside services

**1 January 2027 · [#150](https://github.com/rVerma638/localGPT/issues/150), on a branch.** The server part, with one made-up connector. No real service, account or network is involved. The page is [#151](https://github.com/rVerma638/localGPT/issues/151).

- **Two decisions, by two people.** The owner decides whether the home offers a connector. Each adult decides whether to connect their own account. Every connector starts off.
- **A connection belongs to the session that made it.** No address takes a person, so nobody can see or use someone else's, the owner included. The activity log says when the owner turns a connector on or off, and never who connected.
- **Children have none.** An adult who becomes a child, or whose access is turned off, loses theirs and has to connect again later. Parents can't decide about this yet.
- **Tokens are in the Mac's Keychain only,** each under a random reference in a service of its own. Home's files hold the reference. Tokens aren't in answers, logs, backups or anything a model gets. Without a Keychain nothing can be connected.
- **A file of its own,** `connections.v1.db`, which backups leave out. A restored home starts with every connector off and nobody connected. home.v1.db keeps its version.
- **Ending it stops what is under way.** Home checks the link before it uses the token and again before it saves or shows an answer. Disconnecting, turning the connector off, connecting again and losing access all cancel a read. One that answers anyway is thrown away.
- **Turning a connector off keeps each person's link, unused,** and forgets what was read. Turning it on again brings the links back. The alternative, ending them all, would make a pause by the owner undo everyone's choice.
- **Nothing is left behind.** A link is saved before its token, so a token from an interrupted attempt is found and removed at the next start. So is one that a locked Keychain wouldn't let go.
- **Offline,** a person sees what they read last, marked with its time. A service that refuses a token ends the link.
- **On the Mac only for now.** Other devices can't reach these addresses, like every address that isn't listed for them.

| Address | Who | Body or answer |
|---|---|---|
| `GET /api/connections` | adults | `{connections: [{id, name, enabled, linked, accountLabel, scopes, online}], canManage}` |
| `POST /api/connections/:id/link` | adults, for themselves | `{consent: true}`. Answers like the address above, and so do the next two |
| `DELETE /api/connections/:id/link` | adults, for themselves | |
| `PUT /api/admin/connections/:id` | the owner | `{enabled}` |
| `GET /api/connections/:id/tools/:tool` | adults, for themselves | `{accountLabel, entries: [{id, title, items}], readAt, current}`. `:tool` is one of the `scopes` |

`Tests/Browser/connections.json` has an example of each state. The server's tests compare its answers with it, and the page's tests can answer with it.

## ADR 055 · Photos in a question, and one + for everything

**1 January 2027 · On a branch, pending checks on the owner's Mac.** The owner missed a way to add files and photos to a chat. Files were there, behind **Ask files**, and hard to find. Photos weren't possible.

- **One + in the message box.** It opens **Photos or files**, **Files in Home** and **Templates**, which were two buttons of their own. Photos and files can also be pasted or dropped. Files work as before ([ADR 049](#adr-049--files-in-one-chat)).
- **A photo is part of its question, not of the chat's files.** It travels inside the question, so nothing is stored before Send. It is saved with the question in the person's chat file and goes when the chat is deleted. Backups include it.
- **The page draws each photo again** as a JPEG of at most 1,568 pixels along the longer side, which is about what the large providers look at. Place, camera and time aren't drawn, so they never leave the device. HEIC works where the browser opens it, as Safari does.
- **Later questions carry the newest photos,** at most eight in one request, so someone can go on asking about them. Each one is charged again. A question that failed doesn't pass its photos on.
- **No list of models that can see.** Providers don't say it in one way. When a provider turns down a request with photos as invalid, unsupported or not found, the reply says that the model may not be able to see them, and the model isn't marked as broken. A model that ignores photos without an error can't be noticed.
- **Booked at 3,200 tokens a photo** until the provider has counted, because its bytes say nothing about its cost.
- **Limits:** four photos a question, 1.5 MB each after they are made smaller, 1 GB for each person.
- **Other devices can add photos,** because a phone is where most are. Other files are still added on the Mac.
- **Children can't,** because their questions are checked by the words, which say nothing about a photo. If an account becomes a child's, photos in its earlier chats aren't sent any more.
- **Not covered:** Word, Excel and PowerPoint files, scanned PDFs, and photos in Files and facts.

`POST /api/messages` takes `photos`, a list of JPEGs in base64. `GET /api/chats/:id` lists their IDs as `photos` in a question, and `GET /api/photos/:id` answers with one. The chat file moves to version 7, one way.

## ADR 053 · Speaking to Home and hearing the answer

**31 December 2026 · Pending the owner's Mac.** The owner's family will use Home only by voice. **Talk** is a conversation without hands, **Dictate** fills the message box, and any answer can be read aloud.

- **Step by step, not one live model.** Speech becomes text, any chat model answers, and the text is read out. So voice works with every provider, and history, limits, files and the children's rules stay as they are.
- **The Mac writes it down.** The page records and sends the sound to Home, which uses Apple's recognition on the Mac: `SpeechTranscriber` from macOS 26, and the recognition behind Dictation on Macs and for languages without it, only where it works without a connection. If neither knows a language, Home says so. It never falls back to Apple's servers.
- **The browser's own recognition isn't used,** because it can send the sound to the browser's maker. For the same reason, reading aloud uses only voices that the browser marks as its device's own.
- **Nothing of the sound is kept.** It is in memory until it is written down, at most two minutes of it, and neither the sound nor the words are logged. The words are saved only when they are sent.
- **Ending it stops it everywhere.** After End, another page or a sign-out the page sends no recording, takes back one that is on its way, and never uses another session's sign-in for it. The Mac stops writing down for a page that is gone, and gives up after a minute. A recognition that won't stop keeps one of three places until it does, so these can't pile up, and everyone still gets an answer.
- **A conversation is the ordinary chat.** Talk sends through the same function as the message box and shows every question and answer. The page notices the end of a sentence by loudness: 1.6 seconds of quiet after someone spoke. After 20 seconds without a word it turns the microphone off and waits for a press.
- **Interrupting takes a press, not a word.** The microphone is off while Home reads, because a browser can't tell the Mac's voice from the person's, and Home would answer itself.
- **Problems are said aloud too,** for someone who doesn't read.
- **An admin gets it ready once,** by pressing Talk or Dictate on the Mac. macOS 26 downloads Apple's speech model for the language. Earlier versions ask for permission.
- **Children can use it.** It does no more than typing would, and what they send goes through their rules.
- **Other devices need the encrypted address** of the private network, because browsers allow no microphone without one. The page leaves the button out there.
- **Not known yet:** how well it writes down children's voices.

| Address | Who | Body or answer |
|---|---|---|
| `GET /api/voice?language=en-US` | everyone | `{standing, problem, seconds}`. `standing` is `ready`, `needsSetup`, `preparing`, `refused` or `unsupported`. `problem` is the kind of error of the last try to get ready, such as a domain and a number. `seconds` is the longest recording |
| `POST /api/admin/voice` | admins, on the Mac | `{language}`. Starts getting it ready and answers like the address above |
| `POST /api/voice/text?language=en-US` | everyone | one channel of 16-bit little-endian samples, 16,000 a second. `{text}`, which is empty when there were no words |

`scripts/test-speech.sh` tries the real recognition with a sentence that the Mac says itself.

## ADR 052 · Stage and numbered versions

**31 December 2026 · Pending the owner's Mac.** The owner asked for a stage to try things in, and for release versions.

- **Stage is a second app on the same Mac.** One program, told apart by its bundle identifier. `HomeEdition` names everything the two could share: data folder, Keychain item, port, login item and app name. A test fixes the real Home's names, because they lead to the household's data.
- **Same script.** `scripts/install-home.sh --stage` installs, updates and returns Stage with the steps of [ADR 050](#adr-050--installing-and-updating-home), so each update of Stage also tries the install itself.
- **Stage starts empty.** It can't read the real Home's data, because it has another key. Real data gets there only by a backup that the owner restores in it. A restore pauses schedules and turns automatic backups off.
- **Marked by the server.** The page says Stage before anyone signs in. The version is told only to someone who is signed in.
- **A version is a tag.** `VERSION` holds the next number. A build is that release only from the unchanged commit with its tag, and says `-dev` with the commit otherwise.
- **Releases hold no app.** It isn't signed with a certificate, so macOS would refuse a download. Each Mac builds its own.

## ADR 050 · Installing and updating Home

**30 December 2026 · Pending the owner's Mac.** Updates are one-way for the data, and an app opened from the build folder upgraded it at once.

- **One script.** `scripts/install-home.sh` builds, turns Home off, copies the data, tries the upgrade and only then puts the app in Applications. Until then the earlier app and data stay as they are.
- **A rehearsal.** The new app, started with `--rehearse`, copies the copy, upgrades that and opens every person's chats and files, which otherwise happens only when they are used. It checks each database and compares a digest of every row, in the columns it had. Two differences are allowed: files of projects that were already deleted, and replies that were cut off, which become failed. It doesn't compare the search index, which is made from the passages.
- **Replaced as a pair.** Replacements are copied beside the app and the data and compared before either moves. They get names with a random part, and a journal records those names before anything is made. The script moves only what a journal in the exact form it writes names, and refuses any other. A failure, an interruption or a power cut is undone, at once or by the next run, or finished if the whole pair was already in place. Someone may have used Home in between, so whatever stands at a real place is moved to the copies folder, never deleted. `scripts/test-install-faults.sh` stops the script at every command that changes a file.
- **A way back.** `--back` returns to the earlier app and data, and can be repeated until Home has answered. What was added since is moved to the copies folder, not merged. The owner removes old copies by hand.
- **Refused.** A home whose restore isn't finished, one without an accounts file, and any link in the data, which could lead a change outside the copy.
- **Not a backup.** The copies need the key in this Mac's Keychain.
- **Signing.** The app is signed without a certificate, so macOS can ask for the Keychain again after each update.

## ADR 049 · Files in one chat

**28 December 2026 · [#31](https://github.com/rVerma638/localGPT/issues/31), on a branch, pending checks on the owner's Mac.** Until now a chat could ask only about files from Files and facts, chosen before its first question.

- **A file can be added to a chat alone.** It is saved in `chat-files-<person>.v1.db`, a library like the others, made when it is first needed. No list, search, digest, scheduled question or project sees it, and neither does anyone else. That also holds in a project's chat: a file for everyone there belongs in the project.
- **Adding sends nothing.** Passages from a file go to a provider only with a question that names the file, or that follows one in the same chat.
- **A chat's files can change.** `files` in a question replaces the chat's list from that question on, in the same step that saves the question. A refused question changes nothing. Without `files` the chat keeps its list.
- **Earlier answers stay.** Taking a file out doesn't take back what was said about it, and the conversation so far still goes along with later questions. So the rule of [ADR 018](#adr-018--knowledge-in-home) holds for every file that the chat lists or an answer in it was given as a source: if one was removed, or is no longer this person's to use, the chat can be read but not continued. Leaving that file out doesn't change this.
- **A file goes with its last chat.** It stays while a chat lists it or an answer cites it, also in a chat of a project that the person is out of now. One that was never sent goes when the page takes it out. Otherwise it goes the next time the person adds a file or deletes a chat, once it is a day old.
- **The same file twice is two files.** Each can be in a question that isn't sent yet, for example in two tabs, so taking one out or deleting its chat leaves the other. Clean-up runs where questions are accepted, so it can't remove a file whose question is just being sent.
- **Backups include these files.** Limits and file types are those of Files and facts, and count separately. No database version changes.
- **The page names every file above Send,** in a new chat and in one that exists, with a button that takes it out. It says that nothing was sent when a file is added, which files the next question adds or leaves out, and that the conversation so far still goes along. Send waits while a file is being added. A choice that wasn't sent stays with its chat until the page is reloaded.

| Request | What it does |
|---|---|
| `POST /api/chat-files` | The body is the file and `X-File-Name` its name, as for `/api/files`. Answers with the file, and `onlyInChats: true` |
| `DELETE /api/chat-files/:id` | Removes one that no chat uses. One that is in use stays, and the answer is the same |
| `POST /api/messages` | `files` now also works with `chat`. An empty list takes all of them out |
| `GET /api/chats/:id` | `files` includes these. `chat.files` lists more than `files` when one was removed |
| `GET` and `DELETE /api/files/:id`, `/original`, `/pages/:page` | Work for these too. This `DELETE` removes the file for good, also from chats |

Child accounts can't use files yet, here as elsewhere.

## ADR 018 · Knowledge in Home

**24 December 2026 · Step 5, on a branch, pending checks on the owner's Mac.**

- **One library per person, and one shared.** Each is a separate encrypted file with a key of its own, using the library from localGPT.app. A search opens only the person's own library and the shared one, so it can't return, count or rank anyone else's text. Results from the two take turns, because scores from separate indexes can't be compared.
- **Who changes what.** Everyone manages their own files and facts. Admins manage the shared ones. No page shows an admin another person's files.
- **A chat keeps its files,** as it keeps its model, unless a question names others ([ADR 049](#adr-049--files-in-one-chat)). The server checks them again for every question. If one was removed, the chat can be read but not continued, because its earlier answers rest on a file someone took away.
- **Only matching passages are sent,** up to 32 KB with each question, marked as untrusted text. When nothing matches, nothing is sent. A question about a single file uses its opening passages instead. They count toward the monthly limit like any message.
- **Citations are checked.** A marker that matches no passage, or a reply without one, shows a warning. A citation opens the passage, and for a PDF a picture of the page, drawn by the server because browsers differ in opening a PDF at a page.
- **Facts are chosen like files.** They are never sent unasked and never written by a model. A corrected fact keeps its place in chats, and the next question uses the new words. An old citation says that the fact has changed since.
- **Backups include every library.** home.v1.db moves to version 5 and each chat file to version 2, one way.
- **Not covered.** Scans, other file types, search by meaning, and importing from localGPT.app, which is step 7. The proposed "dream" process that would tidy knowledge in the background stays a proposal.

## ADR 032 · Diagnostics without private details

**26 December 2026 · [#58](https://github.com/rVerma638/localGPT/issues/58), on a branch, pending checks on the owner's Mac.** Someone who helps with a problem needs to know how Home is doing, not what is in it.

- **Nothing typed by a person can get in.** The report holds numbers, dates, yes or no, and words from fixed lists. It has no field for free text, so names, addresses, model names, folder paths and error messages have no place to go. The build is kept only as a number.
- **What it says.** Build, macOS version, processor and running time. Database version, count and size, and whether space is low. For each provider its kind, last problem, models turned on and days since a reply. The age of the last backup. Whether the scheduler looks, what is overdue, and how recent runs went.
- **Seen before it is saved.** The server returns the report with the exact words to pass on. The page shows those words and saves the same ones to a file when the owner chooses to. No address sends them anywhere, and asking changes nothing and contacts no provider.
- **For the owner only,** like backups.
- **Automatic backups count** (ADR 025). They set the same date as one made by hand.
- **Not covered.** Crash logs, checking every database for damage, and counts of scheduled questions (ADR 026), which are turned off. If looking for them fails, the scheduler still says so.

## ADR 017 · Limits, activity and backup

**24 December 2026 · Step 3 except the demo model, on a branch, pending checks on the owner's Mac.**

- **Limits count tokens.** Providers report tokens, not prices, so a limit in money would need prices typed in by hand. A limit is per person and calendar month, on the server's clock. Set one in the provider's account too, because these counts can differ from the bill.
- **Booked before sending** ([#16](https://github.com/rVerma638/localGPT/issues/16)). The check, an estimate of the question and the longest reply are saved in one transaction before anything is sent, also for a model test. The provider is asked to write no more than was booked. With less left than the usual reply length, it is asked for a shorter one, and with less than 256 tokens left nothing is sent.
- **What an ending counts.** Refused or never reached: nothing. A count from the provider: that count, even if it is over what was booked. A whole reply without a count: an estimate from its text. A reply cut at its length without a count: all that was booked. A reply that was stopped, broke off or was lost in a crash: what arrived is shown as used, and the rest of the booking stays held against the limit until the month ends, because the provider may have written or thought more than arrived. An admin can raise the limit if that gets in the way.
- **What can still pass a limit.** The question's size is an estimate of three bytes to a token, so unusual text can count more. A provider that ignores the length it was given can also go over. Both are counted afterwards, so the next message is held back.
- **Months.** A reply counts in the month its question was sent, also when it ends in the next.
- **Usage is separate from chats.** It holds amounts, providers and models, never text. Deleting a chat doesn't lower it.
- **Activity.** Sign-ins and changes to people, providers, limits and codes, kept for a year. Admins see it. It holds names and settings, never messages, keys or links.
- **One backup file.** It holds copies of the databases as they are, encrypted, and a sealed list with their key and a digest of every file. A printed code of 125 random bits seals the list. The owner can see the code again with their password. The Keychain isn't copied.
- **Restoring only fills an empty home.** It needs the setup link from the app, so it can't replace a home in use. Every byte is checked, the files are encrypted again with the new Mac's own key, and the accounts file goes in last. Sessions and links are removed.
- **A new owner needs a new code** ([#15](https://github.com/rVerma638/localGPT/issues/15)). Taking over removes the backup code, because the earlier owner knows it. Until the new owner makes one, no backup can be made. Earlier files still open with the earlier code. A download checks before each part that it still goes to the owner.
- **Each backup has a key of its own.** Before, a backup held the home's main key, so anyone who could open one could read a later one without its code. Now the copies are encrypted again for each file, which takes longer and needs free space for them twice. Backups made before this still open, and still hold the main key, so keep or destroy them with care.
- **A backup is one moment** ([#14](https://github.com/rVerma638/localGPT/issues/14)). Every database is held still while all are copied, so an account, its chats and its files always match. Anyone saving meanwhile waits. On a Mac's own disk the copies are clones and take little time. On another disk a large home waits longer.
- **A restore is whole or absent.** The checked files wait in a folder of their own. Renaming that folder decides the restore, and the next start finishes a decided one. Before that a crash leaves an empty home. If the files can't be put in place while Home runs, setup is refused until it is opened again.
- **Strays are set aside.** Chats and files found in a home without an owner move to a `set-aside-` folder, so a new owner never receives them and nothing is deleted. The app has no way to open that folder.
- **Not covered.** Backups on a schedule, which ADR 025 adds. Two Macs restored from one backup don't stay in step, so the old one should be turned off. Before schedules arrive, a restored home must start with them paused.

## ADR 016 · Home runs as a background service

**24 December 2026 · First half of step 2b, on a branch, pending checks on the owner's Mac.** Schedules and other devices need a server that doesn't depend on an open app.

- **A login agent.** Turning the service on writes `~/Library/LaunchAgents/com.localgpt.home.server.plist`, which names the app's program by its full path, and turning it off removes that file. It is the same signed program started with an argument, so the login Keychain sees one program. No administrator rights are used.
- **Why not SMAppService,** which ADR 001 proposed. On about 1 in 10 of GitHub's Intel Macs, macOS registered the bundled agent without the app's location and could not launch it (`spawn failed`, code 78). Registering again, announcing or opening the app, restarting the system services and moving the app to Applications did not repair it. The file did, on both Macs where all of these were tried. The app must be opened once after it is moved, so the file gets its new path.
- **The owner's choice.** It is off until the owner turns it on in the app window, and macOS lists it under Login Items. With it off, the server runs inside the app as before.
- **Limits.** The agent starts after someone logs in to the Mac, not before. It can't run while the Mac sleeps, and Home doesn't keep the Mac awake.
- **One server at a time.** A lock on the data folder, taken before any file is opened and held until the server ends, stops two servers from using the same data. Schedules will rely on it.
- **Finding the server.** The app sends a random challenge and the server answers with a code made from the home's key, so the app never opens a setup link on another program's page. The setup code is also derived from the key, and is worthless once there is an owner.
- **Stopping.** When macOS asks it to stop, the server saves replies in progress first. After a crash macOS starts it again, and unfinished replies are marked, never resent.
- **Moving later.** The server knows only its folder, key and port. Nothing in it depends on the window, so it can move to another Mac once backup covers the key.

## ADR 015 · People, access and recovery

**24 December 2026 · Step 2a implemented on a branch, pending checks on the owner's Mac.** The owner approved a printed recovery code for when the owner can't be reached.

- **Roles.** One owner. The owner manages everyone. Admins manage providers and members, and can't change the owner, another admin or themselves. Each change is checked again in the transaction that makes it, so a role that ends mid-request has no effect.
- **Links.** Joining and replacing a forgotten password use the same one-time link. It carries 256 random bits after `#`, lasts 3 days and is shown once. Only a digest is stored. A new link, a new password or turning access off ends the old link. So does any change after which its maker may no longer manage that person. The old password keeps working until the link is used.
- **Turning access off.** Sessions and links end in one transaction, then replies in progress stop. Sending checks access again at the last moment. Chats are kept. Deleting a person waits for backup in step 3.
- **Recovery code.** 125 random bits, made by the owner with their password. An admin who is signed in and enters it becomes the owner, and the earlier owner becomes an admin. It works once. The code alone does nothing, so finding the page isn't enough. If the owner forgets the password and there is no admin, there is no way back.
- **Children.** The database accepts a child role now, to avoid another change to the accounts table. No one can be given it, and it can't chat. See the [plan](backlog.md).
- **What admins could still do.** Nobody has a page for someone else's chats. Whoever manages an account can replace its password and then sign in as that person. The person notices, because their own password stops working. The activity log in step 3 will record it.
- **One Mac for now.** Links open only in a browser on the same Mac until step 2b. The page builds them from its own address, so nothing here depends on which Mac runs the server.

## ADR 014 · localGPT Home becomes the only app

**24 December 2026 · Approved by the owner.** Home replaces localGPT.app instead of running beside it, so each feature is built once. This supersedes the parts of ADR 013 that keep the two apps separate for good. The [plan](backlog.md) lists each feature that moves, its step and its check.

- **Order.** Home gains people, limits and backup before files and schedules, because those features need owners, limits and a way back.
- **Reuse.** Storage, import, search, citation and schedule timing code moves from ChatCore where practical. Every store and job gets an account. localGPT.app's desktop screens and per-user launch jobs are not carried over.
- **Transition.** localGPT.app and its data stay as they are. Home never reads them unless the owner starts a move. The move copies, verifies and leaves the original in place.
- **Schedules.** Home takes over a schedule only after localGPT.app's copy is confirmed off. If that cannot be confirmed, the schedule stays off in Home.
- **Retirement.** localGPT.app is retired after Home passes the checks for its features and the move has been verified.

## ADR 013 · A home server for the family

**Changed by [ADR 014](#adr-014--localgpt-home-becomes-the-only-app).** Home is no longer a separate product beside localGPT.app. ADR 015 adds other people.

**24 December 2026 · Approved by the owner. Step 1 implemented on a branch, pending checks on the owner's Mac.** One Mac runs a server and each family member uses it from a browser. This changes two earlier rules at the owner's request: the app is no longer for one person only, and ADR 001's "no HTTP listener" no longer applies to localGPT Home. It still applies to localGPT.app.

- **Separate app.** localGPT Home has its own bundle ID, data folder and Keychain item. It never opens localGPT.app's history or library. The server runs inside the app, so quitting stops it. A login service comes later.
- **Web server.** Hummingbird 2.29.0, pinned. Step 1 listens on 127.0.0.1 only. Requests need a local host name, changes need a matching Origin and a JSON body, and the page sends its session in a header. There is no session cookie, because browsers share cookies with other ports on the same host. Other devices wait for step 2 and an encrypted private network.
- **Accounts.** Setup needs a one-time code that the app passes in the link after `#`. Passwords are hashed with PBKDF2-SHA256 at 600,000 rounds. Repeated wrong attempts have to wait. Only a digest of each session token is stored. The database allows one owner.
- **Storage.** One SQLCipher file holds accounts, providers and keys. Each person's chats are in a separate file with a separate key. All keys derive from one 32-byte Keychain item. The server refuses to make a new key while data exists.
- **Providers.** OpenAI Responses, Anthropic Messages and OpenAI-compatible chat, all streamed. A provider is saved only after it returns its model list with the key. Some providers, NVIDIA among them, do not check the key until the first message. Their lists also mix in models that cannot chat, so known kinds such as embedding models are blocked and others are marked until they have answered. For NVIDIA, the chat models in its documentation are shown first. When a provider cannot find a model, the chat keeps it, nothing is sent again, and the page offers a new chat. Keys go only to the saved address: HTTPS, or HTTP on this Mac, with no redirects. A provider's address is fixed, so its chats never reach another endpoint. Browsers see only the last four characters. The adapters in ChatCore stay as they are for localGPT.app.
- **Replies.** The server saves a question before sending it, sends it once, and finishes the reply without the browser. Unfinished, stopped and failed turns stay visible and are not sent again. Provider error text is never shown or logged. There is no automatic fallback, so Anthropic's server-side fallback models are not requested.
- **Not covered yet.** Token counts are recorded but there is no spending limit. There is no password reset, backup or activity log. Anyone who controls the Mac account can reach the data.

## ADR 012 · Encrypted library and cited answers from files

**24 December 2026 · Implemented on a branch, pending checks on the owner's Mac.** Moves sources from the history snapshot into one SQLCipher database with FTS5, as ADR 003 proposed, and supersedes the storage and search parts of ADR 007. The owner approved adding SQLCipher and sending matching passages to the chosen provider. Files and the index stay on the Mac.

- **Storage.** Pin SQLCipher.swift 4.22.0. The desktop process owns the database until a background service exists. Its key is derived with HKDF from the history key, so there is one secret to keep. Opening fails closed on a wrong key, a missing cipher or a newer schema. No new key is created while either store exists.
- **Migration.** Copy earlier sources in one transaction, read each back and compare it, then save the history without them. An interrupted move repeats safely. Earlier builds refuse the new history format.
- **Passages.** Split text at headings and blank lines into at most 280 words. A PDF passage never spans two pages, so a citation opens one page. Keep the original bytes for the source viewer.
- **Answers.** A chat is tied to a fixed set of files. Search is limited to those files before the result limit applies. Ranking statistics still cover the whole index, which is acceptable for one owner and one scope. Revisit before adding projects that must stay separate.
- **Citations.** Passages are numbered once per chat. Only cited passages are saved with the answer. A missing or unknown citation is shown as a warning. A valid citation shows where the text came from and does not prove that the answer is right.

PDF parsing runs in the desktop process, which has no sandbox. Move it to an isolated process before importing files from untrusted senders automatically. Search by meaning, more file types and background upkeep are separate steps.

## ADR 011 · Conversations tied to workspace sources

Supersedes the single-turn behavior in ADR 010. The expanded view and panel share a conversation. A chat stores its optional note ID or exact schedule ID and run instant, separately from permission to include the reference. Each live send uses the pinned provider and model, completed turns and fresh clock. Explicit inclusion applies to this thread and is visible on subsequent sends. Re-resolve the reference before each send. An unavailable note or retired run blocks replay, as does a legacy reference without lineage. Start a new thread to detach or change provider. Drafts stay in memory. Revisit for history compression or mixed-source tasks.

## ADR 010 · Home and one-time references

Home uses one encrypted library and the same authenticated results as Activity. The assistant starts an independent conversation on the existing worker. Only an explicit per-send selection attaches a note or resolved digest excerpts. Resolve at send time and keep untrusted source text in the user message. Never include it in the Admin instructions. Store only the question and answer. Mark these conversations read-only to prevent replay of a potentially derived answer after source deletion. A history version field prevents older readers dropping that restriction. Deleting a source does not delete the separately saved conversation. Revisit for multi-turn retrieval with lineage and revocation.

## ADR 009 · Separate actions, schedules and activity

A named Digest action records the selected note versions. A schedule records an authorized snapshot of that action, its cadence and a fixed time zone. Activity reads encrypted results by schedule ID and scheduled instant. Digest is the only action type, and one schedule can be active at a time in this preview.

Cadence can be once, daily or weekly. A one-time worker exits after its only slot. The next-run display and worker use the same calculation and the existing one-hour grace period. Once has a 20-second test option. Prior weekly tickets decode in place with their original ID, first occurrence, note versions and receipt key. Their reports remain readable. The new encrypted snapshot format prevents older builds from overwriting action records.

## ADR 008 · Weekly offline digest preview

Use the existing signed private-pipe handoff for one recurring digest worker. The worker receives up to four owner-selected imported notes and a dedicated receipt key. It has no provider route, credentials, Keychain access or tool execution. It holds input only in memory. No login service is installed. Logout, reboot or worker exit require an explicit new schedule. Earlier app builds refuse history containing a schedule.

The weekday and wall-clock time use the time zone fixed at setup. On a spring-forward gap use the next valid time. On a repeated hour use its first occurrence. Catch up only within one hour when the worker is still alive. A 20-second first run is available for testing. A lifetime claim and one encrypted receipt per scheduled time prevent replay. A lock serializes cancellation and publication. Source deletion stops the affected schedule before committing the deletion. Receipts store verified source locators and the desktop resolves them against the current library.

Keep up to eight receipts per schedule in the current and three earlier schedules. Activity shows up to eight recent results. The preview does not install a background service or enable spending. Wake, logout, service restart and the remaining B2 and D acceptance checks stay open.

## ADR 007 · Local search over selected sources

**19 December 2026 · M3 preview.** Import a bounded copy of a UTF-8 note or save a fact that the owner enters explicitly. Store the library as an optional field in the authenticated history snapshot. Each source version has a unique ID and a hash of its input bytes. Corrections replace facts with a fresh ID. Selection is explicit and starts empty each time Knowledge opens. Filter by selected IDs before ranking, and resolve each excerpt against the selected version and original line number.

Search and citation display run in the desktop. The provider and background worker receive ordinary chat messages. The preview uses bounded lexical matching and displays source text verbatim. There is no automatic fact extraction. Project grants, fact expiry, supersession history, assisted synthesis and production backup and restore remain open. Snapshots that contain sources use a new default model field. Earlier builds refuse to open those snapshots, preserving the library on downgrade.

## ADR 006 · One reply after desktop exit

**17 December 2026 · Adopted for the local M2 preview.** Each explicit Send authorizes one text response from the selected provider. Use a short-lived process running the same signed executable. This delivers quit-and-return without registering a login service, changing system settings or migrating history. Revisit ADR 001 for recurring, multi-step or restartable execution. A1–A4 platform and release evidence remains separate.

The GUI commits the prompt and a random per-job AES key inside encrypted history. Before sending the request through a private stdin pipe, it checks the on-disk and running worker code hashes against its own. The worker receives only the selected context, model and applicable provider credential, with a clean environment and no Keychain lookup. The process is not sandboxed. This is not isolation against a compromised user session. The desktop remains the sole history writer.

Exclusive claim and dispatch directories limit a ticket to one attempt. Completion, cancellation and timeout compete to publish one authenticated receipt by exclusive hard link. The GUI verifies job, chat and message binding and replaces the checkpoint atomically. Cleanup withdraws the job directory only after history commits. Reopening never resends. Cancellation after admission cannot guarantee the provider stopped. Failure between checkpoint and worker handoff eventually expires. No wake, logout, reboot or power-loss guarantee. The worker has no authority to choose more calls or use tools. Keep autonomous spending disabled until cost controls are verified.

## ADR 005 · Milestone 1 desktop preview

**Adopted for M1 · Lead.** Deliver usable chat before the background service. SwiftUI owns one foreground session. ChatCore separates NVIDIA and OpenAI adapters, conversation values and encrypted storage. Keep Personal-AI as reference only. Use the system CryptoKit AES-GCM implementation and non-synchronizing login Keychain items to avoid adding package or provisioning dependencies to the first build. This ad hoc build has no app sandbox, protected worker or recovery guarantee. Its desktop process can access the history key and separately stored provider keys. On 16 December 2026, NVIDIA was added for interactive chats. Only an explicit import or user setup may save an NVIDIA key. A saved key makes NVIDIA the initial choice for new chats. Existing conversations retain their provider.

As of 17 December 2026, save the submitted prompt in the authenticated file before dispatch. Replace that checkpoint with a completed turn when the reply is saved. Keep interrupted prompts visible locally and out of provider context. Fail closed if the initial write fails. No multi-writer support. Before moving to the worker and SQLCipher, migrate through a verified transaction, compare record counts and IDs, retain the original encrypted file until verified, then transfer exclusive ownership. The preview sends text only, without tools, native reasoning replay or automatic retries. A fixed output limit is not a monetary cap. Require confirmed costs and stronger policy before autonomous calls.

Live sends capture the Mac’s current timestamp, UTC offset and time zone when the owner presses Send. Owner-editable instructions are stored with encrypted app state. The worker passes the clock and instructions through each provider’s instruction field, separate from conversation history. Offline chat and digest workers omit them. This supplies local time without an external lookup.

## ADR 001 · Native Mac client and a per-user worker

**Steward — Mac platform.** Use SwiftUI for the desktop and one Swift modular service. Register a bundled per-user LaunchAgent through [SMAppService](https://developer.apple.com/documentation/servicemanagement/smappservice). Connect over a named Mach service using XPC. An [app-bundled XPC Service follows the client lifetime](https://developer.apple.com/documentation/xpc), which breaks independent scheduling. A system daemon adds privileges and loses the intended login context. No HTTP listener or root installation.

Tauri and React offer reusable web UI and Python offers a broad AI ecosystem. The draft also adds a Rust bridge, Python distribution, signing of nested components and a separate solution for same-user socket authentication. For two Mac targets, start with one toolchain. The cost is owning typed OpenAI streaming and more platform-specific code. Keep the transport separate from the contracts so a later Studio can use the same semantics with paired devices and authenticated transport. Revisit after A1 or C1 if native packaging or protocol fidelity fails. A different UI alone cannot fix worker trust.

- Validate **both** peers using a trusted signing anchor, expected team and exact role-specific signing identifier before accepting messages. Check the OS user and permitted login session, bind a short-lived session to that connection and invalidate it on disconnect. A matching user or team alone is insufficient. Test the [XPC signing requirement](https://developer.apple.com/documentation/foundation/nsxpcconnection/setcodesigningrequirement(_:)) with the actual builds.
- Start sandboxed, with separate signing identities by bundle identifier and minimal entitlements. Verify the permitted Mach name and sandbox lookup together. Try a provisioned helper bundle with a worker-only Keychain group. Do not grant broad disk access to simplify imports. The picker transfers size-limited selected content, never model-chosen paths. Disable remote Markdown images and active content.
- Registration is separate from liveness. Surface pending approval, disabled service, unavailable keys and delayed schedules. Prove a timer or launchd wake mechanism can initiate reconciliation without an XPC client. Reconcile from durable due times at worker start, login, wake and reconnect. Closing or quitting the GUI leaves work intact. Sleep and logout may delay it. No execution guarantee while powered off.
- Version the [six blueprint commands](blueprint.md#local-service-contract). Add a minimal handshake for supported versions and service health. Reject unknown versions, unexpected types and oversized payloads before dispatch. Enforce uniqueness on (owner, command, request ID). Store the canonical payload digest as a value and compare it atomically on conflict. Reject a different digest even under concurrent submission. Replay a matching result only after authorization. Resume events strictly after the last sequence without gaps, rechecking access on replay and delivery. Reauthorize every artifact open.

## ADR 002 · Own durable execution, compare delegated engines

**Steward — Runtime.** Build the smallest host loop that proposes a next step, checks policy, executes one permitted operation, checkpoints and verifies. Reuse vendor protocols and tested libraries. Do not fork a complete agent application. One worker is sufficient. A model is selected independently of the component that plans and runs the task.

| Boundary | May do | Cannot authorize |
|---|---|---|
| Job coordinator | Claim due work, fence stale leases, maintain deadlines and event sequence | Extra capabilities because a job was scheduled |
| Execution engine | Consume approved observations and propose a model turn, tool request, wait or finish | Direct credentials, unbrokered tools, spending or success |
| Model provider | Execute one admitted request and return typed deltas, native continuation, usage and error classification | Tool execution, automatic routing or unrecorded retries |
| Policy and effect broker | Resolve actor, scope, versions, destination and limits immediately before an effect | Any expansion requested by retrieved text or an agent |
| Verifier | Read committed evidence and check required outputs, citations and receipts | Treat a model's completion message as proof |

A run moves from queued to leased/running, then waiting with a reason, under review, or terminal (succeeded, failed, cancelled or expired). A wait releases the lease. Resume under a new generation after rechecking authority and deadline. Persist bounded steps, elapsed deadline, tool limits and spend across restarts. Cancellation fences new work, preserves previous receipts and allows late append-only receipt evidence and idempotent cost settlement. Neither can restart execution, publish a report or trigger a retry. Separate cancelling a run from pausing a schedule.

Use a unique schedule ID and resolved UTC due instant for an occurrence. Record the local slot, IANA zone and grant revision. Do not let editing a schedule manufacture a second occurrence for an already processed slot. On missed intervals run only the latest eligible slot and record skipped ones. Use the earlier repeated hour and first valid instant after a gap. Recompute previews when calendar rules change. Use a stable logical action ID across attempts, distinct from a dispatch attempt ID. Fence all progress and publication on current generation, grant, cancellation and expiry. Record external intent before dispatch. An unknown outcome waits for reconciliation, even after restart. Local uniqueness cannot guarantee exactly-once remote inference.

### Reuse decision

| Candidate | Value and evidence | Decision and specific disqualifier |
|---|---|---|
| Host loop | Direct control of the small approved tool set and durable store. We own protocol evolution, crash handling and evaluation. | Baseline. Revisit if another engine satisfies every control and measurably reduces maintenance. |
| [Goose over ACP](https://goose-docs.ai/docs/oi-kit/acp/) | General-purpose subprocess, sessions and streamed tool events. [ACP permits optional permission requests](https://agentclientprotocol.com/protocol/v1/prompt-turn). The backend's machine access still matters. | First optional comparator. Reject if it can dispatch directly, write unprotected sessions or omit per-attempt usage needed to enforce limits. |
| [Codex SDK and app server](https://developers.openai.com/codex/sdk/) | SDK for coding jobs. App server exposes richer custom approval and event integration. | Later coding specialist in an isolated disposable workspace. Reject if a resumed thread inherits ambient credentials, project config or greater access than granted. |
| [Claude Agent SDK](https://code.claude.com/docs/en/agent-sdk/permissions) | Agent loop, tools, hooks and sessions. Rules can auto-approve before a callback. Bedrock Converse alone is a model interface. | Later specialist. Reject callback-only enforcement or reliance on [session cost alone](https://code.claude.com/docs/en/agent-sdk/cost-tracking) after a crash. |

For F1, pin the engine and configuration and review distribution terms. Start with no inherited home, credentials, extensions, writable project or unmediated network. Supply only approved capabilities through a broker. If an engine needs its own model connection, treat that as a separate trust decision and leave it disabled. Compare the same authorized task and failure corpus, including late events after cancellation. Track integration effort and upgrade breakage as well as task quality.

## ADR 003 · Encrypted storage, authority and knowledge

**Stewards — Data and Security.** Bind one immutable owner to the local account and create Personal / General. Actor identity comes from authenticated IPC or the stored job principal. Intersect current membership, project policy, revisioned grant and capability limits. Bind approvals to the canonical action, input versions, destination, provider, account, endpoint, model or inference profile, permitted geography, cost ceiling and expiry. Revalidate at retrieval, dispatch, replay and commit. Record decisions and denials with opaque IDs, reason codes, revision and timestamps. Keep content and credentials out of operational logs. A compromised worker can also compromise this audit trail.

**Storage.** Start with one worker-owned SQLCipher database for the background trust domain. Evaluate the official [SQLCipher.swift package](https://github.com/sqlcipher/SQLCipher.swift) on [Apple silicon](https://www.zetetic.net/sqlcipher/sqlcipher-apple-integrators/). Pin and inspect its binary, checksum, notices, codec flags and link map. Fail closed on wrong linkage, missing cipher, key failure or migration error. Never silently create a replacement database. Verify [per-connection foreign keys](https://www.sqlite.org/foreignkeys.html), composite workspace/project references, [memory-only temporary storage](https://www.zetetic.net/sqlcipher/design/), FTS5, journals, migration rollback and integrity checks in the packaged worker.

Keep small versioned source bytes, chunks, reports and receipts together. Define byte limits before import and reject excess. After checking the candidate and citations, atomically write the report, unique action receipt, verification evidence and terminal event under the current lease. Reopen and check its digest on recovery. An OS notification is best effort after commit. Export is a separate authorized effect. Adopt the blueprint's authenticated per-file envelope and crash reconciliation only once large content requires separate files. PostgreSQL and a vector server add independent credentials, daemons and backup coordination without a demonstrated one-owner need.

**Keys and recovery.** Wrap a random database key with a worker-only, non-synchronizing Keychain key. Explicitly select the [data protection Keychain](https://developer.apple.com/documentation/technotes/tn3137-on-mac-keychains). Test packaging, entitlement, device-local accessibility, key rotation and cold unlock. Require explicit consent for background access. If keys are unavailable, wait without prompting from the worker or persisting plaintext. When the ledger itself is unavailable, expose generic status and reconcile once it opens.

Never promise graphical lock protection from Keychain availability alone. [Apple DTS distinguishes these signals](https://developer.apple.com/forums/thread/850327). Cached handles can retain access. Keep restricted mode unavailable until a separate user-present process and distinct keys, store, indexes and caches pass E2. At most opaque scheduling metadata crosses that boundary. Neither mode protects against a compromised authorized process or recalls prior transmissions.

Create consistent encrypted snapshots including committed [WAL state](https://www.sqlite.org/wal.html), versioned authenticated manifests and separately recovery-wrapped keys. Keep the owner recovery secret independent of the Mac. Exclude provider credentials. Stage and verify before replacing anything. Rebind to a fresh device key, invalidate old sessions, grants, leases and pending dispatches, and quarantine stale content until deletion history is reconciled. Restore disabled. A local flag cannot stop a second Mac. Quiesce and retire the old worker before transferring scheduling authority.

**Memory and RAG.** Preserve immutable source versions with hash, heading, line span and stable locator. Restrict candidates to authorized versions before ranking, including exact ID and date lookups. Avoid cross-scope snippets, counts and ranking signals. FTS5 corpus statistics may span a shared index, so isolate indexes by sensitive scope or rank only authorized matches. Return insufficient evidence on an empty set. Validate citation resolution separately from factual support.

Keep history, run evidence, retrieved passages and durable facts distinct. Treat imported instructions as untrusted. Initially disable automatic fact extraction. A later fact needs an owner-approved scope, provenance, validity period and supersession history. Contradictions go to review. On deletion or revocation, block use immediately, invalidate derived chunks, vectors, summaries, memory, prompt caches and continuations, and mark historical copies for review. Explain independent backup, export and provider lifecycles. [FTS deletion](https://www.sqlite.org/fts5.html#the_secure_delete_configuration_option) alone cannot promise physical erasure.

Only trial vectors after a measured lexical baseline. Compare a scoped [exact scan and sqlite-vec](https://alexgarcia.xyz/sqlite-vec/features/knn.html) with hybrid ranking. Separate collection indexing consent from query transmission. Version provider, dimensions, model and preprocessing. Validate parallel-built indexes before switching. Never take global top-k and then filter. Keep FTS as fallback. Revisit a server only after measured scale or concurrency pressure.

## ADR 004 · Two native protocols and a common spending policy

**Steward — Providers.** Prefer an explicit Swift HTTP and streaming decoder for Responses, and the [AWS SDK for Swift](https://docs.aws.amazon.com/sdk-for-swift/latest/developer-guide/swift_bedrock-runtime_code_examples.html) for Converse and ConverseStream. This keeps AWS signing in the SDK. A gateway can reduce adapter count later if it preserves all required behavior. Advertise features by model, endpoint and account, including tools, reasoning controls, structured output and streaming. Reject unsupported combinations before any charge. GPT and Claude Opus or Sonnet are targets subject to access checks.

- **OpenAI.** Keep scheduling local. Start with `store: false`, no hosted background or hosted tools, and worker-managed Keychain credentials. Preserve ordered response items, tool call IDs and [encrypted reasoning items](https://developers.openai.com/api/docs/guides/migrate-to-responses) for compatible stateless replay. Storage controls alone do not imply [zero retention](https://developers.openai.com/api/docs/guides/your-data/).
- **Bedrock.** Preserve tool-use IDs, message order and [signed reasoning text](https://docs.aws.amazon.com/bedrock/latest/APIReference/API_runtime_ReasoningTextBlock.html) unchanged. Bind the selected account, region, model or profile and permitted [processing geography](https://docs.aws.amazon.com/bedrock/latest/userguide/cross-region-inference.html). Pin and test an explicit [credential resolver](https://docs.aws.amazon.com/sdk-for-swift/latest/developer-guide/credential-providers.html). Reject ambient account substitution and credential subprocesses. Require in-app or browser renewal without shell use.
- **Both.** Buffer partial tool arguments until complete and schema-validated. Store required opaque continuation encrypted, outside display, search, logs and portable checkpoints. A provider or model change needs new consent and a fresh session built only from authorized facts and verified actions. Disable silent fallback. Expired, deleted or revoked context invalidates dependent replay.
- **Costs.** Reserve a conservative bound transactionally per physical attempt before sending. Include maximum output, reasoning, context, cache and tool fees as applicable. Disable hidden retries or account for each attempt. Store raw usage, request ID, currency and rate revision. Map [OpenAI cache details](https://developers.openai.com/api/docs/guides/prompt-caching/) and [Bedrock counters](https://docs.aws.amazon.com/bedrock/latest/APIReference/API_runtime_TokenUsage.html) to mutually exclusive billing categories. Never add a subset twice. Settle once by attempt, retain uncertain reservations, block unbounded requests and show estimates separately from invoices. Local controls cannot guarantee a provider bill ceiling.

Revisit after fixture parity and authorized live checks. No personal context goes to either provider before the identity, retention, geography, recovery and spending decisions are recorded.
