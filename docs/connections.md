# Connecting personal accounts: Google and YouTube first

**1 January 2027 · [#154](https://github.com/rVerma638/localGPT/issues/154).** A prototype that lists a person's own YouTube playlists. It has only met a made-up Google on the test machine. No client is registered, no real token exists, and no app contains it. The limits below are from the providers' pages as read that day.

The code is `GoogleConnection.swift`. Links, tokens and who may do what are in [ADR 057](decisions.md), and adding other services is in ADR 058.

## YouTube

### What it asks for
One permission, `https://www.googleapis.com/auth/youtube.readonly`. [Listing playlists](https://developers.google.com/youtube/v3/docs/playlists/list) needs no more. It can't change anything and gives no email address. It does cover more than playlists, such as subscriptions, because Google has nothing narrower. Home reads playlists and the channel's name, which is the label on the page.

Home asks for nothing in advance. Another use, such as adding to a playlist, needs its own connection and a new yes.

### Saying yes
1. The owner makes YouTube available. This connects nobody.
2. Each adult presses Connect for themselves and agrees on Google's own page. Home never sees their password.
3. Google sends the browser back with a code, which Home exchanges for tokens.

This is Google's [flow for installed apps](https://developers.google.com/accounts/docs/OAuth2InstalledApp). Each attempt has a new random `state` and a new PKCE verifier (S256), so an answer to another attempt is refused. If someone says no, or unticks the permission, nothing is connected.

### Where things are kept
- The refresh token and the channel's ID are in the Mac's Keychain. Access tokens last about an hour and stay in memory.
- The last list read is in the encrypted connections file, for that person only. Backups leave it out.
- Another person in the home, the owner included, can't see the link, its label or its playlists. A test checks this with two people.

### Another account
Connecting again replaces the account. What was read from the first is forgotten at once. One person has one YouTube account at a time.

### Renewing and ending
- Home renews an access token when its time is over, and once more when YouTube refuses it early.
- If Google says that the refresh token is no longer good, the link ends and the person connects again. [Google's reasons](https://developers.google.com/identity/protocols/): the person removed Home in their Google account, six months without use, more than 100 live tokens for one account and client, or a project in testing (see below).
- Disconnecting removes the token from the Mac first, then tells Google. If Google can't be reached, Home doesn't try again. The person can remove it at [myaccount.google.com/connections](https://myaccount.google.com/connections).
- **Telling Google ends everything that Home has for that account.** So if two people connected one shared account, Google is told only when the last of them disconnects.
- If connecting fails after Google's page, for instance because the account has no channel, Google still lists Home for the account.

### Limits
- **Each registered project has [10,000 units a day](https://developers.google.com/youtube/v3/determine_quota_cost),** shared by the home, until midnight Pacific time. A page of 50 playlists costs one. Home reads at most four pages, so 200 playlists, and only when someone asks.
- When they are used up, Home treats it like being offline.
- **Google's [rules](https://developers.google.com/youtube/terms/developer-policies) allow keeping what was read for 30 days.** Home checks every hour and removes older lists. After a disconnect they want it gone within 7 days. Home does it at once.
- **Children:** the same rules ask much more of apps for children. Child accounts can't connect anything in Home.

### Offline
The last list stays readable with its time, for up to 30 days. Without one, Home says that the service can't be reached. The answer says that it is an older one.

### What is missing before real use
1. **A registration at Google, which only the owner can do.** It costs nothing, and the [kind](https://support.google.com/cloud/answer/15549945) matters. *Testing* takes up to 100 named people, and links end after 7 days. *Production* without Google's review shows a warning and takes up to 100 people ever. *Personal* needs no review and no weekly renewal, but works only for the account that made it, so not for a family sharing one registration.
2. **A way back from Google's page.** The test stands in for the browser. Home needs an address that takes Google's answer, and the Connections page a step that opens Google's.
3. **Other devices.** The way back for an installed app is the Mac's own address, so connecting works only in a browser on that Mac. Phones would need another kind of registration with an HTTPS address.
4. **The checks in [#155](https://github.com/rVerma638/localGPT/issues/155),** and allowing Google's three addresses: `accounts.google.com` opens in the browser, and Home itself calls `oauth2.googleapis.com` and `www.googleapis.com`.

## Apple

**What it could be for:** a person's Apple Music library and playlists.

- It needs a membership in the Apple Developer Program, which is paid, for a [developer token](https://developer.apple.com/documentation/applemusicapi/generating-developer-tokens.md) that lasts at most six months.
- A person's library also needs their [Music User Token](https://developer.apple.com/documentation/applemusicapi/user-authentication-for-musickit.md), which Apple's MusicKit gives on Apple devices or in a page. This isn't the sign-in that Google uses, so it would be another `ConnectorSignIn`.
- A developer key would be one more secret that belongs to the home and not to a person.

**If chosen:** the membership is the first decision, because it costs money. This doesn't look into Apple's calendars, mail or reminders.

## Amazon

**What it could be for:** Amazon Music playlists, or a copy of a person's own Amazon data, such as orders.

- The [Amazon Music Web API](https://developer.amazon.com/ja/docs/music/API_web_overview.html) is a closed beta for developers that Amazon approves.
- [Amazon Data Portability](https://developer.amazon.com/docs/amazon-data-portability/overview) is for customers of Amazon in Belgium, France, Germany, Ireland, Italy, the Netherlands, Poland, Spain and Sweden only. It also needs an identity and security review.
- Neither is open to a home today.

**If chosen:** ask Amazon for access first. There is nothing useful to build before that.

## Which one next

Not decided here. Apple and Amazon are different questions, a cost and an approval, so each needs its own yes.
