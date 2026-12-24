# localGPT

A native macOS assistant for one owner. This local developer build supports NVIDIA Nemotron 3.5 Lightning, OpenAI Responses and a scripted offline demo. Each Send can finish after you quit the app. The Knowledge library supports local search across selected notes and approved facts. It can also run a scheduled offline digest after you quit the desktop. Multi-step agents and Bedrock are planned.

## Try the app

Open `.build/localGPT.app` in Finder after building. Home opens by default. With no key, try **Run offline demo** in the assistant panel. For a conversation, choose **Chats** and send with ⌘ Return or the arrow. Quit and reopen to check history. Right-click a conversation to delete it.

Choose **Settings** and select NVIDIA or OpenAI to manage each provider’s key separately. NVIDIA uses [Nemotron 3.5 Lightning](https://build.nvidia.com/nvidia/nemotron-3.5-lightning-30b-a3b/apireference). OpenAI accepts a Responses model ID. With a saved NVIDIA key, the app prefers NVIDIA on launch. Use **New chat** and the provider menu to switch. Existing chats retain their original provider and model.

Saving settings makes no network request. Each live send transmits the conversation, the configured assistant instructions, and this Mac’s date, time, and time zone to the displayed provider and can incur charges. OpenAI requests use `store: false`. Provider retention rules still apply. Stop cancels waiting and cannot reverse charges. There is no automatic provider fallback.

Use **Settings → Admin** to edit the shared assistant instructions for NVIDIA and OpenAI. **Restore Default** resets the draft. **Save Instructions** applies it to future live sends, including existing chats. localGPT adds the current clock information each time you send. The Admin text is encrypted locally and is sent to the selected provider with live chats, so keep credentials out of it.

Submitted messages, completed replies and the default model are encrypted with AES-GCM under `~/Library/Application Support/localGPT/history.v1.enc`. The login Keychain holds the encryption key and provider keys separately. Rebuilds can prompt for Keychain access. Removing an API key does not delete history. Losing the history key makes the file unreadable. There is no recovery system yet. Use synthetic data for evaluation. Unsent drafts are held in memory.

## Home and the assistant

Home shows recent imported notes, completed results and the current schedule. **My workspace** lists your notes and saved digest actions in one local library. Choose **Open digest** and click a citation to read the source. Manage imports and facts in **Knowledge**. The scheduler still runs offline.

Home, each note and each completed digest have separate conversations. Ask a follow-up directly in the panel. **Expand** opens the same thread in **Chats**. Use **Back** or ⌘ [ to return to the original page. Open a saved thread in Chats to revisit it. Use the pencil for a fresh conversation on the same source or ⌘ N for a new general chat. Drafts last for the current session.

Choose a provider before starting a thread. Live chats send completed turns, the current question, configured instructions and clock to the thread’s original provider and model. To use a note or digest as context, check **Include** once. Subsequent sends in that thread include the same note and title, or the same digest’s cited lines and titles. Start a fresh chat to detach the source or change providers. The question and source together must fit within 32 KB. Longer conversations can increase cost and may reach provider limits.

The encrypted transcript stores questions and replies, which may quote shared material. References are resolved again at each send. Removing a required source or retiring a digest blocks further sends in that thread. Old one-time reference chats remain read-only. Delete conversations separately in Chats. Older builds may be unable to open history containing workspace chats.

## Quit while a reply is running

1. Send a prompt. Wait for **Running in background** before pressing **⌘ Q**. If a previous version is open, quit it first and open the latest build.
2. Stay signed in and keep the Mac awake. A separate process handles one reply and exits. Online providers require connectivity. Offline demo waits six seconds so you can try this without charges.
3. Reopen the app. The active chat shows progress or the completed reply. The worker saves its result encrypted under Application Support/localGPT/Jobs. The desktop verifies and merges the result into history before removing the temporary job.

**Stop** cancels waiting and requests cancellation of the in-flight work. A request already in progress may still incur charges. Only one user-initiated message runs at a time. Chat sends have no shell execution or automatic retry. A three-minute deadline bounds the job. Sleep, logout, reboot, killing the worker or quitting before handoff can interrupt it. If no result arrives, review the saved message and use **Copy to composer** only if you want to send it again. Interrupted messages stay out of subsequent provider context.

## Find information in your notes

1. Open **Knowledge** in the sidebar. Use **Import File…** for UTF-8 text, Markdown, JSON, JSON Lines, CSV, TSV, XML, YAML, TOML or logs. Use **Add Fact…** to enter a fact you approve.
2. Select the sources you want to search. Enter a few keywords, an ID or a date and choose **Search**. Results show up to three matching lines with the source title and original line number.
3. Use **Edit…** to correct an approved fact, or the trash button to remove a source from the library. To update an imported note, delete the old copy and import the new one.

The library holds up to 50 sources and accepts up to 64 KB per source. Imported files are copied into the encrypted local store. Search runs on this Mac and matches the original lines, including keys and values in structured files. Search does not contact a provider. Source selection, queries and results last for the current Knowledge session.

Use a current build to open history that contains Knowledge, a digest schedule, or customized assistant instructions. There is no backup or recovery workflow yet.

## Schedule an offline digest

1. Import notes in **Knowledge**, then open **Digest** and save a named digest with up to four notes.
2. In **Schedules**, choose **New Schedule**, select your digest, and choose **Once**, **Daily**, or **Weekly**. Review the next run and its time zone, then choose **Save Schedule**. One schedule can be active at a time.
3. For a quick test, choose **Once** and enable **Run in 20 seconds after saving**. Wait for **Scheduled**, click **Done**, and quit with ⌘Q.
4. After the scheduled time, open **Home** or **Activity** to see the cited result. A one-time schedule then shows **Completed · No next run**. Digests show up to three open Markdown checklist items per note, or excerpts from notes without checklists. They have no provider cost.

The worker can run while the app is closed and the Mac stays signed in. After logout or reboot, the schedule shows that it needs attention. On wake, the worker can catch up within one hour and skips older slots. **Stop Schedule** ends future runs. Deleting a scheduled note stops the schedule and hides excerpts from that source in earlier results.

## Developer commands

On macOS 14 or later with Xcode and Swift 5.10 or newer, run from the checkout.

```sh
swift test
bash scripts/test-background.sh  # separate offline quit-and-return test
bash scripts/build-app.sh
open .build/localGPT.app
```

The script builds a local ad hoc signed app. No third-party packages or global installation are required. Only the current development Mac has been tested.

## Project record

Start with the [handoff](docs/handoff.md), [milestones](docs/backlog.md), [decisions](docs/decisions.md), [working agreement](AGENTS.md) and [review workflow](docs/workflow.md). The [research](docs/research.md), [Cloud blueprint](docs/blueprint.md) and [Phase 0 assessment](docs/phase-0.md) explain the original design.
