# localGPT

**localGPT Home is the app being developed.** localGPT.app keeps working and gets only fixes that protect data, until Home covers everything it does. The [plan](docs/backlog.md) shows where each feature moves. See [localGPT Home](#localgpt-home-the-family-server-preview) below.

A native macOS assistant for one owner. This local developer build supports NVIDIA Nemotron 3.5 Lightning, OpenAI Responses and a scripted offline demo. Each Send can finish after you quit the app. You can import PDF and text files and ask about them, with answers that cite the page or lines they came from. It can also run a scheduled offline digest after you quit the desktop. Multi-step agents and Bedrock are planned.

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

## Ask your files

1. Open **Knowledge** and choose **Import Files…**. You can select several PDF or UTF-8 text files at once, including Markdown, JSON, CSV, XML, YAML and logs. Files that cannot be read are listed with the reason, and the rest still import.
2. Select the files to use and choose **Ask About Selected**. A new chat opens for those files. Choose NVIDIA or OpenAI and ask your question.
3. Each answer lists the passages it cites. Click one to open the saved copy at that page or line. The app warns you when an answer cites nothing, or cites a passage that was not sent.

Every question searches only the files chosen for that chat, on this Mac. The app sends up to ten matching passages with their file names, the chat so far and your instructions to the provider you chose. If nothing matches, nothing is sent. With a single file, a question that matches no words, such as “Summarize this”, uses the opening passages. Search matches words and their common endings, so use terms that appear in the file.

Use **Search** in Knowledge to look through the selected files without contacting a provider. Use **Add Fact…** to enter a fact you approve, and **Edit…** to correct it. To update a file, delete the old copy and import the new one. Deleting a file removes its text and search entries. Chats that quoted it stay, but become read-only.

Text files can be up to 20 MB and PDFs up to 200 MB. Text files over 64 KB cannot be used in a digest. Words in scanned pages and photos are read on this Mac. That can take up to 40 seconds for one file, and scanned pages left after that are counted as unread. Password-protected PDFs, Word, Excel and other file types are not supported yet.

Files, facts and the search index are kept in `~/Library/Application Support/localGPT/library.v1.db`, encrypted with SQLCipher. Its key is derived from the history key in your login Keychain. Notes saved by an earlier build move there the first time you open this one. After that, earlier builds cannot open your history. There is no backup or recovery workflow yet, so keep your original files.

## Schedule an offline digest

1. Import notes in **Knowledge**, then open **Digest** and save a named digest with up to four notes.
2. In **Schedules**, choose **New Schedule**, select your digest, and choose **Once**, **Daily**, or **Weekly**. Review the next run and its time zone, then choose **Save Schedule**. One schedule can be active at a time.
3. For a quick test, choose **Once** and enable **Run in 20 seconds after saving**. Wait for **Scheduled**, click **Done**, and quit with ⌘Q.
4. After the scheduled time, open **Home** or **Activity** to see the cited result. A one-time schedule then shows **Completed · No next run**. Digests show up to three open Markdown checklist items per note, or excerpts from notes without checklists. They have no provider cost.

The worker can run while the app is closed and the Mac stays signed in. After logout or reboot, the schedule shows that it needs attention. On wake, the worker can catch up within one hour and skips older slots. **Stop Schedule** ends future runs. Deleting a scheduled note stops the schedule and hides excerpts from that source in earlier results.

## localGPT Home, the family server (preview)

localGPT Home is a separate app for a household. It runs a small server on this Mac, and you use it from a browser. It keeps its own data and does not open or change localGPT.app's history. For now it works only in browsers on this Mac.

1. Run `bash scripts/install-home.sh`. It builds the app, puts it in Applications and opens it. macOS may ask for Keychain access. See [Install or update](#install-or-update).
2. Choose **Open in Browser** and create the owner account.
3. In **Providers and models**, choose OpenAI, Anthropic, Google Gemini, NVIDIA or another OpenAI-compatible provider, and paste its key. The app asks for the provider's model list, then encrypts the key on this Mac. Some providers do not check the key until the first message.
4. Turn on the models you want. "Not tested" means a model is listed but has not answered here, so it may not chat or your account may not include it. **Send a test** checks it with one short message, which the provider may charge for. Then choose **New chat** and ask something. You can close the page while a reply arrives.

### Install or update

`bash scripts/install-home.sh` needs macOS 14 or later, Xcode and an administrator's Mac account. Run it again to update. If this Mac has a home already, it does this first:

1. It turns Home off and copies its data to `~/Library/Application Support/localGPT Home copies`.
2. It tries the upgrade on another copy and compares every saved row. If one was changed or lost, it stops and installs nothing. A reply that was cut off is marked as failed, as always after a restart.

The app is replaced only after that. If the script is interrupted, run it again. It puts the earlier app back or finishes, and keeps anything it has to replace in the copies folder. It refuses to start while a backup is being restored, or if the data folder is or holds a link to another place.

An upgrade of the data can't be undone, so earlier builds refuse to open it afterwards. `bash scripts/install-home.sh --back` returns to the app and data from before the last update, and keeps the newer ones beside the copies. The copies open only with the key in this Mac's login Keychain, so they don't replace a backup.

### Versions and Stage

The app window and **Your account** show the version. `0.2.0` is a release. `0.2.0-dev (65e42818)` is a build of that commit on the way to 0.2.0. To install a release, run `git fetch --tags`, then `git checkout v0.1.0` with the version you want, then the install script.

Try a new version in **localGPT Home Stage** first. It is a second app with its own data, Keychain item and address (`http://127.0.0.1:8471`), so your real Home stays as it is and can be on at the same time. An orange line and the name Stage tell them apart.

```sh
bash scripts/install-home.sh --stage         # install or update Stage
bash scripts/install-home.sh --stage --back  # return Stage to the version before
```

Stage starts empty. To try a version with your own chats and files, download a backup from the real Home and choose **Restore a backup instead** in Stage. Schedules arrive paused and automatic backups off. The copy includes your provider keys, so questions asked in Stage can cost money too.

To remove Stage, turn off **Keep Home on in the background** in its window, quit it, and delete the app and the two folders that start with `localGPT Home Stage` in `~/Library/Application Support`.

To make a release: put its number in `VERSION`, merge, wait for both Mac checks on that commit, try it in Stage, and publish a GitHub release with the tag `v` and the number on exactly that commit. Then raise `VERSION` for the next one.

On the first day, make a backup code and a recovery code, print both, and download a backup.

### Voice

- **Talk** starts a conversation without typing. Home listens until you stop speaking, sends what you said, reads the answer aloud and listens again. Press **Stop and speak** to interrupt an answer, and **End** to stop. What you say is sent without a check, so it isn't for words that have to be exact.
- **Dictate** writes what you say into the message box. Press **Done**, check the words and send them. On a phone the keyboard's own microphone does this.
- **Read aloud** under an answer reads it with a voice of your device. For a better one on a Mac, download a Premium or Enhanced voice in System Settings, Accessibility.

The first time, an admin has to press one of them on the Mac where Home runs and choose **Get it ready**. After that the Mac writes down everyone's words itself. The sound is never saved or sent to an AI provider. The words are sent as if you had typed them.

### People

- **Invite.** In **People**, enter a name and choose **Create invitation**. Send the link privately. It works once, for 3 days, in a browser on this Mac. The person chooses their own password.
- **Roles.** Members chat. Admins also manage providers, models and members. Only the owner makes admins.
- **Forgotten password.** Choose **Link for a new password** beside the person's name. Anyone who has the link can sign in as them.
- **Turn off access.** This signs the person out at once and stops their replies. Their chats are kept.
- **If the owner can't be reached.** The owner makes a **Recovery code** in **Your account** and prints it. An admin who enters it in their own account becomes the owner. Without another admin, a forgotten owner password can't be replaced.

### Limits and backup

- **Usage and activity.** Admins see how much each person has used this month and who changed what, but not what anyone wrote. Set a monthly limit there. A message that could go over it isn't sent, and near the limit replies can be shorter. A reply you stop counts at its full possible length, because the provider may charge for it.
- **Backup.** The owner makes a backup code, prints it, and downloads a backup file. Keep them apart, and off this Mac. Backups are made only when you ask.
- **Photos.** Press **+**, paste, or drop up to four photos on a chat and ask about them. The model has to be one that can see photos, and Home says so when a provider turns them down. They are made smaller first, without the place and other details a camera adds.
- **Files and facts.** Add PDF and text files, photos of something written, or short facts, for yourself or, as an admin, for everyone. In a chat press **+** and choose **Files in Home**, or add a file to that chat only. Their names are above Send, and you can change them between questions. Replies cite passages you can open.
- **Digests.** Pick up to four text files, and Home lists their open checklist items or first lines, with links to each line. Run one by hand, or once, daily or weekly. The browser can be closed, but Home must be on. A run missed by over an hour is skipped. Nothing is sent to a provider.
- **Move to another Mac.** Turn Home off on the old Mac. On the new one, open localGPT Home, choose **Open in Browser**, then **Restore a backup instead**. Everyone signs in again with the password they had, and starts their schedules again.

### Features that start off

The owner and admins turn these on or off in **Features**, at any time and without losing anything.

- **Children's accounts.** Invite a child in **People**, then choose the models, hours, limits and topics. Parents can read a child's chats. How well a real model sorts a child's questions hasn't been checked yet, so try it yourself first.
- **Scheduled questions.** Home asks a question by itself at set times, once its person has approved it. The provider may charge for it.
- **Access from other devices.** Only the owner sets this up, through a private network such as Tailscale. It hasn't been tried on a real network yet.

Each message sends the chat so far, the shared instructions, matching passages when the chat asks about files, and the date, time and time zone to the provider of the model you chose, and can incur charges. The app's limits count tokens, not money, so also set a spending limit in each provider's account. Data is in `~/Library/Application Support/localGPT Home`. Closing the window leaves the server on. Quitting the app turns it off, unless **Keep Home on in the background** is on in the app window. Then Home starts when you log in to the Mac and stays on without the app. It can't run while the Mac is asleep. Keep the app in one place while this is on, such as the Applications folder.

## Developer commands

On macOS 14 or later with Xcode and Swift 6.2 or newer, run from the checkout. The first build downloads SQLCipher and the Hummingbird web server.

```sh
swift test
bash scripts/test-background.sh  # separate offline quit-and-return test
bash scripts/build-app.sh
open .build/localGPT.app
bash scripts/build-home.sh  # localGPT Home, the family server, without installing it. --stage builds Stage
node Tests/Browser/access.js "<setup link>"  # page checks on an empty Home, needs Playwright
node Tests/Browser/choices.js "<setup link>"  # the same for files and digests
node Tests/Browser/session.js "<setup link>"  # late answers after another person signs in, also on an empty Home
bash scripts/test-browser.sh  # localGPT Home in a real browser, see Tests/Browser/README.md
```

The script builds a local ad hoc signed app. Third-party packages are the pinned SQLCipher build and, for localGPT Home, the pinned Hummingbird web server with its dependencies. No global installation is required. Only the current development Mac has been tested.

## Project record

Start with the [handoff](docs/handoff.md), [milestones](docs/backlog.md), [decisions](docs/decisions.md), [working agreement](AGENTS.md) and [review workflow](docs/workflow.md). The [research](docs/research.md), [Cloud blueprint](docs/blueprint.md) and [Phase 0 assessment](docs/phase-0.md) explain the original design.
