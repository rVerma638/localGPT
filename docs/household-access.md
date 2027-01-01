# Private access from other devices

[Plan](backlog.md) · [Decisions](decisions.md) · Issue [#39](https://github.com/rVerma638/localGPT/issues/39)

**Design, 26 December 2026.** Home still accepts connections from its own Mac and nowhere else. The owner asked for access that can be turned on or off and for a network provider that can be switched. It is built into Home, off until the owner turns it on ([ADR 039](decisions.md), ADR 051), and not tried on a real network yet. The [answers](#decisions) say what the owner decided and what is still a working choice for the prototype in [#41](https://github.com/rVerma638/localGPT/issues/41).

## Proposal in short

- Home keeps listening on 127.0.0.1 only.
- The owner may put a private network in front of it, and choose which one. The first is [Tailscale](https://tailscale.com/docs/features/tailscale-serve) with its Serve feature, which passes encrypted connections from the household's own devices to that local address.
- Being on the private network only lets a device reach the door. Home still asks who is there. Each device is enrolled once, with a short-lived code, and each person signs in with their own password.
- It is off until the owner turns it on, and turning it off leaves Home working on its Mac as today.
- Home knows a network only by a short list of rules, so [another one can take its place](#switching-the-network).

## What has to be protected

Private chats and files, the providers' keys, the accounts, and the money a provider charges. The people are one household. The likely dangers are a lost phone, a guest's device, a former member's device, a guessed password, and a setting that opens Home to the internet by mistake.

## Options

| Option | Encryption | Who can reach it | Outside the home | What the owner has to do | Verdict |
|---|---|---|---|---|---|
| This Mac only, as today | Not needed | People at the Mac | No | Nothing | Stays the default |
| **Tailscale Serve** | From device to Mac, with a certificate browsers accept | Devices the owner let into the network | Yes | An account, an app on every device | **First choice** |
| HTTPS on the home network with Home's own certificate | From device to Mac | Everyone on the Wi-Fi, guests and gadgets included | No | Install a certificate on every device. On an iPhone it must also be [trusted by hand](https://support.apple.com/102390) | Fallback, if the owner wants no outside company |
| WireGuard set up by hand | From device to Mac | Devices with a key | Yes, with an open port on the router | Keys, addresses and router settings | Too much to maintain without a terminal |
| Cloudflare Tunnel, or Tailscale Funnel | Cloudflare handles the encryption itself, so it could read the traffic. Funnel is public | The internet, unless a further sign-in stands in front | Yes | An account | Rejected. Home isn't made for the open internet |
| SSH tunnel | From device to Mac | Whoever may sign in to the Mac | Yes, with an open port | A terminal on every device | Rejected. It also gives access to the Mac |
| Home listens on the network without encryption | None | Everyone on the Wi-Fi | No | Nothing | Never. Passwords and chats could be read |

### Why Tailscale Serve

- **Home's listener doesn't change.** Serve passes requests to `http://127.0.0.1` and [supports no other proxy address](https://tailscale.com/docs/reference/tailscale-cli/serve). There is no new port on the home network, no router change and no certificate code in Home.
- **Browsers accept it without a warning.** The certificate is a normal one, and [its private key stays on the Mac](https://tailscale.com/docs/how-to/set-up-https-certificates).
- **It works away from home** and needs no terminal on the family's phones.

What it costs:

- **An outside company decides who is on the network.** Its servers pass on the devices' public keys, not what they say to each other. If those servers were taken over, someone could add a device. [Tailnet Lock](https://tailscale.com/docs/features/tailnet-lock) closes that gap and is part of the free plan. It has to be set up with care, because losing its recovery secrets can't be undone. Home's own sign-in and enrollment stand behind it either way.
- **The Mac's name becomes public.** Every certificate is listed in [public logs](https://tailscale.com/docs/how-to/set-up-https-certificates), with the machine's full name. It needs a neutral name, such as `home`, and never a family name or an address.
- **The free plan has limits.** It covered [6 users](https://tailscale.com/pricing/) when this was written. Check again before relying on it.
- **Two things to look after.** Device keys [end after 180 days](https://tailscale.com/docs/features/access-control/key-expiry) unless changed. A household would otherwise find Home unreachable one morning.

The facts about Tailscale were read in its documentation and source code on 26 December 2026 and not tried.

## Switching the network

Everything that protects Home is in Home: the exact address, the device's enrollment, the person's sign-in and the shorter list of actions. A network only has to bring an encrypted request to 127.0.0.1 and pass on the address the browser asked for. So Home keeps three settings, on or off, which network, and one address, and each network adds two rules of its own.

| Network | Which addresses it accepts | How it recognizes a request from the public internet |
|---|---|---|
| **Tailscale** | `https://` names under `ts.net` | Tailscale [marks requests that came through Funnel](https://github.com/tailscale/tailscale/blob/main/ipn/ipnlocal/serve.go), its public option. Home refuses them |
| **Another private network** | Any other `https://` name that ends at a proxy on this Mac, such as a self-hosted network | It can't. The owner has to know that the network is private |

- **Adding one** means adding its two rules. Accounts, devices, sessions and pages don't change.
- **Switching** to another network or address ends every enrolled device, session and unused code. A browser keeps what it saved per address, so a device couldn't carry its secret over anyway. Each device is enrolled again, at the Mac.
- **Off and on again** keeps the devices but ends their sessions, so everyone signs in again.
- **Home doesn't install or control the network.** The owner sets it up and tells Home the address. Home could do that part later, per network.

## The trust boundary

```mermaid
flowchart LR
  subgraph out["Not trusted"]
    net["Internet and home Wi-Fi"]
  end
  subgraph tail["Private network · may reach the door"]
    phone["Enrolled phone<br/>browser"]
    guest["Another device<br/>on the network"]
  end
  subgraph mac["Home Mac · trusted"]
    serve["Private network's proxy<br/>ends the encryption"]
    local["Browser on the Mac"]
    subgraph home["localGPT Home · 127.0.0.1 only"]
      gate["1 · Address check<br/>2 · Device enrolled?<br/>3 · Signed in?<br/>4 · May this person do it?"]
      data[("Encrypted accounts,<br/>chats, files, keys")]
    end
  end
  provider["AI provider"]
  net -. "no open port" .-x serve
  phone == "encrypted" ==> serve
  guest == "encrypted" ==> serve
  serve -- "local, named address" --> gate
  local -- "local address, no enrollment" --> gate
  gate --> data
  gate -- "HTTPS, only after 1 to 4" --> provider
```

| Part | Trusted for | Not trusted for |
|---|---|---|
| The Mac and its login account | Everything. Whoever controls it can reach the data, as today | |
| Other programs on the Mac | Nothing | They can call 127.0.0.1 too, so Home never takes "it came through the proxy" as proof |
| The private network | Encryption, and keeping strangers out | Saying who someone is. Home ignores its [identity headers](https://tailscale.com/docs/features/tailscale-serve), because any program on the Mac could send the same ones |
| An enrolled device | Being one the household let in | Anything without a signed-in person |
| A signed-in person | What their role allows, checked at every request | Anyone else's chats and files |

## Identity

Home's accounts stay the only identity. The network's accounts aren't matched to people, so a shared tablet works and Home can move to another network later.

Requests through the private network differ from local ones in three ways.

1. **One exact address.** Home accepts the address the owner saved, such as `https://home.example.ts.net`, and nothing else. No wildcard and no address taken from the request. A change needs an `Origin` header with the same address, as it does today for the local one.
2. **An enrolled device,** besides the person's session.
3. **Fewer actions.** Setting up a home, restoring a backup, taking over as owner, showing or making the backup and recovery codes, downloading a backup, and adding or changing provider keys work only on the Mac. They can be opened up one by one later.

Home can tell the two apart by the address in the request. Another program on the Mac could claim the local address, but it could already do that today. A device on the network can't, provided the proxy keeps the address the browser asked for. Tailscale's [source code](https://github.com/tailscale/tailscale/blob/main/ipn/ipnlocal/serve.go) sets the forwarded address to the one it received. That still has to be seen on a real device. If it doesn't hold for some network, that network needs a separate local port for its proxy.

## Enrolling a device

```mermaid
sequenceDiagram
  participant M as Home page on the Mac
  participant H as localGPT Home
  participant D as New device
  M->>H: Signed-in person asks for a device code
  H-->>M: One-time link and QR code, 10 minutes
  Note over D: Joins the private network first
  D->>H: Opens the link over HTTPS
  D->>H: Code, own name and password, device name
  H->>H: Uses up the code and saves a digest of the device's secret
  H-->>D: Device secret and session
  H-->>M: "New device" in the activity log and device list
```

- **The code** carries 256 random bits after `#`, so it isn't sent or logged when the page is opened. It lasts 10 minutes, works once, and belongs to the person who asked for it. An admin can make one for a member. A new code ends the old one.
- **The password is still needed,** so a photographed code isn't enough. Wrong passwords count toward the same wait as signing in.
- **The device's secret** is 256 random bits. Home keeps only a digest, as it does for sessions. A session made on a device works only together with that device's secret.
- **What is kept about a device:** a name the person chose, its owner, when it was added and the day it was last used. No location, network address or browser details. The page for it is [#44](https://github.com/rVerma638/localGPT/issues/44).
- **Joining Home** with an invitation can enroll the device in the same step. The invitation still lasts 3 days, but the device part is then approved on the Mac by the person who invited.
- **Browsers may forget.** Safari can clear what a page saved when it hasn't been used for a while. The device then has to be enrolled again. This has to be measured on a real phone, in Safari and from the home screen ([#46](https://github.com/rVerma638/localGPT/issues/46)).

## Taking access away

| What happened | What to do | What ends, and when |
|---|---|---|
| A phone is lost | The person or an admin removes the device in Home | Its sessions and its replies in progress end at once. A page left open clears itself at its next request |
| The same, and the phone can't be found | Also remove it from the private network | It can't reach the door any more |
| Someone leaves the household | Turn off their access, as today, and remove their devices from the network | Every session, device, invitation and unused code of theirs |
| A password is known to others | Change it | Every other session. Devices stay enrolled |
| A code went astray | Make a new one, or wait 10 minutes | The code |
| Something looks wrong | Turn off access from other devices, on the Mac | Every device session. Home goes on working on the Mac |

Home's own removal comes first, because it works when the network's website can't be reached. The network's removal alone isn't enough: Home would still count the device as enrolled.

## Restarts

| Event | What works afterwards |
|---|---|
| Home restarts | Enrolled devices and sessions stay. Interrupted replies are marked and never sent again, as today |
| The Mac restarts | Nothing until someone logs in to the Mac. Home starts at login ([ADR 016](decisions.md)), and so do the [App Store and standalone versions](https://tailscale.com/docs/concepts/macos-variants) of Tailscale. After a power cut away from home, Home stays unreachable |
| The Mac sleeps | Nothing until it wakes. Home doesn't keep it awake |
| The private network's service is down | The Mac itself, always. Devices that are already connected may go on for a while |
| The network's app is removed or signed out | The Mac itself. Home shows that other devices can't reach it, and changes no setting |

Serve can [resume by itself after a restart](https://tailscale.com/docs/reference/tailscale-cli/serve). So turning off access in Home must be enough by itself: with it off, Home refuses the saved address even while the proxy still runs.

## Recovery

- **All devices are lost.** Sign in on the Mac and enroll again. The Mac never needs enrollment, so nobody can lock themselves out.
- **The owner's password is lost.** The printed recovery code works as today, on the Mac only.
- **The network account is lost, or its company changes its terms.** Home and its data don't depend on it. Turn access off on the Mac, start another network, save the new address and enroll again.
- **The Mac is replaced.** A restored home has no devices, no sessions and no saved address, so an old phone can't reach it by accident. Access starts off. The earlier Mac has to leave the network first, or two homes would answer.

## What could go wrong

| Danger | What stands in the way |
|---|---|
| A stranger on the internet | No public address, no open port |
| A guest on the Wi-Fi | Home doesn't listen there |
| A guest's device on the private network | Not enrolled, so it sees a sign-in page without names and can't sign in |
| Someone adds a device to the network from outside | Same as above. Tailnet Lock, if the owner chose it |
| A hostile website open on an enrolled phone | Exact address check, `Origin` check, no cookies |
| A website that points its own name at the Mac | The name isn't the saved address |
| Password guessing | Only from enrolled devices, with the growing wait that exists today |
| A person locks someone out by guessing on purpose | Still possible within the household. The Mac shows it in the activity log |
| A stolen, unlocked phone | The person's own chats are readable until the device is removed. Keys, backups and codes aren't reachable |
| A malicious program on the Mac | Not stopped, as today |

## Children

Nothing here lets a child in. A child account still can't chat before the parental controls exist. Which account a child's device uses on the private network is a separate question for the owner and the network's terms.

## Acceptance plan for the prototype

Everything runs in a temporary folder with made-up people, a stand-in provider and names that end in `.test`. The stand-in for the private network is a small HTTPS proxy on the same machine, with a certificate made for the test and thrown away afterwards. No Tailscale account, router, firewall, system certificate or real device is used. The prototype ([#41](https://github.com/rVerma638/localGPT/issues/41)) passes when every row does.

| # | Check | Expected |
|---|---|---|
| 1 | Start Home with the default settings and list its listeners | 127.0.0.1 only. The proxy's address is refused |
| 2 | Turn access on and list the listeners again | Still 127.0.0.1 only |
| 3 | Ask through the proxy with the saved name, another name, a name with an extra ending, and the local name | Only the saved name is answered. The page can't pass for a local one |
| 4 | Send a change with a missing, foreign or `http` origin | Refused, and nothing changes |
| 5 | Read the traffic between browser and proxy | No password, code, secret or chat text is readable. Plain HTTP is refused |
| 6 | Enroll with a fresh code and the right password | One device appears, with the name the person chose |
| 7 | Use a code twice, after 10 minutes, after a newer one was made, and for another person | Each fails with the same words. No device appears |
| 8 | Use one code from two browsers at the same moment | Exactly one succeeds |
| 9 | Sign in with the right password on a device that isn't enrolled | Refused, without saying whether the name exists |
| 10 | Copy a session to another browser without the device's secret | Refused |
| 11 | Remove a device while it shows a reply and another device of the same person shows one too | The first reply stops and its page clears itself. The second goes on |
| 12 | Turn off the person's access, then change a password | As in the table above |
| 13 | Turn access off while two devices are signed in and the proxy still runs | Both are refused. The Mac's own page goes on |
| 14 | Try setup, restore, takeover, codes, backup download and provider keys through the proxy | Each is refused, for the owner too |
| 15 | Kill Home during an enrollment and during a reply, then start it | The code is used or unused, never half. The reply is marked and not sent again |
| 16 | Restore a backup of a home with devices | No device, session or saved address is left |
| 17 | Search every log, the output and the activity log for the seeded passwords, codes, secrets and chat words | None is found |
| 18 | Send made-up identity headers directly and through the proxy | They change nothing |

`DeviceAccessTests` and `Tests/Browser/devices.test.js` run these checks. `Tests/Browser/device-pages.test.js` repeats checks 6, 7, 11 and 13 with the page itself ([#44](https://github.com/rVerma638/localGPT/issues/44)). Joining Home with an invitation from another device isn't built.

Left for real devices, only after the owner says so: how Serve passes the address on, Safari on an iPhone, waking and restarting the Mac, a phone away from home, removing a device from the real network, and expiry of its key.

On an iPhone, for the home screen:

1. Open Home's address in Safari, add it to the home screen, and check the icon and the name.
2. Open it from there, paste a link from the Mac and sign in. Safari itself should still ask to be added.
3. Ask something, switch to another app for a minute and come back. The reply should be there, once.
4. Turn on airplane mode, close the app and open it again. No chat, name or draft may show, also in the app switcher after signing out.
5. Turn the connection on again. Home should open without a new link.
6. Leave it unused for more than a week and open it. Write down whether it has to be added again.
7. Export a chat and open a file. There must be a way back to Home.
8. Turn the phone sideways, use the largest text size, and go through the pages with VoiceOver.

## Trying one phone in Stage

**Not tried yet.** These steps are for the owner, in [localGPT Home Stage](decisions.md), which has its own data, key and port. Start with one of your own phones and made-up chats. The real Home needs no change and its access stays off. Tailscale's side was read in its documentation on 1 January 2027.

Before you start, Stage has to be installed (`bash scripts/install-home.sh --stage`) and set up, with a provider that answers on the Mac. For speech, press Talk once on the Mac first, because macOS may ask there.

| | Step | How to undo it |
|---|---|---|
| 1 | Make a [Tailscale account](https://tailscale.com/docs/how-to/quickstart) and install its app on the Mac and on the phone, with the same account. On the Mac, the [standalone version](https://tailscale.com/docs/concepts/macos-variants) is the one Tailscale recommends | Remove the phone and the Mac in Tailscale's admin console, then delete the apps |
| 2 | In the admin console, give the Mac a neutral name such as `home`. Do this first, because the next step [publishes the name](https://tailscale.com/docs/how-to/set-up-https-certificates) for good | The name can change, but what was published stays public |
| 3 | On the console's DNS page, turn on MagicDNS and HTTPS certificates | Turn HTTPS off on the same page |
| 4 | In Terminal on the Mac: `tailscale serve --bg --https=8443 http://127.0.0.1:8471`. If Terminal doesn't know `tailscale`, turn on its command in the app under Settings, CLI integration. The App Store version has it at `/Applications/Tailscale.app/Contents/MacOS/Tailscale` | `tailscale serve --https=8443 off` |
| 5 | In Terminal: `tailscale serve status`. It shows an address like `https://home.example.ts.net:8443`. It must not say Funnel | |
| 6 | In Stage on the Mac, open Your account, Access from other devices. Choose Tailscale, enter that address with `:8443`, and turn access on | Turn access off there. This works even while Tailscale still runs |
| 7 | In Stage on the Mac, make a link for a device in Your account. Within 10 minutes, open it in the phone's browser and sign in | Remove the phone in the list of devices |
| 8 | On the phone, add the page to the home screen. It is called Home Stage | Delete the icon |

**Why 8443 and 8471.** Stage answers on port 8471 on the Mac and the real Home on 8470. With 8443 for Stage, the usual port stays free for the real Home. A browser treats the two addresses as two places, so a phone can have both, and neither knows the other's devices. `tailscale serve reset` would end both, so turn off one port instead.

### What to check on the phone

1. Ask a question by typing. Switch to another app and come back while it answers.
2. Press Talk, allow the microphone and ask by voice. Listen to the answer read aloud, with the phone's ring switch on and off.
3. Turn off Wi-Fi and ask again over the phone's own connection.
4. Lock the phone for ten minutes, open the page and ask again.
5. On the Mac, remove the phone in Stage. The phone must show nothing of the chats after its next step.
6. Restart the Mac and log in. The phone should reach Stage again without a new link.

Then go through the home screen list [above](#acceptance-plan-for-the-prototype).

### What an adult can do on a phone

| On the phone today | Only on the Mac today |
|---|---|
| Chat, search chats, choose a model, stop an answer | Projects, prompt templates, and what Home remembers |
| Talk, and have answers read aloud | Setting up speech the first time |
| Add and open files, ask about them, save facts | Adding files to one chat only, and folders |
| Document updates and their schedules | Scheduled questions |
| Own password, usage and devices | Connected accounts |
| For admins: see people, models, prices, limits and the activity log | For admins: invitations, children's rules, notices, provider keys |
| | Backups, recovery, and turning access or features on, on purpose |

Children can't use other devices at all. That is the biggest gap if the family is to talk to Home from phones or a tablet, and a decision for the parents before anyone builds it. After that, notices for parents and projects matter most.

## Decisions

| Question | Answer | Whose |
|---|---|---|
| Is an outside company acceptable for the private network? | Build for Tailscale first. Access can be turned on or off, and the network can be switched | The owner, 26 December 2026 |
| Should every new device need a code from the Mac? | Yes. A password alone never opens Home from elsewhere | Working choice, not confirmed by the owner |
| Should keys, backups and recovery stay on the Mac only? | Yes, to begin with. One list in the code says what other devices can reach | Working choice, not confirmed by the owner |
| Who gets a place on the private network, and does Tailnet Lock belong to the first setup? | The adults' own devices, with Tailnet Lock once two devices of the owner can approve others. This is set up in Tailscale, not in Home | Working choice, not confirmed by the owner |
