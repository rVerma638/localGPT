// Everything shown here is set as text, never as HTML, so a model's reply cannot run code in this page.
const root = document.getElementById("app");

function h(tag, props = {}, ...children) {
  const node = document.createElement(tag);
  for (const [name, value] of Object.entries(props)) {
    if (name.startsWith("on")) node.addEventListener(name.slice(2), value);
    else if (name in node && name !== "list") node[name] = value;
    else if (value !== null && value !== undefined) node.setAttribute(name, value);
  }
  node.append(...children.flat().filter((child) => child !== null && child !== undefined && child !== false));
  return node;
}

// Any other address belongs to the private network, so this is another device. The server answers it only what
// `DeviceAccess.reachable` lists. Projects, templates, memory, scheduled questions, news of results and changes to whole
// folders aren't in there, so another device isn't offered them.
const onMac = ["127.0.0.1", "localhost"].includes(location.hostname);

// The session lives in this page's own storage and is sent by hand. Other servers on this Mac can't read it.
// Another device also sends the secret it got when it was added. That stays when someone signs out.
const session = {
  headers() {
    const token = localStorage.getItem("session"), device = localStorage.getItem("device");
    return { ...token && { Authorization: "Bearer " + token }, ...device && { "X-Home-Device": device } };
  },
  start({ session: token, account }) { localStorage.setItem("session", token); state.account = account; },
  // Counts the sessions that ended in this tab.
  ended: 0,
  /// Call it before waiting for an answer. What it returns throws if the session ended meanwhile, so nothing of one
  /// person reaches the next.
  same() {
    const { ended } = session;
    return () => { if (ended !== session.ended) throw new Error("You were signed out before this finished."); };
  },
  /// Forgets everything of this person, so nothing of theirs stays on the page or arrives late.
  end() {
    session.ended++;
    opening++;
    hush();
    state.reply?.abort();
    localStorage.removeItem("session");
    kept.clear();
    Object.assign(state, { account: null, unanswered: null, news: null, chats: [], models: [], gone: null, chat: null, reply: null, drafts: new Map(), asking: questionFiles(), changing: new Map(), shut: new Set(), projects: [], project: null, helpline: null, children: [], guide: null });
    // The page's title and last notice can name people.
    document.title = homeName;
    tell("");
  },
};

/// The server marks the page of Stage, the second app for trying new versions.
const homeName = document.body.classList.contains("stage") ? "localGPT Home Stage" : "localGPT Home";

// Kept outside the page that is redrawn, because a screen reader only follows a region that was already there.
const notice = h("div", { className: "notice", role: "status" });
const spoken = h("div", { className: "spoken", role: "status" });
document.body.append(notice, spoken);
let noticeTimer;

/// Confirms that something worked. Problems stay beside the button that caused them instead.
function tell(text) {
  clearTimeout(noticeTimer);
  notice.textContent = text;
  if (text) noticeTimer = setTimeout(() => { notice.textContent = ""; }, 5000);
}

/// For screen readers only, about something already visible.
function say(text) {
  spoken.textContent = "";
  setTimeout(() => { spoken.textContent = text; }, 50);
}

/// A page that couldn't be shown, with a way to go on.
function trouble(error, retry, ...others) {
  return h("div", { className: "column trouble" }, h("p", { role: "alert" }, error.message),
    h("div", { className: "row" }, h("button", { type: "button", className: "main", onclick: retry }, "Try again"), others));
}

/// What this tab needs after a reload: unsent text and which chat was open. It never leaves the tab, belongs to one
/// person, and goes when their session ends. A full or blocked storage only costs the reload.
const kept = {
  set(name, value) {
    try {
      sessionStorage.removeItem(name);
      if (value) sessionStorage.setItem(name, value);
    } catch { /* Still in the page. */ }
  },
  get(name) { try { return sessionStorage.getItem(name); } catch { return null; } },
  names() { try { return Object.keys(sessionStorage); } catch { return []; } },
  clear() { try { sessionStorage.clear(); } catch { /* Nothing was kept. */ } },
};

/// Unsent text. A chat that hasn't started is `null`, or `new` and its project.
function setDraft(chat, text) {
  if (text) state.drafts.set(chat, text); else state.drafts.delete(chat);
  kept.set("draft " + (chat ?? "new"), text);
}

const newDraft = (project) => project ? "new " + project : null;

/// Forgets unsent text for chats and projects that this person can't open any more.
function forgetDrafts() {
  const open = new Set([null, ...state.chats.map((chat) => chat.id), ...state.projects.map((project) => newDraft(project.id))]);
  for (const place of [...state.drafts.keys()]) if (!open.has(place)) setDraft(place, "");
}

/// Brings back this person's unsent text after a reload. Returns the chat and the project that were open.
function recall() {
  if (kept.get("person") !== state.account.id) kept.clear();
  kept.set("person", state.account.id);
  for (const name of kept.names()) {
    if (name.startsWith("draft ")) state.drafts.set(name === "draft new" ? null : name.slice(6), kept.get(name));
  }
  return { chat: kept.get("open"), project: kept.get("project") };
}

/// The server no longer knows this session: access was turned off, or it was signed out elsewhere. `needsDevice` says
/// whether it still knows the device, when that was asked.
function signedOut(needsDevice) {
  session.end();
  if (needsDevice) { addDevice(); return; }
  signIn("You’ve been signed out. Sign in to continue.");
  if (onMac || needsDevice === false) return;
  api("GET", "/state").then((found) => { if (found.needsDevice && !state.account) addDevice(); }, () => {});
}

/// Reads the account again, because a role or access can change while the page is open.
async function checkAccount() {
  let found;
  try {
    found = await api("GET", "/state");
  } catch (error) {
    // Home turns this address away, which also ended every session here.
    if (error.status === 403 && !onMac && state.account) { session.end(); accessClosed(); away = true; }
    throw error;
  }
  if (found.account) state.account = found.account; else if (state.account) signedOut(Boolean(found.needsDevice));
}

const silent = `The home server isn’t answering. Check that ${homeName} is open on the Mac` + (onMac ? "." : " and that this device is on the home’s private network.");

/// Throws rather than return an answer to a session that has ended.
async function api(method, path, body, headers = session.headers()) {
  const same = session.same();
  let response;
  try {
    response = await fetch("/api" + path, {
      method,
      headers: body === undefined ? headers : { ...headers, "Content-Type": "application/json" },
      body: body === undefined ? undefined : JSON.stringify(body),
    });
  } catch {
    throw new Error(silent);
  }
  const data = response.status === 204 ? null : await response.json().catch(() => null);
  same();
  if (response.status === 401 && path !== "/session" && state.account) signedOut();
  if (!response.ok) throw Object.assign(new Error(data?.error ?? "Something went wrong on the home Mac. Try again in a moment."), { status: response.status });
  return data;
}

/// Gets a file to save. Like `api`, it gives nothing to a session that has ended.
async function download(path, options = {}) {
  const same = session.same();
  const response = await fetch("/api" + path, { ...options, headers: { ...session.headers(), ...options.headers } })
    .catch(() => { throw new Error(silent); });
  const file = response.ok ? await response.blob() : null;
  const data = response.ok ? null : await response.json().catch(() => null);
  same();
  if (response.status === 401 && state.account) signedOut();
  if (!response.ok) throw new Error(data?.error ?? "This couldn’t be loaded.");
  return file;
}

/// Hands a file to the browser to save.
function saveFile(file, name) {
  const link = h("a", { href: URL.createObjectURL(file), download: name });
  link.click();
  setTimeout(() => URL.revokeObjectURL(link.href), 60000);
}

const state = { account: null, unanswered: null, chats: [], models: [], gone: null, chat: null, reply: null, drafts: new Map(), asking: questionFiles(), changing: new Map(), shut: new Set(), projects: [], project: null, helpline: null, children: [], guide: null };

// Setup and sign-in

function gate(title, intro, fields, action, submit) {
  const problem = h("p", { className: "bad", role: "alert", hidden: true });
  const button = h("button", { className: "main", type: "submit" }, action);
  const form = h("form", {
    onsubmit: async (event) => {
      event.preventDefault();
      button.disabled = true;
      button.textContent = "One moment…";
      problem.hidden = true;
      try {
        await submit(Object.fromEntries(new FormData(form)));
      } catch (error) {
        problem.textContent = error.message;
        problem.hidden = false;
        button.disabled = false;
        button.textContent = action;
        // A disabled button loses the keyboard's place. Someone still in a field keeps typing there.
        if (document.activeElement === document.body) button.focus();
      }
    },
  }, fields, problem, button);
  root.replaceChildren(h("div", { className: "gate", role: "main" }, h("div", {}, h("h1", {}, title), h("p", { className: "quiet" }, intro), form)));
  form.querySelector("input")?.focus();
}

const field = (label, props) => h("label", {}, label, h("input", { required: true, ...props }));

function setUp(code) {
  if (!code) {
    root.replaceChildren(h("div", { className: "gate", role: "main" }, h("div", {}, h("h1", {}, "Finish setting up"),
      h("p", {}, `Open the ${homeName} app on the Mac and choose Open in Browser. That link lets you create the owner account.`))));
    return;
  }
  gate("Create the owner account", "You’ll use this name and password to sign in. Keep the password in your password manager. No one can reset it for you.", [
    field("Your name", { name: "name", autocomplete: "username", maxLength: 60 }),
    ...passwordPair("Password"),
  ], "Create account", async ({ name, password, again }) => {
    if (password !== again) throw new Error("The two passwords don’t match.");
    session.start(await api("POST", "/setup", { code, name, password }));
    history.replaceState(null, "", "/");
    await openHome();
  });
  root.querySelector(".gate > div").append(h("p", { className: "alternative" }, h("button", { type: "button", className: "plain", onclick: () => restore(code) }, "Restore a backup instead")));
}

/// Fills an empty home from a backup made on this Mac or another one.
function restore(code) {
  gate("Restore a backup", "Everyone’s accounts, chats and settings come back as they were. People sign in again with their own passwords. If Home is still on at another Mac, turn it off there first, so the two don’t drift apart.", [
    field("Backup file", { name: "file", type: "file", accept: ".localgpthome" }),
    field("Backup code", { name: "paper", autocomplete: "off", autocapitalize: "characters", spellcheck: false }),
  ], "Restore", async ({ file, paper }) => {
    const response = await fetch("/api/restore", { method: "POST", body: file,
      headers: { "Content-Type": "application/octet-stream", "X-Setup-Code": code, "X-Backup-Code": paper.replace(/[^\x20-\x7e]/g, "") } })
      .catch(() => { throw new Error(`The home server stopped answering. Check that ${homeName} is open on the Mac, then try again.`); });
    if (!response.ok) throw new Error((await response.json().catch(() => null))?.error ?? "The backup couldn’t be restored.");
    history.replaceState(null, "", "/");
    signIn("The backup is restored. Sign in with the name and password you used before.");
  });
  root.querySelector(".gate > div").append(h("p", { className: "alternative" }, h("button", { type: "button", className: "plain", onclick: () => setUp(code) }, "Start a new home instead")));
}

const codeInLink = (name) => new URLSearchParams(location.hash.slice(1)).get(name);
const linkCode = () => codeInLink("join");

/// Opens an invitation or a link for a new password. The code stays in the address until it is used, so a reload keeps it.
async function join(code) {
  const page = (title, ...content) => root.replaceChildren(h("div", { className: "gate", role: "main" }, h("div", {}, h("h1", {}, title), ...content)));
  let holder;
  try {
    holder = await api("POST", "/join/check", { code });
  } catch (error) {
    page("This link can’t be opened", h("p", { role: "alert" }, error.message),
      h("button", { type: "button", className: "main", onclick: () => location.assign("/") }, "Go to " + homeName));
    return;
  }
  if (state.account) {
    const problem = h("p", { className: "bad", role: "alert", hidden: true });
    const go = h("button", { type: "button", className: "main", onclick: () => run(go, problem, async () => {
      await api("DELETE", "/session");
      session.end();
      await join(code);
    }) }, `Sign out ${state.account.name} and continue`);
    page(`This link is for ${holder.name}`, h("p", {}, `${state.account.name} is signed in to this browser. Sign out first, or open the link in another browser.`),
      problem, h("div", { className: "row" }, go, h("button", { type: "button", onclick: () => location.assign("/") }, "Cancel")));
    return;
  }
  gate(holder.isNew ? `Welcome, ${holder.name}` : `New password for ${holder.name}`,
    holder.isNew ? "Choose a password. You’ll sign in with it and the name shown here." : "This replaces your old password and signs you out everywhere else.", [
      field("Name", { name: "name", autocomplete: "username", value: holder.name, readOnly: true }),
      ...passwordPair("Password"),
      holder.isNew && h("p", { className: "quiet" }, "Your chats are kept apart from everyone else’s, and admins have no page that shows them. Whoever manages your account can give out a new password link for it."),
    ].filter(Boolean), holder.isNew ? "Join" : "Save password", async ({ password, again }) => {
      if (password !== again) throw new Error("The two passwords don’t match.");
      session.start(await api("POST", "/join", { code, password }));
      history.replaceState(null, "", "/");
      await openHome();
    });
  root.querySelector("input[type=password]").focus();
}

/// A page before sign-in that only says something.
function plainPage(title, ...content) {
  const top = h("h1", { tabIndex: -1 }, title);
  root.replaceChildren(h("div", { className: "gate", role: "main" }, h("div", {}, top, ...content)));
  top.focus();
}

/// How to get a new link, for someone holding the device. Only a person signed in on the Mac can make one.
const newLinkSteps = () => [h("ol", { className: "steps" },
  h("li", {}, "On the Mac where Home runs, sign in as yourself and open Your account."),
  h("li", {}, "Choose Make a link for a new device."),
  h("li", {}, "Open that link on this device, or paste it here. A link works once, and only for a short time.")),
h("p", { className: "quiet" }, "If you can’t get to the Mac, ask the person who runs this home.")];

/// Home doesn't know this device yet, or someone removed it. What was kept here for Home is worth nothing then.
/// A link's code is read once and taken out of the address at once, so it stays in neither the history nor a reload.
function addDevice() {
  const removed = localStorage.getItem("device") !== null, code = codeInLink("device");
  localStorage.removeItem("device");
  if (code) history.replaceState(null, "", "/");
  if (!code) {
    const problem = rowProblem(), link = field("Link from the Mac", { name: "link", autocomplete: "off", autocapitalize: "off", spellcheck: false });
    // An app on a home screen has no address bar, and a link opens in the browser instead.
    const form = h("form", { onsubmit: (event) => {
      event.preventDefault();
      const [address, pasted] = link.lastChild.value.trim().split("/#device=");
      problem.textContent = !pasted ? "Paste the whole link, as the Mac shows it." : address !== location.origin ? `This link is for ${address}, and this page is ${location.origin}.` : "";
      problem.hidden = !problem.textContent;
      if (!problem.hidden) return;
      history.replaceState(null, "", "/#device=" + pasted);
      addDevice();
    } }, link, problem, h("button", { type: "submit", className: "main" }, "Continue"));
    plainPage(removed ? "This device was removed" : "Add this device first",
      h("p", {}, removed ? "It can’t open this home any more, and nothing of yours is kept on it. To add it again, you need a new link." : "Home needs a link from the Mac to add this device."),
      newLinkSteps(), form, homeScreenTip());
    return;
  }
  const recovery = h("div", { className: "recovery", hidden: true },
    h("p", {}, h("strong", {}, "Was the link used already, or is it old? "), "Then this one won’t work again. Make a new one:"), newLinkSteps(),
    h("button", { type: "button", onclick: () => addDevice() }, "Paste a new link"));
  gate("Add this device", "Home asks for this once. After that, you sign in here as you do on the Mac.", [
    field("Name for this device", { name: "device", maxLength: 60, autocomplete: "off" }),
    field("Your name", { name: "name", autocomplete: "username", maxLength: 60 }),
    field("Password", { name: "password", type: "password", autocomplete: "current-password" }),
  ], "Add device", async (form) => {
    recovery.hidden = true;
    const { secret, ...signedIn } = await api("POST", "/devices", { code, ...form }).catch((error) => {
      // The server doesn't say which of the code, name or password was wrong, so each way on is offered.
      if (error.status === 403) recovery.hidden = false;
      throw error;
    });
    localStorage.setItem("device", secret);
    session.start(signedIn);
    history.replaceState(null, "", "/");
    await openHome();
  });
  root.querySelector(".gate form").append(recovery);
  const tip = homeScreenTip();
  if (tip) root.querySelector(".gate > div").append(tip);
}

/// Only for Safari on an iPhone or iPad, which says whether the page runs from the home screen. An app there keeps its
/// own storage, so a device added in Safari isn't added in the app.
const homeScreenTip = () => navigator.standalone === false && h("p", { className: "quiet alternative" },
  "To use Home like an app, first tap Share, then Add to Home Screen. Open it from there and paste the link. The app and Safari are added separately.");

/// Loading the page again would show only the refusal, so it asks from here.
function accessClosed() {
  // After another try the page stays, so the keyboard does too.
  if (root.querySelector(".closed")) { tell("Home still isn’t open to this device."); return; }
  plainPage("Home isn’t open to this device", h("p", {}, "Access from other devices is turned off, or Home has moved to another address. The owner can check that on the Mac where Home runs."),
    h("button", { type: "button", className: "main closed", onclick: start }, "Try again"));
}

/// While Home can't be reached, it opens by itself once it can. A home screen has no button to load a page again.
let away = false;
async function comeBack() {
  if (!away || document.hidden) return;
  try { await api("GET", "/state"); } catch { return; }
  if (away) await start();
}

const passwordPair = (label) => [
  field(label + ", at least 10 characters", { name: "password", type: "password", autocomplete: "new-password", minLength: 10, maxLength: 256 }),
  field(label + " again", { name: "again", type: "password", autocomplete: "new-password" }),
];

function signIn(intro = "Use the name and password for this home.") {
  gate("Sign in", intro, [
    field("Name", { name: "name", autocomplete: "username", maxLength: 60 }),
    field("Password", { name: "password", type: "password", autocomplete: "current-password" }),
  ], "Sign in", async (form) => {
    session.start(await api("POST", "/session", form));
    await openHome();
  });
}

// Frame

const managesHome = () => ["owner", "admin"].includes(state.account?.role);
const isChild = () => state.account?.role === "child";
let frame, list, main, search;

/// Shows the pages this person's role has a use for.
function offerPages() {
  drawWaiting();
  for (const id of ["manage", "admin", "people", "usage"]) document.querySelector("#" + id).hidden = !managesHome();
  for (const id of ["files", "projects", "digests"]) document.querySelector("#" + id).hidden = isChild();
  document.querySelector("#features").hidden = !managesHome() || !onMac;
  if (!onMac) document.querySelector("#projects").hidden = true;
  document.querySelector("#rules").hidden = !isChild();
  document.querySelector("#backup").hidden = state.account.role !== "owner" || !onMac;
  offerConnections();
  offerRequests();
}

/// Connections to a person's own accounts. The menu offers them only where this home's server has them, and never to a
/// child, so a build without them shows nothing. Other devices don't ask, because their addresses aren't among those
/// another device may use. Nothing sent names the person: the server knows who is asking.
let connectionsTurn = 0;
async function offerConnections() {
  const button = document.querySelector("#connections"), mine = ++connectionsTurn, id = state.account?.id;
  if (!button) return;
  if (!state.account || isChild() || !onMac) { button.hidden = true; return; }
  const found = await api("GET", "/connections").then((view) => Array.isArray(view?.connections), () => false);
  if (mine === connectionsTurn && state.account?.id === id && !isChild()) button.hidden = !found;
}

/// Leaves the Connections page when this person can't use it any more, so nothing of theirs stays in view.
function loseConnections() {
  connectionsTurn++;
  document.querySelector("#connections").hidden = true;
  openChat(null);
  tell("Connections are no longer available to you.");
}

// Listens on the document, because Safari gives a clicked button no focus and keys then go to the page itself.
document.addEventListener("keydown", (event) => {
  if (!frame?.isConnected || document.querySelector("dialog[open]")) return;
  // Browsers keep Command N for a new window. The key's place is used, because Option changes the letter it types.
  if (event.altKey && !event.metaKey && !event.ctrlKey && !event.shiftKey && event.code === "KeyN") { event.preventDefault(); openMenu(false); openChat(null); }
  if (event.key === "Escape" && frame.classList.contains("open")) { openMenu(false); main.querySelector(".menu")?.focus(); }
});

async function openHome() {
  Object.assign(state, { news: null, chats: [], models: [], gone: null, chat: null, reply: null, drafts: new Map(), asking: questionFiles(), changing: new Map(), shut: new Set(), projects: [], project: null, helpline: null, children: [], guide: null });
  // Before anything can be opened or typed.
  const last = recall();
  list = h("div", { className: "list", role: "group", "aria-label": "Chats" });
  main = h("main");
  search = chatSearch();
  const go = (action) => () => { openMenu(false); action(); };
  frame = h("div", { className: "frame",
    // While the menu is open the page behind it takes no clicks, so they arrive here.
    onclick: (event) => { if (event.target === frame) openMenu(false); } },
    h("button", { type: "button", className: "skip", onclick: () => (main.querySelector("textarea") ?? main.querySelector("h1"))?.focus() }, "Skip to the page"),
    h("nav", { "aria-label": "Main" },
      h("strong", {}, homeName),
      h("details", { id: "where", hidden: true }),
      h("button", { type: "button", id: "project", className: "plain", hidden: true, onclick: go(() => openProject(state.project)) }, "Files, people and settings"),
      h("button", { type: "button", id: "new", title: "Option N", onclick: go(() => openChat(null)) }, "New chat"),
      search.parts,
      list,
      h("div", { className: "foot" },
        h("button", { type: "button", id: "files", className: "plain", onclick: go(openFiles) }, "Files and facts"),
        h("button", { type: "button", id: "projects", className: "plain", onclick: go(openProjects) }, "Projects"),
        h("button", { type: "button", id: "digests", className: "plain", onclick: go(openDigests) }, "Digests", newMark()),
        h("button", { type: "button", id: "connections", className: "plain", hidden: true, onclick: go(openConnections) }, "Connections"),
        h("button", { type: "button", id: "requests", className: "plain", hidden: true, onclick: go(openRequests) }, "Requests"),
        h("p", { id: "manage", className: "quiet" }, "Manage this home"),
        h("button", { type: "button", id: "admin", className: "plain", onclick: go(openAdmin) }, "Providers and models"),
        h("button", { type: "button", id: "people", className: "plain", onclick: go(openPeople) }, "People"),
        h("button", { type: "button", id: "features", className: "plain", onclick: go(openFeatures) }, "Features"),
        h("button", { type: "button", id: "usage", className: "plain", onclick: go(openUsage) }, "Usage and activity"),
        h("button", { type: "button", id: "backup", className: "plain", onclick: go(openBackup) }, "Backup"),
        h("button", { type: "button", id: "rules", className: "plain", onclick: go(openRules) }, "Your rules"),
        h("button", { type: "button", id: "you", className: "plain apart", onclick: go(openYou) }, "Your account"),
        h("button", { type: "button", className: "plain", onclick: leave }, "Sign out " + state.account.name))),
    main);
  root.replaceChildren(frame);
  offerPages();
  lookAfterChildren();
  const turn = opening;
  let chats, models, projects;
  try {
    [chats, models, projects] = await Promise.all([api("GET", "/chats"), api("GET", "/models"), loadProjects()]);
  } catch (error) {
    if (turn === opening && state.account) {
      show("Your chats couldn’t be loaded", null, null, h("div", { className: "scroll" }, trouble(error, openHome)));
    }
    return;
  }
  if (turn !== opening) {
    // Someone already opened a page or sent a question. That stays in view, and a chat they started stays in the list.
    if (!state.account) return;
    state.chats = [...state.chats, ...chats.filter((chat) => !state.chats.some((other) => other.id === chat.id))];
    if (!state.models.length) takeModels(models);
    state.projects = projects;
    forgetDrafts();
    drawProjects();
    drawList(openNow());
    return;
  }
  Object.assign(state, { chats, projects });
  forgetDrafts();
  takeModels(models);
  await readNews().catch(() => {});
  if (turn !== opening || !state.account) return;
  if (!state.models.length && managesHome() && !state.chats.length) await openAdmin();
  else await openChat(chats.some((chat) => chat.id === last.chat) ? last.chat : null, undefined, last.project);
}

/// On a narrow window the menu covers the page, which can't be reached until the menu closes.
function openMenu(open) {
  if (!frame) return;
  frame.classList.toggle("open", open);
  main.inert = open;
  main.querySelector(".menu")?.setAttribute("aria-expanded", String(open));
  if (open) [...frame.querySelectorAll("nav :is(button, summary)")].find((node) => node.checkVisibility()).focus();
}
matchMedia("(max-width: 760px)").addEventListener("change", () => openMenu(false));

function leave() {
  // Kept until the server confirms, so a sign-out that fails can be finished later, even after a restart.
  localStorage.setItem("signingOut", localStorage.getItem("session") ?? "");
  session.end();
  finishLeaving();
}

/// Shows no private content. Signing in is offered only once the server has ended the old session.
async function finishLeaving() {
  const page = (title, ...content) => root.replaceChildren(h("div", { className: "gate", role: "main" }, h("div", {}, h("h1", {}, title), ...content)));
  page("Signing out…");
  try {
    await api("DELETE", "/session", undefined, { ...session.headers(), Authorization: "Bearer " + localStorage.getItem("signingOut") });
  } catch (error) {
    // The device was removed meanwhile, which ended its sessions.
    if (error.status === 401 && !onMac) { localStorage.removeItem("signingOut"); addDevice(); return; }
    const again = h("button", { type: "button", className: "main", onclick: finishLeaving }, "Try again");
    page("Sign-out isn’t finished", h("p", { role: "alert" }, error.message),
      h("p", { className: "quiet" }, "Your chats are hidden in this browser, but the home server hasn’t confirmed that your session has ended."), again);
    again.focus();
    return;
  }
  localStorage.removeItem("signingOut");
  if (linkCode()) await join(linkCode()); else signIn();
}

/// The page or chat in view, for drawing the menu again without opening anything.
const pageNow = () => frame.querySelector("#project[aria-current=page], .foot [aria-current=page]")?.id;
const openNow = () => pageNow() ?? state.chat?.id;

function drawList(current) {
  const row = (chat) => h("button", {
    type: "button", title: chat.title, "aria-current": chat.id === current ? "page" : null,
    onclick: () => { openMenu(false); openChat(chat.id); },
  }, chat.title);
  const group = (title, chats) => chats.length ? [h("h3", {}, title), ...chats.map(row)] : [];
  // Only the chats of the project someone is in, or those in none.
  const here = state.chats.filter((chat) => (chat.project ?? null) === state.project);
  const active = here.filter((chat) => !chat.archived), archived = here.filter((chat) => chat.archived);
  const pinned = active.filter((chat) => chat.pinned), others = active.filter((chat) => !chat.pinned && !chat.folder);
  const folder = (name) => {
    const chats = active.filter((chat) => !chat.pinned && chat.folder === name);
    return h("details", { className: "folder", open: !state.shut.has(name) || chats.some((chat) => chat.id === current),
      ontoggle: (event) => { if (event.target.open) state.shut.delete(name); else state.shut.add(name); } },
    h("summary", {}, `${name} (${chats.length})`), chats.map(row),
    onMac && h("button", { type: "button", className: "edit", "aria-label": `Rename or remove the folder ${name}`, onclick: () => editFolder(name) }, "Rename or remove"));
  };
  const folders = folderNames(here).map(folder);
  const open = list.querySelector("details.archived")?.open || archived.some((chat) => chat.id === current);
  const place = list.scrollTop;
  list.replaceChildren(...group("Pinned", pinned), ...folders, ...pinned.length || folders.length ? group("Chats", others) : others.map(row),
    ...archived.length ? [h("details", { className: "archived", open }, h("summary", {}, `Archived (${archived.length})`), archived.map(row))] : [],
    ...here.length ? [] : [h("p", { className: "quiet" }, state.project ? "Your chats in this project will appear here. Nobody else sees them." : "Your chats will appear here.")]);
  list.scrollTop = place;
  document.title = homeName;
  for (const page of ["new", "project", "files", "projects", "digests", "admin", "people", "usage", "backup", "rules", "you"]) {
    const button = document.getElementById(page);
    if ((current ?? "new") === page) {
      button.setAttribute("aria-current", "page");
      if (current) document.title = button.firstChild.textContent + " · " + homeName;
    } else button.removeAttribute("aria-current");
  }
  offerPages();
}

/// Folders exist as long as a chat is in them. An archived chat keeps its folder for when it is restored.
const folderNames = (chats = state.chats) => [...new Set(chats.map((chat) => chat.folder).filter(Boolean))].sort((a, b) => a.localeCompare(b));

/// A small form over the page. `submit` gets its values, and the window closes once that worked. `after` puts the
/// keyboard back, because what opened the window may have been drawn again.
function ask(title, action, submit, done, after, ...content) {
  const problem = h("p", { className: "bad", role: "alert", hidden: true });
  const save = h("button", { type: "submit", className: "main" }, action);
  const close = () => { dialog.close(); after(); };
  const form = h("form", { onsubmit: async (event) => {
    event.preventDefault();
    let worked = false;
    await run(save, problem, async () => { await submit(Object.fromEntries(new FormData(form))); worked = true; }, done);
    if (worked && dialog.open) close();
  } }, content.flat().filter(Boolean), problem, h("div", { className: "row" }, save, h("button", { type: "button", onclick: close }, "Cancel")));
  const dialog = h("dialog", { className: "small", "aria-label": title, onclose: () => dialog.remove(),
    oncancel: (event) => { event.preventDefault(); close(); } }, h("h2", {}, title), form);
  root.append(dialog);
  dialog.showModal();
  return { dialog, problem, close };
}

/// Without a name a folder goes away, which has a button of its own.
function folderName(text) {
  if (!text.trim()) throw new Error("Enter a folder name.");
  return text;
}
const folderField = (props) => field("Folder name", { name: "name", maxLength: 60, autocomplete: "off", ...props });

function editFolder(name) {
  const take = async (to) => {
    state.chats = await api("PUT", "/folders", { from: name, to });
    if (state.chat) state.chat = state.chats.find((chat) => chat.id === state.chat.id) ?? state.chat;
    drawList(openNow());
  };
  const back = () => (list.querySelector(".folder > summary") ?? document.getElementById("new")).focus();
  const problem = rowProblem(), elsewhere = state.chats.some((chat) => chat.folder === name && (chat.project ?? null) !== state.project);
  const { dialog, close } = ask("Rename or remove a folder", "Save", (values) => take(folderName(values.name)), "Folder renamed.", back,
    folderField({ value: name }), h("p", { className: "quiet" }, "With the name of another folder, the two become one."
      + (elsewhere ? " This also changes the folder with this name in your other projects." : "")),
    sureButton("Remove folder", "Remove it and keep the chats?", problem, async () => { await take(""); close(); }, "Folder removed. Its chats are still here."), problem);
  dialog.querySelector("input").select();
}

function moveChat(chat, change, back) {
  const names = folderNames(), last = names.length + 1;
  const choice = h("select", { name: "choice" }, ["No folder", ...names, "New folder"].map((name, index) => h("option", { value: index }, name)));
  choice.value = chat.folder ? names.indexOf(chat.folder) + 1 : names.length ? 0 : last;
  const name = folderField();
  const show = () => { name.hidden = Number(choice.value) !== last; name.lastChild.disabled = name.hidden; };
  choice.addEventListener("change", show);
  show();
  ask("Move to a folder", "Move", (values) => change({ folder: Number(values.choice) === last ? folderName(values.name) : ["", ...names][values.choice] }), "Chat moved.", back,
    h("label", {}, "Folder", choice), name);
  (name.hidden ? choice : name.lastChild).focus();
}

/// Finds chats by their name or what was said in them. While there are words in the box or a filter is on, results
/// replace the list. In a project it looks only there. Otherwise it looks at every chat.
function chatSearch() {
  const found = h("div", { className: "list found", hidden: true });
  let turn = 0, timer, within = null;
  const place = () => within ? " in " + projectName(within) : "";
  const look = async () => {
    const mine = ++turn, text = input.value.trim(), filter = chosen(), on = Object.keys(filter).length > 0;
    const active = [model, from, to].filter((part) => part.value).length;
    filters.firstChild.textContent = active ? `Filters (${active} on)` : "Filters";
    clear.hidden = !active;
    found.hidden = !(text || on);
    list.hidden = !found.hidden;
    if (found.hidden) { found.replaceChildren(); return; }
    let content;
    try {
      if (from.value && to.value && from.value > to.value) throw new Error("The first day is after the last one.");
      const all = await api("POST", "/chats/search", { text, filter: { ...filter, project: within ?? undefined } });
      const matches = onMac ? all : all.filter((match) => !match.project), others = all.length - matches.length;
      content = matches.length ? [h("p", { className: "quiet", role: "status" }, count(matches.length, "chat") + place()), ...matches.map((match) => h("button", { type: "button", title: match.title,
        onclick: () => { openMenu(false); openChat(match.chat, match.message); } },
      h("span", {}, match.title), h("small", {}, [match.project !== within && projectName(match.project), match.archived && "Archived", match.excerpt].filter(Boolean).join(" · "))))]
        : [h("p", { className: "quiet", role: "status" }, `No chats${place()} ` + (!on ? "have these words." : text ? "have these words with these filters." : "match these filters."))];
      if (others) content.push(h("p", { className: "quiet" }, `${count(others, "more chat")} in projects. Open ${others === 1 ? "it" : "them"} on the Mac where Home runs.`));
    } catch (error) {
      content = [h("p", { className: "bad" }, error.message)];
      if (error.status === 404) readProjects().catch(() => {});
    }
    if (mine === turn) found.replaceChildren(...content);
  };
  const input = h("input", { type: "search", "aria-label": "Search chats", placeholder: "Search chats", maxLength: 500, autocomplete: "off",
    oninput: () => { clearTimeout(timer); timer = setTimeout(look, input.value.trim() ? 250 : 0); },
    onkeydown: (event) => {
      if (event.key !== "Escape" || !input.value) return;
      event.stopPropagation();
      event.preventDefault();
      input.value = "";
      clearTimeout(timer);
      look();
    } });
  /// The day in the person's own time zone. Adding a day also works when the clocks change.
  const start = (value, days = 0) => { const [year, month, day] = value.split("-").map(Number); return new Date(year, month - 1, day + days).getTime() / 1000; };
  const chosen = () => ({ ...model.value ? JSON.parse(model.value) : {}, ...from.value && { after: start(from.value) }, ...to.value && { before: start(to.value, 1) } });
  const model = h("select", { onchange: () => look() }, h("option", { value: "" }, "Any model"));
  const from = h("input", { type: "date", onchange: () => look() }), to = h("input", { type: "date", onchange: () => look() });
  const clear = h("button", { type: "button", hidden: true, onclick: () => {
    model.value = from.value = to.value = "";
    look();
    model.focus();
  } }, "Clear filters");
  /// The models of this person's own chats, also those that can no longer be chosen.
  const offer = () => {
    const now = model.value, models = new Map(state.chats.map((chat) => [JSON.stringify({ provider: chat.providerID, model: chat.model }), `${chatModelName(chat)} · ${chat.providerName}`]));
    if (now && !models.has(now)) models.set(now, model.selectedOptions[0].textContent);
    model.replaceChildren(h("option", { value: "" }, "Any model"), ...[...models].sort((a, b) => a[1].localeCompare(b[1])).map(([value, name]) => h("option", { value }, name)));
    model.value = now;
  };
  const filters = h("details", { className: "filters", ontoggle: () => { if (filters.open) offer(); } }, h("summary", {}, "Filters"),
    h("div", {}, h("label", {}, "Model", model), h("label", {}, "Written from", from), h("label", {}, "Written until", to), clear));
  /// Follows the project someone is in. Results in view stay when one of them is opened, unless someone chose another
  /// project. A search in a project that they can't see any more ends.
  const follow = (always) => {
    const gone = within && !projectName(within);
    if (gone) input.value = model.value = from.value = to.value = "";
    if (always || gone || found.hidden) within = state.project;
    input.placeholder = "Search chats" + place();
    input.setAttribute("aria-label", input.placeholder);
    if (always) again();
  };
  /// Looks once more. What was found before goes at once, because it may no longer be this person's to see.
  const again = () => { clearTimeout(timer); found.replaceChildren(); look(); };
  return { parts: [input, filters, found], follow, again };
}

// Projects

const projectName = (id) => state.projects.find((project) => project.id === id)?.name ?? "";

/// Shows which project someone is in, and lets them go to another one. Without any project there is nothing to choose.
function drawProjects() {
  const where = document.getElementById("where");
  const choice = (id, name) => h("button", { type: "button", className: "plain", title: name, "aria-current": state.project === id ? "true" : null,
    onclick: () => { where.open = false; openMenu(false); goToProject(id); } }, name);
  where.hidden = !state.projects.length;
  where.replaceChildren(h("summary", {}, "Project: " + (projectName(state.project) || "none")),
    h("div", {}, choice(null, "No project"), state.projects.map(({ id, name }) => choice(id, name))));
  document.getElementById("project").hidden = !state.project;
}

/// Opens a new chat there. The list and the search follow.
async function goToProject(id) {
  await openChat(null, undefined, id);
  if (state.project !== id) return;
  search.follow(true);
  say(id ? `You’re in the project ${projectName(id)}.` : "You’re in no project.");
}

/// The page now in view belongs to this project, or to none.
function enter(project) {
  // Files chosen in one project can't be used in another.
  if (state.project !== project) Object.assign(state, { project, asking: questionFiles() });
  kept.set("project", project);
  drawProjects();
  search.follow();
}

/// Children can't be in a project yet, and the server refuses their question.
const loadProjects = async () => isChild() || !onMac ? [] : api("GET", "/projects");

let projectTurn = 0;

/// Reads this person's projects again, because someone else can change them or take this person out of one.
async function readProjects() {
  const turn = ++projectTurn, next = await loadProjects();
  if (turn === projectTurn && state.account) await takeProjects(next);
}

/// `own` is set when this person left or deleted one here, which says so itself.
async function takeProjects(next, own) {
  projectTurn++;
  const before = state.projects, without = (some, others) => some.filter(({ id }) => !others.some((project) => project.id === id));
  if (JSON.stringify(next) === JSON.stringify(before)) return;
  state.projects = next;
  drawProjects();
  search.follow();
  const gone = without(before, next);
  if (gone.length) { await leaveProjects(gone, own); return; }
  // Someone who is let in again gets their chats there back.
  if (!without(next, before).length) return;
  const chats = await api("GET", "/chats");
  if (!state.account) return;
  state.chats = chats;
  drawList(openNow());
}

/// Clears what is here from projects this person can't use any more: the page in view, chats, search results and unsent
/// text. Chats of a deleted project may still be theirs, so the server says which ones are left.
async function leaveProjects(gone, own) {
  const lost = (id) => gone.some((project) => project.id === id), page = pageNow(), chat = state.chat?.id;
  const inView = settled === opening && lost(state.project) && (!page || page === "project");
  let turn = opening;
  if (inView) {
    turn = ++opening;
    hush();
    state.reply?.abort();
    Object.assign(state, { reply: null, chat: null });
    for (const dialog of document.querySelectorAll("dialog[open]")) dialog.close();
    show("One moment…");
  }
  if (lost(state.project)) enter(null);
  state.chats = state.chats.filter((other) => !lost(other.project));
  drawList(openNow());
  search.follow();
  search.again();
  const left = await api("GET", "/chats").catch(() => null);
  if (!state.account) return;
  if (left) state.chats = left;
  forgetDrafts();
  const asked = state.unanswered && JSON.parse(state.unanswered.content);
  if (asked && (lost(asked.project) || asked.chat && !state.chats.some((other) => other.id === asked.chat))) state.unanswered = null;
  if (inView && turn === opening) await openChat(state.chats.some((other) => other.id === chat) ? chat : null); else drawList(openNow());
  if (!own) tell(`${gone.map((project) => project.name).join(", ")} is no longer available to you.`);
}

const manages = (project) => project.members.some((member) => member.id === state.account.id && member.manager);

const openProjects = () => openPage("projects", "Projects", async () => {
  const mine = opening, problem = rowProblem(), holder = h("div", {});
  await readProjects();
  let shown;
  const draw = () => {
    shown = state.projects;
    holder.replaceChildren(shown.length ? h("ul", { className: "files" }, shown.map((project) => h("li", { "data-row": project.id },
      h("button", { type: "button", className: "link", onclick: () => openProject(project.id) }, project.name),
      h("small", {}, (project.members.length === 1 ? "Only you" : `${project.members.length} people`) + (manages(project) ? " · You manage it" : "")))))
      : h("p", { className: "quiet" }, "You aren’t in a project yet."));
  };
  draw();
  refreshPage = async (turn) => {
    if (mine !== turn || turn !== opening || shown === state.projects) return;
    const here = holder.contains(document.activeElement);
    // A name leaves at once when this person can't see its project any more. Anything else waits for the keyboard to move on.
    if (here && shown.every((project) => projectName(project.id))) return;
    draw();
    if (here) main.querySelector("h1").focus();
  };
  const save = h("button", { type: "submit", className: "main" }, "Create project");
  const form = h("form", { className: "panel", onsubmit: (event) => {
    event.preventDefault();
    run(save, problem, async () => {
      const before = state.projects;
      await takeProjects(await api("POST", "/projects", Object.fromEntries(new FormData(form))));
      const made = state.projects.find(({ id }) => !before.some((project) => project.id === id));
      if (made) await openProject(made.id);
    }, "Project created.");
  } }, field("Project name", { name: "name", maxLength: 60, autocomplete: "off" }), problem, h("div", { className: "row" }, save));
  return [h("p", { className: "quiet" }, "A project is a place for a few people of this home, with files and instructions of its own. Only its people can see that it exists. Chats in it stay private to each person."),
    holder, h("section", { className: "section" }, h("h2", {}, "New project"), form)];
});

/// A project's files, people and settings.
function openProject(id) {
  return openPage("project", projectName(id) || "Project", async () => {
    const mine = opening;
    // The name may have changed by then.
    reopen = () => openProject(id);
    let [view, models] = await Promise.all([api("GET", "/files?project=" + id), api("GET", "/models")]);
    const project = () => state.projects.find((other) => other.id === id);
    if (!project()) await readProjects();
    if (!project()) throw new Error("This project doesn’t exist, or you aren’t in it.");
    if (mine === opening) enter(id);
    models = models.filter((model) => model.available);

    const files = h("div", {}), people = h("div", {}), adding = h("div", {}), settings = h("div", {}), search = searchSection(id);
    const sorting = collectionSection(id, (next) => takeFiles(next), () => drawFiles());
    const takeFiles = (next) => { view = next; drawFiles(); };
    // Something new is in no collection yet, so it would be missing from what is shown.
    const takeNew = (next) => { sorting.showAll(); takeFiles(next); };
    const drawFiles = () => {
      const chosen = sorting.offer(view), shown = chosen ? view.files.filter(({ entry }) => chosen.files.includes(entry.id)) : view.files;
      const places = ({ entry }) => view.collections.filter((each) => each !== chosen && each.files.includes(entry.id)).map((each) => each.name).join(", ");
      search.offer(shown, chosen);
      files.replaceChildren(shown.length ? h("ul", { className: "files" }, shown.map((file) => fileRow(file, true, takeFiles, places(file))))
        : h("p", { className: "quiet" }, chosen ? "Nothing is in this collection yet." : "Nothing here yet. Files and facts that anyone in the project adds appear here."));
    };
    /// Each part is drawn again only when it changed, and never under someone's hands.
    const shown = new Map(), typed = new Set();
    for (const holder of [adding, settings]) holder.addEventListener("input", () => typed.add(holder));
    const draw = (now) => {
      const latest = project();
      if (!latest) return;
      const title = main.querySelector("h1");
      if (mine === opening && title && pageNow() === "project") title.textContent = latest.name;
      for (const [holder, data, make] of [[people, latest.members, () => [projectPeople(latest, take(people))]],
        [adding, manages(latest), () => [manages(latest) && addPerson(id, take(people))]],
        [settings, [latest.name, latest.settings, manages(latest)], () => projectSettings(latest, models, take(settings))]]) {
        const next = JSON.stringify(data);
        if (now !== holder && (shown.get(holder) === next || typed.has(holder) || holder.contains(document.activeElement) || holder.querySelector("[data-asking], :disabled"))) continue;
        shown.set(holder, next);
        typed.delete(holder);
        holder.replaceChildren(...make().filter(Boolean));
      }
    };
    /// Shows a change made here. Someone who left or deleted the project is somewhere else by now.
    const take = (holder) => async (next) => { await takeProjects(next, true); draw(holder); };
    drawFiles();
    draw();
    refreshPage = async (turn) => {
      const busy = () => mine !== turn || turn !== opening || sorting.busy() || files.querySelector("[data-asking], :disabled, form") || files.contains(document.activeElement);
      if (mine !== turn || turn !== opening) return;
      draw();
      if (busy()) return;
      const before = view, next = await api("GET", "/files?project=" + id);
      if (!busy() && view === before && JSON.stringify(next) !== JSON.stringify(view)) takeFiles(next);
    };
    return [h("p", { className: "quiet" }, "Everyone in this project can use, add, correct and remove its files and facts. They work only in chats that start here. Your chats here are yours alone."),
      h("div", { className: "row" }, h("button", { type: "button", className: "main", onclick: () => openChat(null) }, "New chat in this project")),
      h("section", { className: "section" }, h("h2", {}, "Files and facts"), sorting.part, search.form, files), uploadSection(false, takeNew, id), factSection(false, takeNew, id),
      h("section", { className: "section" }, h("h2", {}, "People"),
        h("p", { className: "quiet" }, "Managers choose who is here and can delete the project. Someone who leaves or is removed can’t see it, its files or their own chats here. Their chats come back if they do."), people, adding), h("section", { className: "section" }, h("h2", {}, "Settings"), settings)];
  });
}

function projectPeople(project, take) {
  const mayChange = manages(project), path = `/projects/${project.id}/members`;
  const row = (member) => {
    const problem = rowProblem(), isYou = member.id === state.account.id, name = member.name;
    const change = h("button", { type: "button", onclick: () => run(change, problem, async () => take(await api("PUT", `${path}/${member.id}`, { manager: !member.manager })),
      member.manager ? `${name} no longer manages this project.` : `${name} can manage this project now.`) }, member.manager ? "Make member" : "Make manager");
    return h("li", { "data-row": member.id }, h("div", { className: "head" },
      h("div", {}, h("strong", {}, name + (isYou ? " (you)" : "")), h("small", {}, member.manager ? "Manager" : "Member")),
      h("div", { className: "row" }, mayChange && !isYou && change,
        isYou ? sureButton("Leave project", "Leave this project?", problem, async () => take(await api("DELETE", `${path}/${member.id}`)), "You left the project.")
          : mayChange && sureButton("Remove", `Remove ${name}?`, problem, async () => take(await api("DELETE", `${path}/${member.id}`)), `${name} is no longer in this project.`))), problem);
  };
  return h("ul", { className: "files" }, project.members.map(row));
}

function addPerson(project, take) {
  const problem = rowProblem(), add = h("button", { type: "submit", className: "main" }, "Add to project");
  const form = h("form", { className: "panel", onsubmit: (event) => {
    event.preventDefault();
    const { name, manager } = Object.fromEntries(new FormData(form));
    run(add, problem, async () => {
      await take(await api("POST", `/projects/${project}/members`, { name, manager: Boolean(manager) }));
      form.reset();
      form.querySelector("input").focus();
    }, `${name.trim()} is in this project now.`);
  } }, field("Name of someone in this home", { name: "name", maxLength: 60, autocomplete: "off" }),
  h("label", { className: "check" }, h("input", { type: "checkbox", name: "manager" }), "Can manage this project"), problem, h("div", { className: "row" }, add));
  return form;
}

function projectSettings(project, models, take) {
  const { instructions, model } = project.settings, path = "/projects/" + project.id;
  const label = (each) => `${friendly(each.model, each.label)} · ${each.provider}`;
  const now = model && models.findIndex((each) => each.providerID === model.provider && each.model === model.model);
  const about = h("p", { className: "quiet" }, "Sent to the provider with each question here, after this home’s own instructions. The home’s count where the two disagree. Everyone in the project can read them.");
  if (!manages(project)) {
    return [h("h3", {}, "Instructions"), instructions ? h("p", { className: "asked" }, instructions) : h("p", { className: "quiet" }, "None. Someone who manages the project can add them."), instructions && about,
      model && h("p", {}, "Suggested model: " + (now >= 0 ? label(models[now]) : `${friendly(model.model)}, which is no longer available`))];
  }
  const problem = rowProblem(), other = rowProblem(), last = rowProblem();
  const text = h("textarea", { name: "instructions", rows: 5, value: instructions });
  const choice = h("select", { name: "model" }, h("option", { value: "" }, "No suggestion"), now === -1 && h("option", { value: "old" }, `${friendly(model.model)} (no longer available)`),
    models.map((each, index) => h("option", { value: index }, label(each))));
  choice.value = !model ? "" : now === -1 ? "old" : now;
  const save = h("button", { type: "submit", className: "main" }, "Save settings"), rename = h("button", { type: "submit" }, "Rename");
  const name = field("Project name", { name: "name", maxLength: 60, autocomplete: "off", value: project.name });
  return [h("form", { onsubmit: (event) => {
    event.preventDefault();
    const chosen = models[choice.value];
    run(save, problem, async () => take(await api("PUT", path + "/settings", { instructions: text.value,
      model: choice.value === "old" ? model : chosen && { provider: chosen.providerID, model: chosen.model } })), "Settings saved. New questions here will use them.");
  } }, h("label", {}, "Instructions for this project", text), about, h("label", {}, "Suggested model", choice),
  h("p", { className: "quiet" }, "It’s offered first in a new chat here. Everyone can still choose another."), problem, h("div", { className: "row" }, save)),
  h("form", { className: "actions", onsubmit: (event) => {
    event.preventDefault();
    run(rename, other, async () => take(await api("PATCH", path, { name: name.lastChild.value })), "Project renamed.");
  } }, name, other, h("div", { className: "row" }, rename)),
  h("h3", {}, "Delete this project"), h("p", { className: "quiet" }, "Its files and facts are deleted for good. Everyone who is in it now keeps their own chats, outside any project."), last,
  sureButton("Delete project", "Delete its files for good?", last, async () => take(await api("DELETE", path)), "The project was deleted. Your chats from it are still here.")];
}

/// Brings an open page up to date after someone else changed a role or turned off access.
let looking = false, refreshPage = null;
async function lookAgain() {
  if (looking || document.hidden || !state.account) return;
  looking = true;
  try {
    const { id, role } = state.account, turn = opening;
    await checkAccount();
    if (state.account?.id !== id) return;
    // Also when another page was opened meanwhile. The next look only sees that nothing changed since this one.
    if (state.account.role !== role) offerPages();
    lookAfterChildren();
    // An admin may have turned requests on or off meanwhile.
    offerRequests();
    await readProjects();
    if (state.account?.id === id) await readNews();
    if (turn !== opening || state.account?.id !== id) return;
    if (state.account.role === role) {
      // On every page of a child, because the helpline can change on any of them.
      const own = isChild() ? await ownRules() : null;
      if (turn === opening) await refreshPage?.(turn, own);
      return;
    }
    const page = pageNow();
    // A child's page says what the parents can see, so nothing drawn before stays.
    if ((role === "child") !== isChild()) {
      if (page && reopen && !document.getElementById(page).hidden) reopen(); else openChat(page ? null : state.chat?.id ?? null);
      return;
    }
    if (page === "you" && ![...main.querySelectorAll("input")].some((input) => input.value)) openYou();
    else if (page && document.getElementById(page).hidden) openChat(null);
    else await refreshPage?.(turn);
  } catch { /* The server isn't answering. The next action says so. */ } finally { looking = false; }
}

let newsTurn = 0, opened = 0;

/// Results that Home made by itself and that weren't opened yet, for the person who is signed in. With `results` it
/// marks those as opened first.
async function readNews(results) {
  if (!onMac) return;
  // What was asked for before a result was opened would bring its mark back.
  if (opened && !results) return;
  const turn = ++newsTurn;
  if (results) opened++;
  try {
    const next = results ? await api("POST", "/notices/opened", { results: results.map(({ kind, id }) => ({ kind, id })) }) : await api("GET", "/notices");
    if (turn !== newsTurn || !state.account) return;
    const before = state.news, reading = !document.hidden && state.chat ? next.filter((item) => item.chat === state.chat.id) : [];
    state.news = next.filter((item) => !reading.includes(item));
    const fresh = before ? state.news.filter((item) => !before.some((other) => other.kind === item.kind && other.id === item.id)) : [];
    if (fresh.length) tell(fresh.length > 1 ? `${fresh.length} new results in Digests.` : `New in Digests: ${fresh[0].name}.`);
    for (const mark of document.querySelectorAll(".new")) mark.replaceWith(newMark());
    // Its answer is on the screen already.
    if (reading.length && !results) readNews(reading).catch(() => {});
  } finally { if (results) opened--; }
}

const isNew = (kind, id) => state.news?.some((item) => item.kind === kind && item.id === id) === true;

/// How many results are new, in the menu and on the button that opens it.
const newMark = () => h("span", { className: "badge new", hidden: !state.news?.length }, state.news?.length ? ` ${state.news.length} new` : "");

/// Chat titles stay inside the page. A tab title would reach browser history and synced tabs.
function show(title, detail, actions, ...content) {
  // The browser would write out a missing part as the word "null".
  main.replaceChildren(...[heading(title, detail, actions), helpline(), ...content].filter(Boolean));
}

function heading(title, detail, actions) {
  return h("header", {},
    h("button", { type: "button", className: "menu", "aria-expanded": "false", onclick: () => openMenu(true) }, "Menu", newMark()),
    h("div", { className: "title" }, h("h1", { tabIndex: -1 }, title), detail && h("p", { className: "quiet" }, detail)), actions);
}

/// Closes an open menu when something else is pressed, or with Escape. It listens on the document, because Safari may
/// leave the focus outside the menu.
document.addEventListener("click", (event) => {
  for (const menu of document.querySelectorAll("details.more[open]")) if (!menu.contains(event.target)) menu.open = false;
});
document.addEventListener("keydown", (event) => {
  const menu = event.key === "Escape" && document.querySelector("details.more[open]");
  if (menu) { menu.open = false; menu.querySelector("summary").focus(); }
});

// Chat

const brands = { deepseek: "DeepSeek", minimax: "MiniMax", qwq: "QwQ", usdcode: "USD Code", openai: "OpenAI", chatgpt: "ChatGPT", it: "Instruct" };

/// "nvidia/nemotron-3.5-lightning-30b-a3b" reads as "Nemotron 3.5 Lightning 30B A3B". A name from the provider is kept.
function friendly(id, label = id) {
  if (label !== id) return label;
  return id.split("/").pop().split(/[-_:]+/).filter(Boolean).map((word) => brands[word]
    ?? (/^(gpt|glm|oss|vl)[\d.]*$/.test(word) || /^[a-z]?\d+[bm]$/.test(word) || /^a\d+b$/.test(word) ? word.toUpperCase() : word.charAt(0).toUpperCase() + word.slice(1))).join(" ");
}

/// What is known about a model, in the order it is worth trying. The number is its trial on the server.
const standings = {
  1: { word: "Working", className: "good" },
  0: { word: "Not tested", className: "", picker: " (not tested)", about: "It hasn’t answered here yet. Being in the provider’s list doesn’t show that it works for your account." },
  2: { word: "Unavailable", className: "bad", picker: " (unavailable last time)", about: "The provider didn’t offer it to your account when it was last used." },
  3: { word: "Doesn’t work here", className: "bad", picker: " (doesn’t work here)", about: "A test showed that it can’t take the messages Home sends." },
};
const standing = (model) => model.canChat === false ? { word: "Not for chat", className: "", about: "It is made for something else, such as search or speech." } : standings[model.trial];
const usable = (model) => model.trial < 2;

/// Two models that would read the same show their full IDs instead.
function modelName(model) {
  const name = friendly(model.model, model.label);
  return state.models.some((other) => other !== model && other.providerID === model.providerID && friendly(other.model, other.label) === name) ? model.model : name;
}

function chatModelName(chat) {
  const model = state.models.find((model) => model.providerID === chat.providerID && model.model === chat.model);
  return model ? modelName(model) : friendly(chat.model);
}

/// Reads the models that can be chosen. This person's own choice is also sent when it no longer can be, and is kept apart.
function takeModels(models) {
  state.models = models.filter((model) => model.available);
  state.gone = models.find((model) => !model.available) ?? null;
}

let opening = 0;
// The last page that arrived. While it isn't `opening`, another one is on its way.
let settled = 0;
// Opens the current page again. A chat has none.
let reopen = null;

/// Says that a page is on its way, unless it arrives at once. The result takes the message back.
function expect(turn, title) {
  const timer = setTimeout(() => {
    if (turn === opening && state.account) show(title, null, null, h("div", { className: "scroll" }, h("p", { className: "column quiet", role: "status" }, "Opening…")));
  }, 250);
  return () => clearTimeout(timer);
}

/// The new chat that is still opening. The page from before it stays in view until then.
let starting = 0;

/// Sends a question. When its answer was lost, sending the same one again uses the same ID, so the server sends it to
/// the provider only once.
async function sendOnce(question) {
  const content = JSON.stringify(question);
  if (state.unanswered?.content !== content) {
    state.unanswered = { content, id: Array.from(crypto.getRandomValues(new Uint8Array(16)), (byte) => byte.toString(16).padStart(2, "0")).join("") };
  }
  const sent = state.unanswered;
  const chat = await api("POST", "/messages", { ...question, id: sent.id });
  if (state.unanswered === sent) state.unanswered = null;
  return chat;
}

/// `message` is a search result to bring into view. A new chat starts in `project`, or in none.
/// `demo` is the offline demo, when someone chose it for this new chat. It lasts for that chat only, and never in a project.
async function openChat(id, message, project = state.project, demo) {
  let turn = ++opening;
  // A spoken question that started this chat goes on in it.
  if (!id || conversation?.goingTo !== id) hush(); else conversation.goingTo = null;
  const talking = conversation;
  state.reply?.abort();
  state.reply = null;
  reopen = null;
  let saved = null;
  // Without them the page can still ask, and the server decides.
  const rules = isChild() ? ownRules().catch(() => null) : null;
  if (id) {
    const arrived = expect(turn, "Chat");
    try {
      saved = await api("GET", "/chats/" + id);
      // Someone was let into its project, or taken out of it, since the page last asked.
      const within = saved.chat.project;
      if (within && !projectName(within)) await readProjects();
      if (within && !projectName(within)) throw new Error("This chat isn’t available any more.");
    } catch (error) {
      if (turn === opening) hush();
      if (turn === opening && state.account) show("Chat unavailable", null, null, h("div", { className: "scroll" }, trouble(error, () => openChat(id),
        h("button", { type: "button", onclick: () => openChat(null) }, "New chat"))));
      if (error.status === 404) readProjects().catch(() => {});
      return;
    } finally { arrived(); }
  } else if (!demo) {
    // A failed reply may have changed what is known about a model.
    starting = turn;
    const known = () => state.projects.some((other) => other.id === project);
    const models = await api("GET", "/models" + (known() ? "?project=" + project : "")).catch(() => null);
    if (!known()) project = null;
    await rules; // The page isn't there before them either.
    if (starting === turn) starting = 0;
    // A page that stays in view keeps the models its picker was made from.
    if (models && (turn === opening || !state.models.length)) takeModels(models);
  }
  const own = await rules;
  if (turn !== opening || !state.account) return;
  settled = turn;
  state.chat = saved?.chat ?? null;
  if (saved) project = saved.chat.project ?? null;
  enter(project);
  const draft = id ?? newDraft(project);
  // The answer to this question was lost, but the server has it, as the chat shows. Asking it again is a new message.
  const unsure = saved && state.unanswered && JSON.parse(state.unanswered.content);
  if (unsure?.chat === id && unsure.text === saved.messages.findLast((message) => message.role === "user")?.text) state.unanswered = null;
  kept.set("open", id);
  drawList(id);
  const news = state.news?.filter((item) => item.chat && item.chat === id) ?? [];
  if (news.length) readNews(news).catch(() => {});

  const column = h("div", { className: "column" });
  const scroll = h("div", { className: "scroll" }, column);
  const problem = h("p", { className: "bad", role: "alert", hidden: true });
  const input = h("textarea", {
    rows: 1, "aria-label": "Message", placeholder: "Message", maxLength: 200000, value: state.drafts.get(draft) ?? "",
    oninput: () => { setDraft(draft, input.value); fit(); update(); },
    onkeydown: (event) => {
      if (event.key === "Enter" && !event.shiftKey && !event.isComposing) { event.preventDefault(); send(); }
    },
  });
  const fit = () => { input.style.height = "auto"; input.style.height = input.scrollHeight + 2 + "px"; };
  // Turning a phone changes how many lines the text takes.
  let width = 0;
  new ResizeObserver(() => { if (input.clientWidth !== width) { width = input.clientWidth; requestAnimationFrame(fit); } }).observe(input);
  const picker = h("select", { "aria-label": "Model" }, state.models.map((model, index) =>
    h("option", { value: index }, modelName(model) + " · " + model.provider + (standing(model).picker ?? ""))));
  const details = () => { const model = state.models[picker.value]; picker.title = model ? "Model ID: " + model.model : ""; };
  const favorite = state.models.findIndex((model) => model.preferred);
  // The person's own choice comes first, then a model known to answer, then one that hasn't failed.
  // If the choice was turned off or removed, no other one, perhaps from another provider, is put in its place.
  const best = state.gone ? undefined : [state.models[favorite] && usable(state.models[favorite]) ? favorite : -1, state.models.findIndex((model) => model.trial === 1),
    state.models.findIndex(usable)].find((index) => index >= 0);
  // A different model is never put in place of the chosen one without saying so.
  const swapped = best !== undefined && favorite >= 0 && best !== favorite
    && h("p", { className: "quiet swapped" }, `${modelName(state.models[favorite])} didn’t work last time, so ${modelName(state.models[best])} is selected.`);
  // When the choice is gone or every model has failed, sending waits for a deliberate choice.
  if (best === undefined && state.models.length) picker.prepend(h("option", { value: "", disabled: true }, "Choose a model"));
  picker.value = best ?? "";
  details();
  picker.addEventListener("change", () => {
    const model = state.models[picker.value];
    for (const other of state.models) other.preferred = other === model;
    // Remembered for this person in every browser. If it can't be saved, the choice still holds for this chat.
    api("PUT", "/models/preferred", { provider: model.providerID, model: model.model }).catch(() => {});
    if (swapped) swapped.remove();
    if (state.gone) problem.hidden = true;
    state.gone = null;
    details();
    update();
  });
  const button = h("button", { type: "button", className: "main", onclick: () => { if (state.reply) stop(); else send(); } }, "Send");
  const ready = () => input.value.trim() && (state.chat || demo || picker.value !== "") && !about?.adding();
  const update = () => {
    button.textContent = state.reply ? "Stop" : "Send";
    button.disabled = !state.reply && !ready();
    if (talk?.talk) talk.talk.disabled = Boolean(state.reply) || !(state.chat || demo || picker.value !== "");
  };

  const model = () => state.chat && h("span", { title: "Model ID: " + state.chat.model }, [projectName(state.chat.project), chatModelName(state.chat), state.chat.providerName].filter(Boolean).join(" · "));
  const drawHeading = () => {
    main.querySelector(":scope > header")?.replaceWith(heading(state.chat.title, model(), options()));
    // The button that was used is gone, so the keyboard goes on from the menu it was in.
    if (document.activeElement === document.body) main.querySelector(".more > summary")?.focus();
  };
  /// Applies a change to this chat and shows it, without disturbing a reply that is arriving.
  const change = async (values) => {
    const chat = await api("PATCH", "/chats/" + id, values);
    state.chats = state.chats.map((other) => other.id === id ? chat : other);
    if (turn !== opening) { drawList(openNow()); return; }
    state.chat = chat;
    drawList(id);
    if ("archived" in values) openChat(id); else drawHeading();
  };
  const options = () => {
    const act = (values, done) => (event) => run(event.currentTarget, problem, () => change(values), done);
    const { pinned, archived } = state.chat;
    /// Reads the chat again, so what is saved is what the server allows and has now.
    const save = (kind) => async (event) => {
      const menu = event.currentTarget.closest("details");
      await run(event.currentTarget, problem, async () => {
        const { chat, messages } = await api("GET", "/chats/" + id);
        saveFile(new Blob([exports[kind].write(chat, messages)], { type: exports[kind].type }), exportName(chat.title, kind));
      }, "Chat exported.");
      if (!menu.isConnected) return;
      const inside = menu.contains(document.activeElement) || document.activeElement === main.querySelector("h1");
      menu.open = false;
      if (inside) menu.querySelector("summary").focus();
    };
    return h("details", { className: "more" }, h("summary", { "aria-label": "Chat options", title: "Chat options" }, "•••"), h("div", { className: "options" },
      h("button", { type: "button", onclick: rename }, "Rename"),
      !archived && h("button", { type: "button", onclick: act({ pinned: !pinned }, pinned ? "Chat unpinned." : "Chat pinned.") }, pinned ? "Unpin" : "Pin"),
      h("button", { type: "button", onclick: act({ archived: !archived }, archived ? "Chat restored." : "Chat archived. Find it under Archived in the menu.") }, archived ? "Restore" : "Archive"),
      h("button", { type: "button", onclick: (event) => {
        event.currentTarget.closest("details").open = false;
        moveChat(state.chat, change, () => main.querySelector(".more > summary")?.focus());
      } }, "Move to folder"),
      h("button", { type: "button", onclick: save("md") }, "Export as Markdown"),
      h("button", { type: "button", onclick: save("json") }, "Export as JSON"),
      (!isChild() || own?.rules.deletesChats) && sureButton("Delete", "Delete for good?", problem, async () => {
        await api("DELETE", "/chats/" + id);
        setDraft(id, "");
        state.chats = state.chats.filter((chat) => chat.id !== id);
        if (turn === opening) openChat(null); else drawList(openNow());
      }, "Chat deleted.")));
  };
  const rename = () => {
    const wrong = h("p", { className: "bad", role: "alert", hidden: true });
    const name = h("input", { name: "title", "aria-label": "Chat name", required: true, maxLength: 100, value: state.chat.title });
    const save = h("button", { type: "submit", className: "main" }, "Save");
    const form = h("form", { className: "rename", onsubmit: (event) => {
      event.preventDefault();
      run(save, wrong, () => change({ title: name.value }), "Chat renamed.");
    }, onkeydown: (event) => { if (event.key === "Escape") { event.stopPropagation(); drawHeading(); } } },
    name, save, h("button", { type: "button", onclick: drawHeading }, "Cancel"), wrong);
    main.querySelector(":scope > header").replaceChildren(form);
    name.focus();
    name.select();
  };
  const fail = (error) => { problem.textContent = error.message; problem.hidden = false; };

  const lost = saved && saved.files.length < saved.chat.files.length;
  const about = demo || saved?.chat.demo || isChild() ? null : filePicker(turn, project, saved, problem);
  drawFiles = () => { about?.draw(); update(); };
  const templates = templatePicker(turn, input, () => { setDraft(draft, input.value); fit(); update(); });
  const adder = addMenu([about, onMac && !isChild() && templates]);
  if (about) about.opener = adder.button;
  const seat = { turn, place: h("div", { className: "talking" }), send: (text) => send(text) };
  const talk = listener(turn, input, () => { setDraft(draft, input.value); fit(); update(); }, seat);
  const closed = (...content) => h("div", { className: "compose" }, h("div", { className: "column" }, problem, h("p", { className: "quiet" }, ...content)));
  let compose, limits = null;
  if (saved?.chat.archived) {
    compose = closed("This chat is archived. ", h("button", { type: "button", onclick: (event) => run(event.currentTarget, problem, () => change({ archived: false })) }, "Restore to continue"));
  } else if (lost) {
    compose = closed("A file or fact this chat asks about was removed, so it can’t be continued. Start a new chat to go on.");
  } else if (saved && !saved.available) {
    compose = closed("This chat’s model is no longer available. Start a new chat to continue.");
  } else if (!saved && !demo && !state.models.length) {
    compose = null;
    // A parent may be choosing one right now.
    if (isChild()) refreshPage = async (now) => {
      if (now !== turn || now !== opening || !(await api("GET", "/models")).length) return;
      if (now === opening) openChat(null);
    };
  } else {
    const box = seat.box = h("div", { className: "column box" }, !isChild() && problem, !state.chat && !demo && swapped, seat.place, h("div", { className: "words" }, adder?.button, input, talk?.button, talk?.talk),
      adder?.panel, about?.names, about?.panel, templates.panel, talk?.panel,
      h("div", { className: "row" }, h("div", { className: "row choices" }, !state.chat && !demo && picker), button));
    if (about) about.takeFrom(input, scroll, box);
    // The box goes away while a child can't ask, so what went wrong stays outside it.
    if (isChild()) limits = childLimits(id, own, box, problem, (item) => send(item.question, item.id));
    compose = h("div", { className: "compose" }, limits && h("div", { className: "column limits" }, limits.panel, problem), box);
    if (limits) refreshPage = (now, rules) => { if (now === turn) limits.take(rules); };
  }

  const atEnd = () => scroll.scrollHeight - scroll.scrollTop - scroll.clientHeight < 80;
  const toEnd = () => { scroll.scrollTop = scroll.scrollHeight; };

  /// Sends what is in the message box, or an earlier question that someone chose to send again. `allowed` is a parent's yes to it.
  /// `earlierPhotos` are the IDs of those that went with the earlier question.
  const send = async (earlier, allowed, earlierPhotos) => {
    const text = earlier ?? input.value.trim();
    if (state.reply) return;
    if (text && about?.adding()) { fail(new Error("A file is still being added. Send your question when it’s there.")); conversation?.failed(problem.textContent); return; }
    if (!(earlier || ready())) return;
    problem.hidden = true;
    // A question asked here while another new chat is opening keeps this one in view.
    if (!id && starting && starting === opening) settled = turn = ++opening;
    const waiting = new AbortController();
    state.reply = waiting;
    button.disabled = true;
    input.readOnly = !earlier; // So nothing typed meanwhile is lost with the sent text.
    const model = demo ? { providerID: demo.provider, model: demo.model } : state.models[picker.value];
    const question = {
      chat: state.chat?.id, project: state.chat ? undefined : project ?? undefined, provider: model?.providerID, model: model?.model, text, allowed,
      timeZone: Intl.DateTimeFormat().resolvedOptions().timeZone, files: about?.chosen(),
    };
    const files = about?.now(), photos = earlier === undefined ? about?.photos() ?? [] : [];
    // Another page opened meanwhile doesn't offer the question again, unless sending it fails. The tab keeps it until
    // the server has it, so a reload in between doesn't lose it.
    const drafts = state.drafts;
    if (!earlier) drafts.delete(draft);
    try {
      if (earlierPhotos) photos.push(...await savedPhotos(earlierPhotos));
      if (photos.length) question.photos = photos.map(({ url }) => url.split(",")[1]);
      const chat = await sendOnce(question);
      if (!earlier) {
        // Something typed meanwhile stays.
        if (input.value.trim() === text) input.value = "";
        if (!drafts.has(draft)) setDraft(draft, "");
      }
      about?.sent(files, photos);
      state.chats = [chat, ...state.chats.filter((other) => other.id !== chat.id)];
      if (turn !== opening) { drawList(openNow()); return; }
      if (!state.chat) { if (conversation) conversation.goingTo = chat.id; openChat(chat.id); return; }
      drawList(chat.id);
      fit();
      clearRetry();
      column.append(bubble({ role: "user", text, photos }));
      follow(chat.id, waiting);
    } catch (error) {
      if (drafts !== state.drafts) return;
      const back = !earlier && !drafts.get(draft);
      if (back) setDraft(draft, text);
      if (error.status === 404 && project) readProjects().catch(() => {});
      if (turn !== opening) {
        // The same chat was opened again without the question, so it's drawn once more with it.
        if (back && !starting && (openNow() ?? newDraft(state.project)) === draft) openChat(id);
        return;
      }
      state.reply = null;
      fail(error);
      update();
      limits?.look();
      conversation?.failed(error.message);
    } finally { input.readOnly = false; }
  };

  const stop = () => api("POST", `/chats/${state.chat.id}/stop`, {}).catch(fail);

  const follow = async (chat, connection) => {
    state.reply = connection;
    update();
    const holder = bubble({ role: "assistant", text: "", state: "pending" });
    column.append(holder);
    toEnd();
    limits?.look();
    let text = "", ending = null, due = false;
    const draw = () => {
      due = false;
      if (ending || turn !== opening) return;
      const stay = atEnd();
      if (text) holder.replaceChildren(...markdown(text));
      if (stay) toEnd();
    };
    try {
      const response = await fetch(`/api/chats/${chat}/reply`, { signal: connection.signal, headers: session.headers() });
      if (response.status === 200) {
        const reader = response.body.pipeThrough(new TextDecoderStream()).getReader();
        let buffer = "";
        for (;;) {
          const { done, value } = await reader.read();
          if (done) break;
          buffer += value;
          const events = buffer.split("\n\n");
          buffer = events.pop();
          for (const event of events) {
            const update = JSON.parse(event.slice(6));
            if (update.state) ending = update; else text += update.text;
          }
          if (!due) { due = true; requestAnimationFrame(draw); }
        }
      }
    } catch { /* The saved chat below shows what happened. */ }
    if (turn !== opening) return;
    if (!ending) {
      // Finished before this page connected, or the connection dropped.
      try {
        const last = (await api("GET", "/chats/" + chat)).messages.at(-1);
        if (turn !== opening) return;
        ending = last.state === "pending"
          ? { state: "failed", note: "The connection dropped. The reply may still be arriving.", unknown: true }
          : { state: last.state, note: last.note, usage: last.usage };
        text = last.text || text;
      } catch (error) { ending = { state: "failed", note: error.message, unknown: true }; }
    }
    // Turning off someone's access stops their reply.
    if (ending.state === "stopped") await checkAccount().catch(() => {});
    // So does taking them out of its project, and then the chat can't be read either.
    if (ending.state !== "done" && project) await readProjects().catch(() => {});
    let citations;
    if (saved?.files.length) citations = await api("GET", "/chats/" + chat).then((latest) => latest.messages.at(-1).citations, () => undefined);
    if (turn !== opening) return;
    const stay = atEnd();
    holder.replaceWith(bubble({ role: "assistant", text, state: ending.state, note: ending.note, citations, usage: ending.usage }));
    say(["done", "held"].includes(ending.state) ? "The reply is finished." : ending.note);
    if (ending.unknown) showReload();
    else if (!["done", "held"].includes(ending.state)) {
      const latest = await api("GET", "/chats/" + chat).catch(() => null);
      if (turn !== opening) return;
      showRetry(latest?.messages.at(-2), latest?.notFound);
    }
    if (stay) toEnd();
    state.reply = null;
    update();
    limits?.look();
    conversation?.answered({ state: ending.state, text, note: ending.note });
  };

  const next = (...content) => column.append(h("div", { className: "next", "data-retry": "" }, ...content));
  /// The reply may still finish on the home Mac, so sending again isn't offered yet.
  const showReload = () => next(h("button", { type: "button", onclick: () => openChat(id) }, "Check for the reply"));

  /// What someone can do about a question without a full answer. Nothing is sent until they choose to.
  const showRetry = (asked, notFound) => {
    const question = asked?.text;
    if (!question || saved.chat.archived) return;
    const place = (chat, text) => { // Never replaces other unsent text.
      const written = state.drafts.get(chat)?.trim();
      if (written && written !== text) throw new Error(chat === id ? "Send or clear what you’ve written first." : "Your new chat already has unsent text. Send or clear it first.");
      setDraft(chat, text);
    };
    const attempt = (action) => (event) => run(event.currentTarget, problem, async () => {
      const photos = asked.photos ? await savedPhotos(asked.photos) : [];
      if (turn === opening) action(photos);
    });
    const open = saved.available && !lost;
    next(h("div", { className: "row" },
      open && !notFound && h("button", { type: "button", onclick: () => send(question, undefined, asked.photos) }, "Send again"),
      open && h("button", { type: "button", onclick: attempt((photos) => {
        place(id, question);
        about?.putBack(photos);
        input.value = question;
        fit();
        update();
        input.focus();
      }) }, "Edit question"),
      h("button", { type: "button", onclick: attempt((photos) => {
        place(newDraft(project), question);
        // From the demo it goes to the demo again, never to a provider without being asked.
        if (saved.chat.demo) { openDemo().catch(fail); return; }
        state.asking = { ...questionFiles(lost ? [] : saved.files), photos };
        openChat(null);
      }) }, notFound ? "New chat with another model" : "Ask in a new chat")),
    open && !notFound && !saved.chat.demo && h("p", { className: "quiet" }, isChild() ? "Sending again can count as another question." : "Sending again is a new message to the provider, and may be charged."));
  };
  const clearRetry = () => column.querySelectorAll("[data-retry]").forEach((node) => node.remove());

  if (saved) {
    const pending = saved.messages.at(-1)?.state === "pending";
    column.append(...(pending ? saved.messages.slice(0, -1) : saved.messages).map((message) => bubble(message)));
    if (saved.chat.demo) column.prepend(h("p", { className: "quiet about" }, "This is the offline demo. Home writes these replies from a script, and no AI model answers. For real answers, start a new chat and choose a model."));
    // Where questions can still be asked, the names are above Send.
    if (saved.files.length && !compose.contains(input)) column.prepend(h("p", { className: "quiet about" }, "This chat asks about ", saved.files.flatMap(({ entry }, index) =>
      [index > 0 && ", ", h("button", { type: "button", className: "link", onclick: () => openReader(entry.id) }, entry.title)]), "."));
    if (["failed", "stopped"].includes(saved.messages.at(-1)?.state)) showRetry(saved.messages.at(-2), saved.notFound && saved.messages.at(-1).state === "failed");
    show(state.chat.title, model(), options(), scroll, compose);
    const match = message && column.querySelector(`[data-id="${Number(message)}"]`);
    if (match) { match.scrollIntoView({ block: "center" }); match.classList.add("match"); } else toEnd();
    if (pending) follow(id, new AbortController());
  } else if (demo) {
    column.append(h("div", {}, h("h2", {}, demo.name), h("p", { className: "quiet" }, demo.about),
      h("p", { className: "quiet" }, "It can’t read files. It’s for this chat only, and your next new chat starts as usual."),
      h("button", { type: "button", onclick: () => openChat(null) }, "Leave the demo")));
    column.classList.add("empty");
    show("New chat", demo.name, null, scroll, compose);
  } else {
    const noDemo = h("p", { className: "bad", role: "alert", hidden: true });
    const suggested = state.projects.find((other) => other.id === project)?.settings.model;
    if (state.models.length && state.gone) problem.textContent = `${modelName(state.gone)}, the model ${suggested ? "suggested for this project" : "you chose"}, is no longer available. Choose another one.`;
    else if (state.models.length && best === undefined) problem.replaceChildren("None of the models that are turned on worked when last used. "
      + (managesHome() ? "Turn on another one in Providers and models, or choose one to try again." : `Ask ${isChild() ? "a parent" : "an admin"} to turn on another one, or choose one to try again.`));
    problem.hidden = !problem.textContent;
    const steps = !state.models.length && !project && firstRun(noDemo);
    column.append(h("div", {}, h("h2", {}, state.models.length ? "What would you like to ask?" : "No models yet"),
      isChild() ? childNote() : steps || h("p", { className: "quiet" }, state.models.length ? (project ? "This chat can use the project’s files and instructions. Only you see it. " : "Your chats are saved on the home Mac. ") + "Messages go to the provider of the model you choose."
        : managesHome() ? "Add a provider and turn on a model to start chatting." : "Ask an admin to turn on a model."),
      !steps && !state.models.length && managesHome() && h("button", { type: "button", className: "main", onclick: openAdmin }, "Add a provider"),
      state.models.length > 0 && best === undefined && !state.gone && managesHome() && h("button", { type: "button", onclick: openAdmin }, "Providers and models"),
      !steps && !project && !isChild() && h("div", { className: "try" }, h("button", { type: "button", className: "plain", onclick: (event) => run(event.currentTarget, noDemo, openDemo) }, "Try the offline demo"), noDemo)));
    column.classList.add("empty");
    show("New chat", project && "In the project " + projectName(project), null, scroll, compose);
  }
  fit();
  update();
  if (talking && talking === conversation) {
    const last = saved.messages.at(-1);
    if (!seat.box) { hush(); return; }
    talking.sit(seat);
    if (last.state !== "pending") talking.answered(last);
    return;
  }
  if (matchMedia("(hover: hover)").matches) input.focus();
  // A chat that can't be continued has no message box, and a phone would open its keyboard for one.
  if (document.activeElement === document.body) main.querySelector("h1").focus({ preventScroll: true });
}

/// The owner's first steps on a New chat page while no model is on, or `null` once they hid them in this tab or for
/// anyone else. It chooses nothing and sends nothing: each step is a button the owner presses. Hiding it is kept with
/// the tab's other things for this person, so it lasts through a reload and goes when they sign out.
function firstRun(noDemo) {
  if (state.account?.role !== "owner" || kept.get("first run hidden") === state.account.id) return null;
  const hide = () => {
    kept.set("first run hidden", state.account.id);
    say("First steps hidden. Add a provider and Try the offline demo are still here.");
    openChat(null);
  };
  const label = "first-run-title";
  return h("section", { className: "first-run", "aria-labelledby": label },
    h("h3", { id: label }, "Two ways to start"),
    h("ol", {},
      h("li", {}, h("strong", {}, "Add a provider. "), "Set one up in Providers and models, then turn on a model. Your questions go to that model’s provider, and some providers charge for them.",
        h("div", {}, h("button", { type: "button", className: "main", onclick: openAdmin }, "Add a provider"))),
      h("li", {}, h("strong", {}, "Or look around first. "), "The offline demo answers from a script. It needs no key, and nothing leaves this Mac.",
        h("div", {}, h("button", { type: "button", onclick: (event) => run(event.currentTarget, noDemo, openDemo) }, "Try the offline demo"), noDemo))),
    h("p", { className: "quiet" }, "Home turns on no model and sends nothing until you choose."),
    h("button", { type: "button", className: "plain", onclick: hide }, "Hide these steps"));
}

/// Starts a new chat with the scripted replies. Only a button someone presses leads here, and it isn't remembered.
async function openDemo() {
  const turn = opening, demo = await api("GET", "/demo");
  if (turn === opening && state.account) await openChat(null, undefined, null, demo);
}

function bubble(message) {
  if (message.role === "user") return h("div", { className: "message user", "data-id": message.id }, message.photos?.length > 0 && h("div", { className: "photos" }, message.photos.map(photoButton)), message.text);
  const note = message.note && h("div", { className: "note" + (message.state === "failed" ? " bad" : "") }, message.note);
  const waiting = message.state === "pending" && h("span", { className: "waiting", role: "status" }, "Thinking…");
  const fromHome = message.state === "held" && h("div", { className: "note" }, "Home wrote this, not the AI.");
  const holder = h("div", { className: "message", "data-id": message.id }, message.text ? markdown(message.text) : [], waiting);
  if (message.citations && message.text) holder.append(...cite(holder, message));
  if (note) holder.append(note);
  if (fromHome) holder.append(fromHome);
  if (message.usage) holder.append(h("div", { className: "note used", title: "Tokens are the pieces of words that providers count and charge for." },
    `${message.usage.input.toLocaleString()} tokens read · ${message.usage.output.toLocaleString()} written`));
  if (message.text && !waiting) holder.append(...[copyButton("Copy reply", message.text), readButton(message.text)].filter(Boolean));
  return holder;
}

// Voice

/// Ends what is being recorded or read aloud here. There is never more than one of them.
let hush = () => {};

/// The language of this browser, for what is said and for the voice.
const language = () => navigator.language || "en-US";

/// The words of an answer as someone would read them out: without marks, web addresses and code.
function toSay(text) {
  const page = h("div", {}, markdown(text.replace(/\s*\[S\d+\]/g, "")));
  for (const code of page.querySelectorAll(".code")) code.replaceWith(h("p", {}, "There is code here, which is on the screen."));
  for (const cell of page.querySelectorAll(":is(th, td) + :is(th, td)")) cell.prepend(", ");
  for (const block of page.querySelectorAll("p, li, h3, h4, tr, br")) { block.before("\n"); block.after("\n"); }
  // One sentence at a time, because browsers cut off long texts.
  return page.textContent.replace(/https?:\/\/\S+/g, "a web address").split("\n").flatMap((line) => line.split(/(?<=[.!?…。！？।])\s+/))
    .map((part) => part.trim()).filter((part) => /[\p{L}\p{N}]/u.test(part));
}

/// A voice of this device itself. Some browsers also have voices that send the text to their maker, and those are left out.
async function ownVoice() {
  const all = () => speechSynthesis.getVoices();
  // The first time, a browser may still be collecting them.
  for (let wait = 0; !all().length && wait < 10; wait++) await new Promise((done) => setTimeout(done, 100));
  const own = all().filter((voice) => voice.localService), wanted = language().toLowerCase();
  const name = (voice) => voice.lang.replace("_", "-").toLowerCase();
  const exact = own.filter((voice) => name(voice) === wanted), near = own.filter((voice) => name(voice).split("-")[0] === wanted.split("-")[0]);
  const fits = exact.length ? exact : near;
  // A Mac also lists joke voices, so the first one isn't good enough.
  return fits.find((voice) => /premium|enhanced/i.test(voice.name)) ?? fits.find((voice) => voice.default)
    ?? fits.find((voice) => /^(Samantha|Daniel|Karen|Moira|Rishi|Tessa)/.test(voice.name)) ?? fits[0];
}

/// Reads a text aloud on this device, and returns what stops it. `ended` is called once, with an error if it didn't work.
function readAloud(text, ended) {
  let over = false;
  const finish = (error) => {
    if (over) return;
    over = true;
    speechSynthesis.cancel();
    ended(error);
  };
  const parts = toSay(text);
  ownVoice().then((voice) => {
    if (over) return;
    if (!voice) throw new Error("This device has no voice for your language");
    const next = () => {
      if (over) return;
      if (!parts.length) { finish(); return; }
      const part = new SpeechSynthesisUtterance(parts.shift());
      part.voice = voice;
      part.lang = voice.lang;
      part.onend = next;
      part.onerror = () => finish(new Error("Couldn’t read this aloud"));
      speechSynthesis.speak(part);
    };
    next();
  }).catch(finish);
  return () => finish();
}

function readButton(text) {
  if (!("speechSynthesis" in window)) return null;
  const label = "Read aloud";
  const button = h("button", { type: "button", className: "plain copy", onclick: () => {
    if (button.textContent === "Stop reading") { hush(); return; }
    hush();
    hush = readAloud(text, (error) => {
      hush = () => {};
      button.textContent = error?.message ?? label;
      if (error) { say(error.message); setTimeout(() => { if (button.textContent === error.message) button.textContent = label; }, 4000); }
    });
    button.textContent = "Stop reading";
  } }, label);
  return button;
}
// It goes on after the page is gone in some browsers.
addEventListener("pagehide", () => hush());

/// The sound of a recording, as the server reads it: one channel of 16-bit numbers, 16,000 a second.
async function toSamples(recording) {
  const sound = await new OfflineAudioContext(1, 1, 16000).decodeAudioData(await recording.arrayBuffer());
  const channels = Array.from({ length: sound.numberOfChannels }, (_, index) => sound.getChannelData(index));
  return Int16Array.from(channels[0], (_, at) => Math.max(-1, Math.min(1, channels.reduce((sum, channel) => sum + channel[at], 0) / channels.length)) * 32767);
}

/// What a press of Talk or Dictate allows: recordings go to the home Mac until `end`, and only in the session of that press.
/// Another tab can change the saved session without this one noticing, so what would be sent is compared too.
function permit() {
  const same = session.same(), headers = session.headers(), ending = new AbortController();
  return {
    headers, signal: ending.signal, end: () => ending.abort(),
    /// Throws once the recording may not be used any more.
    check() {
      ending.signal.throwIfAborted();
      same();
      if (JSON.stringify(session.headers()) !== JSON.stringify(headers)) throw new Error("You were signed out before this finished.");
    },
  };
}

/// Sends a recording to the home Mac, which writes it down. The browser's own recognition isn't used, because it can send
/// the sound to the browser's maker.
async function writeDown(recording, allowed) {
  allowed.check();
  const body = await toSamples(recording).catch(() => { throw new Error("This browser couldn’t prepare the recording. Try again."); });
  // Preparing it takes a moment, and someone can have ended it meanwhile.
  allowed.check();
  const response = await fetch("/api/voice/text?language=" + encodeURIComponent(language()), { method: "POST", body, signal: allowed.signal,
    headers: { ...allowed.headers, "Content-Type": "application/octet-stream" } }).catch(() => { throw new Error(silent); });
  const data = await response.json().catch(() => null);
  allowed.check();
  if (response.status === 401 && state.account) signedOut();
  if (!response.ok) throw new Error(data?.error ?? "The home Mac couldn’t write this down. Try again.");
  return data.text;
}

/// Records an open microphone until it is stopped, which gives the recording.
function record(stream) {
  const recorder = new MediaRecorder(stream), parts = [];
  recorder.ondataavailable = (event) => parts.push(event.data);
  const stopped = new Promise((done) => { recorder.onstop = () => done(new Blob(parts, { type: recorder.mimeType })); });
  recorder.start();
  // It stops by itself when the microphone is turned off.
  return () => { if (recorder.state !== "inactive") recorder.stop(); return stopped; };
}

const microphoneTroubles = {
  NotAllowedError: "This browser may not use the microphone. Allow it for this page in the browser’s settings, and for the browser in the device’s privacy settings.",
  NotFoundError: "No microphone was found on this device.",
  NotReadableError: "The microphone is in use by another app.",
};

/// The button that turns speech into text in the message box. Nothing is sent to an AI until the person sends it.
/// Null where a browser allows no microphone, which includes every page of another device without an encrypted connection.
function listener(turn, input, changed, seat) {
  if (!navigator.mediaDevices?.getUserMedia || !window.MediaRecorder || !window.OfflineAudioContext) return null;
  const panel = h("div", { className: "picker", hidden: true });
  const button = h("button", { type: "button", title: "Say your message", onclick: () => finish ? finish() : listen() }, "Dictate");
  let finish = null;
  const show = (...content) => { panel.hidden = !content.length; panel.replaceChildren(...content); };
  const trouble = (text) => show(h("p", { className: "bad", role: "alert" }, text));

  const listen = async () => {
    hush();
    const allowed = permit();
    let over = false, stream, timer;
    const release = () => {
      clearInterval(timer);
      for (const track of stream?.getTracks() ?? []) track.stop();
    };
    const end = () => {
      if (over) return;
      over = true;
      allowed.end();
      release();
      hush = () => {};
      finish = null;
      button.textContent = "Dictate";
      button.classList.remove("main");
      button.disabled = false;
      show();
    };
    // Whatever else starts, or another page, ends this without a trace.
    hush = end;
    button.disabled = true;
    try {
      const { standing, problem, seconds: longest } = await api("GET", "/voice?language=" + encodeURIComponent(language()));
      if (over) return;
      if (standing !== "ready") { end(); getReady(standing, problem); return; }
      stream = await navigator.mediaDevices.getUserMedia({ audio: true });
      if (over) { release(); return; }
      const stop = record(stream), time = h("span", { "aria-hidden": "true" }, "0:00"), started = Date.now();
      const done = new Promise((resolve) => { finish = resolve; });
      timer = setInterval(() => {
        const seconds = Math.floor((Date.now() - started) / 1000);
        time.textContent = `${Math.floor(seconds / 60)}:${String(seconds % 60).padStart(2, "0")}`;
        if (seconds >= longest) finish?.();
      }, 250);
      button.textContent = "Done";
      button.classList.add("main");
      button.disabled = false;
      show(h("div", { className: "row" }, h("p", {}, h("span", { role: "status" }, "Listening… "), time),
        h("button", { type: "button", className: "plain", onclick: () => { end(); button.focus(); } }, "Cancel")));
      await done;
      finish = null;
      button.disabled = true;
      const recording = await stop();
      release();
      if (over) return;
      show(h("p", { className: "quiet", role: "status" }, "Writing it down…"));
      const text = await writeDown(recording, allowed);
      if (over || turn !== opening) return;
      end();
      if (!text) { trouble("Home didn’t hear any words. Try again, closer to the microphone."); button.focus(); return; }
      input.value = [input.value.trimEnd(), text].filter(Boolean).join(" ");
      changed();
      input.focus();
      input.setSelectionRange(input.value.length, input.value.length);
      say("Your words are in the message box. Send them when they’re right.");
    } catch (error) {
      if (over) return;
      end();
      trouble(microphoneTroubles[error.name] ?? error.message);
      button.focus();
    }
  };

  /// Speech has to be made ready once on the Mac, by an admin there.
  const getReady = (standing, reason, name = "Dictate", back = button) => {
    if (turn !== opening) return;
    if (standing === "unsupported") { trouble("The home Mac can’t write down speech in this browser’s language. On the Mac, check that Dictation is on for it in System Settings, Keyboard."); return; }
    if (standing === "refused") { trouble(`macOS doesn’t let Home write down speech. On the Mac, open System Settings, Privacy & Security, Speech Recognition, and allow ${homeName}.`); return; }
    if (standing === "preparing") {
      show(h("p", { role: "status" }, "The Mac is getting ready to listen. This can take a few minutes."));
      setTimeout(async () => {
        if (turn !== opening || panel.hidden || !panel.querySelector("[role=status]")) return;
        const now = await api("GET", "/voice?language=" + encodeURIComponent(language())).catch(() => ({ standing: "preparing" }));
        if (turn !== opening || panel.hidden) return;
        if (now.standing === "ready") show(h("p", { role: "status" }, `Ready. Press ${name} and say your message.`)); else getReady(now.standing, now.problem, name, back);
      }, 2000);
      return;
    }
    if (!managesHome() || !onMac) { trouble(`Speech isn’t set up yet. ${managesHome() ? "Press" : "Ask an admin to press"} ${name} once on the Mac where Home runs.`); return; }
    const problem = h("p", { className: "bad", role: "alert", hidden: !reason }, `That didn’t work. Check the Mac’s internet connection and try again. (${reason})`);
    const go = h("button", { type: "button", className: "main", onclick: () => run(go, problem, async () => {
      const now = await api("POST", "/admin/voice", { language: language() });
      if (now.standing === "ready") show(h("p", { role: "status" }, `Ready. Press ${name} and say your message.`)); else getReady(now.standing, now.problem, name, back);
    }) }, "Get it ready");
    show(h("p", {}, "The Mac has to get ready to listen first. It may download Apple’s speech model for your language, or ask for your permission. After that it works without the internet, and the sound never leaves this Mac."), problem,
      h("div", { className: "row" }, go, h("button", { type: "button", onclick: () => { show(); back.focus(); } }, "Not now")));
    go.focus();
  };

  const talk = "speechSynthesis" in window && h("button", { type: "button", title: "Talk without typing", onclick: async () => {
    hush();
    // Some browsers read aloud later only if a press started it once.
    speechSynthesis.speak(new SpeechSynthesisUtterance(""));
    // The same goes for measuring how loud someone is, and waiting for it could take forever.
    const sound = new AudioContext();
    sound.resume().catch(() => {});
    let left = false;
    hush = () => { left = true; };
    talk.disabled = true;
    try {
      const { standing, problem } = await api("GET", "/voice?language=" + encodeURIComponent(language()));
      if (left) { sound.close(); return; }
      hush = () => {};
      show();
      if (standing === "ready") converse(seat, sound); else { sound.close(); getReady(standing, problem, "Talk", talk); }
    } catch (error) {
      sound.close();
      if (!left) trouble(error.message);
    } finally { talk.disabled = false; }
  } }, "Talk");
  return { panel, button, talk };
}

/// The spoken conversation that is going on, if there is one: Home listens, sends what was said, reads the answer aloud
/// and listens again. It stays when its first question turns a new chat into a saved one, and ends with any other page.
let conversation = null;

/// `seat` is the message box it takes the place of: `turn`, `box`, `place` for what is shown, and `send`.
function converse(seat, sound) {
  let over = false, stream = null, stopReading = null, timer = null, step = 0, unheard = 0;
  const meter = sound.createAnalyser(), allowed = permit();
  const release = () => {
    clearInterval(timer);
    stopReading?.();
    stopReading = null;
    for (const track of stream?.getTracks() ?? []) track.stop();
    stream = null;
  };
  const end = () => {
    if (over) return;
    over = true;
    allowed.end();
    conversation = null;
    hush = () => {};
    release();
    sound.close();
    seat.box.classList.remove("hands");
    seat.place.replaceChildren();
  };
  hush = end;

  /// Shows where the conversation is. Whatever was waited for before counts no longer, which the returned function tells.
  const show = (words, action, act) => {
    const now = ++step, held = seat.place.contains(document.activeElement) || document.activeElement === document.body || !seat.box.classList.contains("hands");
    seat.box.classList.add("hands");
    const go = action && h("button", { type: "button", className: "main", onclick: act }, action);
    const leave = h("button", { type: "button", onclick: () => { end(); if (matchMedia("(hover: hover)").matches) seat.box.querySelector("textarea").focus(); } }, "End");
    seat.place.replaceChildren(h("p", { role: "status" }, words), h("div", { className: "row" }, go, leave));
    if (held) (go || leave).focus({ preventScroll: true });
    return () => !over && now === step;
  };
  const pause = (words) => { release(); show(words, "Speak again", listen); };

  const read = (text, next) => {
    // The microphone is off, or Home would answer itself.
    const here = show("Answering…", "Stop and speak", () => stopReading?.());
    const stop = readAloud(text, (error) => {
      stopReading = null;
      if (!here()) return;
      if (error) pause(error.message + "."); else next();
    });
    stopReading = stop;
  };

  async function listen() {
    // A child's time can end meanwhile, and the message box goes away then.
    if (seat.box.hidden) { end(); return; }
    try {
      const starting = show("One moment…");
      if (!stream) {
        const found = await navigator.mediaDevices.getUserMedia({ audio: true });
        if (!starting()) { for (const track of found.getTracks()) track.stop(); return; }
        stream = found;
        sound.createMediaStreamSource(stream).connect(meter);
      }
      for (const track of stream.getTracks()) track.enabled = true;
      const stop = record(stream);
      let finish;
      const spoke = new Promise((done) => { finish = done; });
      const listening = show("Listening…", "I’m done", () => finish(true));
      watch(finish);
      const heard = await spoke;
      clearInterval(timer);
      if (!listening()) return;
      if (!heard) { pause("I didn’t hear anything."); return; }
      const writing = show("Writing it down…"), recording = await stop();
      // Off while Home works, though the browser may go on showing the microphone.
      for (const track of stream?.getTracks() ?? []) track.enabled = false;
      const text = await writeDown(recording, allowed);
      if (!writing()) return;
      if (!text) {
        if (++unheard < 3) listen(); else { unheard = 0; pause("I didn’t hear any words."); }
        return;
      }
      unheard = 0;
      show("Thinking…");
      await seat.send(text);
    } catch (error) { if (!over) pause(microphoneTroubles[error.name] ?? error.message); }
  }

  /// Calls `finish` with true once someone has spoken and then been quiet for a while, or with false if nobody speaks.
  const watch = (finish) => {
    const levels = new Float32Array(meter.fftSize), started = Date.now();
    let last = started, background = 0.015, loud = 0, quiet = 0;
    clearInterval(timer);
    timer = setInterval(() => {
      if (seat.box.hidden) { end(); return; }
      const now = Date.now(), passed = now - last;
      last = now;
      meter.getFloatTimeDomainData(levels);
      const level = Math.sqrt(levels.reduce((sum, value) => sum + value * value, 0) / levels.length);
      // Follows the quietest sound, and rises only slowly, so a long sentence doesn't become the background.
      background = Math.min(0.015, level, background * 1.002);
      if (level > Math.max(0.01, background * 3)) { loud += passed; quiet = 0; } else quiet += passed;
      if (loud >= 250 && quiet >= 1600 || now - started >= 120000) finish(loud >= 250); else if (loud < 250 && now - started >= 20000) finish(false);
    }, 50);
  };

  conversation = {
    /// The chat whose page takes this conversation over when it opens.
    goingTo: null,
    sit(next) {
      seat = next;
      show("Thinking…");
    },
    answered({ state: how, text, note }) {
      if (["done", "held"].includes(how) && text) read(text, listen); else this.failed(note || "The answer didn’t arrive.");
    },
    /// Said too, for someone who doesn't read.
    failed(words) { read(words, () => pause(words)); },
  };
  listen();
}

// A child's account

/// Reads the rules that this child can see, and the helpline if the parents turned one on.
async function ownRules() {
  const own = await api("GET", "/rules");
  state.helpline = own.rules?.helpline ?? null;
  const shown = main.querySelector(":scope > .helpline"), next = helpline();
  if (shown?.textContent !== next?.textContent) {
    shown?.remove();
    if (next) main.querySelector(":scope > header")?.after(next);
  }
  return own;
}

/// A setting of the parents that starts off. Without it, the page names no helpline.
function helpline() {
  if (!isChild() || !state.helpline) return null;
  const { name, contact } = state.helpline;
  return h("aside", { className: "helpline", "aria-label": "Helpline" }, `Need help? You can contact ${name}: `, withNumbers(contact));
}

/// A parent's words for how to reach someone, with the numbers in them ready to call.
const withNumbers = (text) => text.split(/(\+?\d[\d\s().-]*\d)/).map((part, index) => index % 2 ? h("a", { href: "tel:" + part.replace(/[^+\d]/g, "") }, part) : part);

/// What a child reads before the first question.
const childNote = () => [h("p", {}, "Your parents can read your chats. ", h("button", { type: "button", className: "link", onclick: openRules }, "More about that")),
  h("p", { className: "quiet" }, state.models.length ? "You’re talking with an AI. It isn’t a person, and it can be wrong. Don’t tell it your full name, address, school or passwords."
    : "Ask a parent to choose a model for you.")];

const clock = (date) => new Date(date).toLocaleTimeString(undefined, { hour: "numeric", minute: "2-digit" });

/// "at 7:00 AM", "tomorrow at 7:00 AM" or "on Monday at 7:00 AM".
function whenNext(date) {
  const days = Math.round((new Date(date).setHours(0, 0, 0, 0) - new Date().setHours(0, 0, 0, 0)) / 86_400_000);
  return (days < 1 ? "" : days === 1 ? "tomorrow " : `on ${new Date(date).toLocaleDateString(undefined, { weekday: "long" })} `) + "at " + clock(date);
}

/// How things stand, in a sentence. Nothing when no limit is set.
function timeWords({ state, messagesLeft, minutesLeft, opens, extraUntil }) {
  if (state === "paused") return "A parent paused your chats for now. You can still read your earlier ones.";
  if (state === "closed") return "It isn’t time for new questions now." + (opens ? ` You can ask again ${whenNext(opens)}.` : "");
  if (state === "used") return "That’s all for today.";
  if (extraUntil) return `A parent gave you more time, until ${clock(extraUntil)}.`;
  const left = [messagesLeft !== undefined && count(messagesLeft, "question"), minutesLeft !== undefined && `about ${count(minutesLeft, "minute")}`].filter(Boolean);
  return left.length ? `You have ${left.join(" and ")} left today.` : "";
}

/// Asks the parents, once. `take` gets the rules as they are then.
function moreTime(time, problem, take) {
  if (time.state === "paused") return null;
  if (time.asked) return h("p", { role: "status" }, "You asked for more time. A parent hasn’t answered yet.");
  const ask = h("button", { type: "button", onclick: () => run(ask, problem, async () => take(await api("POST", "/rules/more-time", {})), "Your parents can see that you asked.") }, "Ask for more time");
  return ask;
}

/// Above the message box: how much is left, or why it isn't there, and what a parent allowed since.
function childLimits(chat, own, box, problem, ask) {
  const panel = h("div", {});
  let shown = null;
  const take = (next) => {
    // A question that was the day's last can still be stopped, so the box stays until its reply is there.
    const content = JSON.stringify([next, Boolean(state.reply)]);
    if (!next?.time || content === shown) return;
    // Someone who can't ask any more keeps the keyboard's place.
    const held = box.contains(document.activeElement) || panel.contains(document.activeElement);
    shown = content;
    const open = next.time.state === "open", words = timeWords(next.time);
    box.hidden = !open && !state.reply;
    if (!open) problem.hidden = true;
    const allowed = open && !state.reply ? next.rules.allowed.filter((item) => chat ? item.chat === chat : state.chats.some((other) => other.id === item.chat && !other.archived)) : [];
    panel.replaceChildren(...[
      ...allowed.map((item) => h("div", { className: "panel" }, h("p", {}, `A parent said yes to your question: “${item.question}”`), h("div", { className: "row" }, chat
        ? h("button", { type: "button", className: "main", onclick: () => ask(item) }, "Ask it now")
        : h("button", { type: "button", className: "main", onclick: () => openChat(item.chat) }, "Go to that chat")))),
      words && h("p", { className: open ? "quiet" : "", role: "status" }, words),
      !open && moreTime(next.time, problem, take),
    ].filter(Boolean));
    if (held && document.activeElement === document.body) (open ? box.querySelector("textarea") : panel.querySelector("button") ?? main.querySelector("h1"))?.focus({ preventScroll: true });
  };
  take(own);
  return { panel, take, look: async () => { const turn = opening, next = await ownRules().catch(() => null); if (next && turn === opening) take(next); } };
}

const openRules = () => openPage("rules", "Your rules", async () => {
  const mine = opening, problem = rowProblem(), page = h("div", {});
  let shown = null;
  const take = (next) => {
    if (JSON.stringify(next) === shown) return;
    shown = JSON.stringify(next);
    page.replaceChildren(...childRules(next, problem, take));
  };
  take(await ownRules());
  refreshPage = (turn, next) => { if (mine === turn && !page.querySelector(":disabled")) take(next); };
  return page;
});

/// It has to match what the server lets parents see. When one changes, so does the other.
function childRules({ rules, time }, problem, take) {
  const words = timeWords(time);
  return [h("section", { className: "section" }, h("h2", {}, "What your parents can see"),
    h("p", {}, "Your parents can read your chats. Here, that means the people who look after this home’s accounts."),
    rules.parentsReadChatsSince && h("p", {}, `They can’t read the chats you started before this became a child’s account, on ${new Date(rules.parentsReadChatsSince).toLocaleString(undefined, { dateStyle: "long", timeStyle: "short" })}.`),
    h("ul", { className: "lines" },
      h("li", {}, "They see how much you ask, and when you sign in."),
      h("li", {}, "When Home keeps a question for a parent, it shows them that question, so they can talk with you about it."),
      h("li", {}, rules.alerts ? "If a question sounds as if you are very sad, scared or in danger, they can get a note to check in with you. It doesn’t always say why."
        : "They get no note when a question sounds as if you are very sad, scared or in danger.")),
    h("p", {}, "If you don’t want your parents to read something, don’t write it here."),
    rules.emergency && h("p", {}, "If someone is in danger right now, call ", withNumbers(rules.emergency), "."),
    h("p", { className: "quiet" }, "Nobody else in this home can see your chats. Your questions go to the AI, which can be a company outside your home.")),
  h("section", { className: "section" }, h("h2", {}, "What you can do"),
    h("p", { className: "quiet" }, "Your parents choose this. Talk to them if you want something to change."),
    words && h("p", {}, words), problem, h("div", { className: "row" }, moreTime(time, problem, take)),
    h("ul", { className: "lines" },
      h("li", {}, rules.deletesChats ? "You can delete your chats." : "You can’t delete chats. You can archive them, which takes them out of the list."),
      h("li", {}, rules.internet ? "Some AIs may look things up on the internet for you." : "The AI can’t look things up on the internet.")))];
}

// Saving a chat as a file. Each part is chosen by name, so nothing else the server sends can end up in the file.

/// The passages a reply cites. Others that were sent with the question aren't mentioned.
function citedSources({ text, citations }) {
  const numbers = new Set([...text.matchAll(/\[\s*S\d{1,6}(?:\s*[,;]\s*S\d{1,6})*\s*\]/g)].flatMap(([marker]) => [...marker.matchAll(/\d+/g)].map(Number)));
  return (citations ?? []).filter(({ reference }) => numbers.has(reference.number))
    .map(({ reference }) => ({ marker: "S" + reference.number, title: reference.title, place: placeName(reference.place) }));
}

/// A reply that stopped inside a code block would otherwise take the rest of the file into it.
function closeCode(text) {
  let open = null;
  for (const line of text.split(/\r\n?|\n/)) {
    const marks = line.trim();
    if (open) { if (marks.length >= open.length && marks === open[0].repeat(marks.length)) open = null; }
    else open = line.match(/^\s*(`{3,}(?=[^`]*$)|~{3,})/)?.[1] ?? null;
  }
  return open ? text + (text.endsWith("\n") ? "" : "\n") + open : text;
}

const unfinished = { pending: "This reply was still arriving.", stopped: "This reply was stopped.", failed: "This reply isn’t complete.", held: "Home wrote this, not the AI." };
const plainMarkdown = (text) => text.replace(/[\\`*_[\]<>#|~]/g, "\\$&");

const exports = {
  md: { type: "text/markdown;charset=utf-8", write: (chat, messages) => [
    "# " + plainMarkdown(chat.title), `Model: ${plainMarkdown(chatModelName(chat))} · ${plainMarkdown(chat.providerName)}`,
    ...messages.flatMap((message) => {
      const sources = citedSources(message);
      return [message.role === "user" ? "## Question" : "## Reply", closeCode(message.text),
        message.photos && `> ${photoCount(message.photos.length)} went with this question. This file doesn’t hold ${message.photos.length === 1 ? "it" : "them"}.`,
        unfinished[message.state] && `> ${message.note || unfinished[message.state]}`,
        sources.length && "Sources:\n\n" + sources.map(({ marker, title, place }) => `- [${marker}] ${plainMarkdown(title)}, ${place}`).join("\n")];
    })].filter(Boolean).join("\n\n") + "\n" },
  json: { type: "application/json", write: (chat, messages) => JSON.stringify({
    format: "localgpt-home-chat", version: 1, exported: new Date().toISOString(), title: chat.title, model: chat.model, provider: chat.providerName,
    messages: messages.map((message) => {
      const sources = citedSources(message);
      return { role: message.role, text: message.text, state: message.state, note: message.note || undefined, photos: message.photos?.length, sources: sources.length ? sources : undefined };
    }),
  }, null, 2) + "\n" },
};

/// A name every system can save. Marks that mean something in a path go, and so do invisible ones that could make the
/// name read as another kind of file.
function exportName(title, kind) {
  const plain = title.replace(/[\p{Cc}\p{Cf}\p{Zl}\p{Zp}]/gu, "").replace(/[/\\:*?"<>|]/g, " ").replace(/\s+/g, " ");
  const name = Array.from(plain).slice(0, 50).join("").replace(/^[\s.~-]+|[\s.]+$/g, "");
  return (!name || /^(con|prn|aux|nul|com\d|lpt\d)(\.|$)/i.test(name) ? "Chat " + name : name).trim() + "." + kind;
}

// Files and facts

const placeName = ({ unit, start, end }) => (unit === "line" ? "Line" : "Page") + (start === end ? " " + start : `s ${start}–${end}`);

/// Turns markers such as [S1] into buttons that open the passage. Returns the list of sources and any warning.
function cite(holder, { citations, state }) {
  const known = new Map(citations.map((citation) => [citation.reference.number, citation]));
  const used = new Set(), unknown = new Set();
  const button = (number, className, label) => {
    const { reference, fingerprint } = known.get(number);
    return h("button", { type: "button", className, title: `${reference.title}, ${placeName(reference.place)}`,
      onclick: () => openReader(reference.sourceID, reference.ordinal, fingerprint) }, label);
  };
  const walker = document.createTreeWalker(holder, NodeFilter.SHOW_TEXT);
  const texts = [];
  while (walker.nextNode()) texts.push(walker.currentNode);
  for (const node of texts) {
    const parts = [];
    let end = 0;
    for (const match of node.data.matchAll(/\[\s*S\d{1,6}(?:\s*[,;]\s*S\d{1,6})*\s*\]/g)) {
      const numbers = [...match[0].matchAll(/\d+/g)].map(Number);
      parts.push(node.data.slice(end, match.index), ...numbers.map((number) => {
        if (!known.has(number)) { unknown.add(number); return ` [S${number}?]`; }
        used.add(number);
        return node.parentElement.closest("a, code") ? `[S${number}]` : button(number, "marker", "S" + number);
      }));
      end = match.index + match[0].length;
    }
    if (end) node.replaceWith(...parts, node.data.slice(end));
  }
  const after = [];
  if (used.size) after.push(h("ul", { className: "sources", "aria-label": "Sources" }, [...used].sort((a, b) => a - b).map((number) => {
    const { reference } = known.get(number);
    return h("li", {}, button(number, "link", `S${number} · ${reference.title}, ${placeName(reference.place)}`));
  })));
  if (unknown.size) after.push(h("p", { className: "bad", role: "note" }, `This reply cites ${[...unknown].map((number) => "S" + number).join(", ")}, which matches nothing in your files. Check it before you rely on it.`));
  else if (!used.size && state === "done") after.push(h("p", { className: "bad", role: "note" }, "This reply doesn’t say which passage it came from. Check it before you rely on it."));
  return after;
}

const kindName = { pdf: "PDF", text: "Text", note: "Text", fact: "Fact" };
const sizeName = (bytes) => bytes < 1024 ? `${bytes} bytes` : bytes < 1048576 ? `${Math.round(bytes / 1024)} KB` : `${(bytes / 1048576).toFixed(1)} MB`;
const count = (number, word) => `${number.toLocaleString()} ${word}${number === 1 ? "" : "s"}`;
const describe = (entry) => entry.kind === "fact" ? "Fact"
  : [kindName[entry.kind], count(entry.length, entry.kind === "pdf" ? "page" : "line"), sizeName(entry.bytes)].join(" · ");

// Photos

const photoCount = (number) => number === 1 ? "1 photo" : number + " photos";
const photoLimit = 4, photoSize = 1_500_000;

/// The large providers look at no more than about this many pixels along the longer side.
const photoEdge = 1568;
const isPhoto = (file) => file.type.startsWith("image/") || /\.(jpe?g|png|webp|gif|heic|heif|avif)$/i.test(file.name);

const dataAddress = (file) => new Promise((done, fail) => {
  const reader = new FileReader();
  reader.onload = () => done(reader.result);
  reader.onerror = () => fail(new Error("This photo couldn’t be read."));
  reader.readAsDataURL(file);
});

/// Draws a photo again at a size that models use. What the camera wrote into the file, such as the place, isn't drawn, so it
/// never leaves this device.
async function readyPhoto(file) {
  if (file.size > 50 * 1048576) throw new Error("This photo is over the 50 MB limit.");
  const image = h("img", { src: await dataAddress(file) });
  await image.decode().catch(() => { throw new Error("This browser can’t open this photo. Save it as JPEG or PNG and add that."); });
  const scale = Math.min(1, photoEdge / Math.max(image.naturalWidth, image.naturalHeight));
  const canvas = h("canvas", { width: Math.max(1, Math.round(image.naturalWidth * scale)), height: Math.max(1, Math.round(image.naturalHeight * scale)) });
  const paper = canvas.getContext("2d");
  // JPEG has no see-through parts, and they would turn black.
  paper.fillStyle = "#fff";
  paper.fillRect(0, 0, canvas.width, canvas.height);
  paper.drawImage(image, 0, 0, canvas.width, canvas.height);
  for (const quality of [0.85, 0.7, 0.5, 0.3]) {
    const small = await new Promise((done) => canvas.toBlob(done, "image/jpeg", quality));
    if (small && small.size <= photoSize) return { name: file.name, url: await dataAddress(small) };
  }
  throw new Error("This photo couldn’t be made small enough to send.");
}

/// Photos of an earlier question, ready to go with another one.
const savedPhotos = (ids) => Promise.all(ids.map(async (id, index) => ({ name: "photo " + (index + 1), url: await dataAddress(await download("/photos/" + id)) })));

/// One photo of a question, which opens larger. It is the ID of a saved one, or one that was just sent.
function photoButton(photo, index) {
  const name = "Photo " + (index + 1);
  const image = h("img", { alt: name });
  const button = h("button", { type: "button", className: "photo", disabled: true, onclick: () => {
    const dialog = h("dialog", { className: "large", "aria-label": name, onclose: () => dialog.remove() },
      h("div", { className: "head" }, h("h2", {}, name), h("button", { type: "button", onclick: () => dialog.close() }, "Close")), h("img", { src: image.src, alt: name }));
    root.append(dialog);
    dialog.showModal();
  } }, image);
  const show = (url) => { image.src = url; button.disabled = false; };
  if (photo.url) show(photo.url);
  else download("/photos/" + photo).then(dataAddress).then(show).catch((error) => button.replaceWith(h("p", { className: "quiet" }, error.message)));
  return button;
}

/// The + in the message box. What can be added opens below it: `parts` have a button for that and a panel.
function addMenu(parts) {
  const there = parts.filter(Boolean);
  if (!there.length) return null;
  const panel = h("div", { className: "picker adds", hidden: true }, h("div", { className: "row" }, there.flatMap((part) => [...part.choose ?? [], part.button])));
  const button = h("button", { type: "button", className: "plain add", "aria-label": "Add photos, files and more", title: "Add photos, files and more", "aria-expanded": "false", onclick: () => {
    panel.hidden = !panel.hidden;
    button.setAttribute("aria-expanded", String(!panel.hidden));
    if (panel.hidden) for (const part of there) part.close();
  } }, "+");
  return { panel, button };
}

const fileTypes = ".pdf,.txt,.md,.markdown,.csv,.tsv,.json,.jsonl,.xml,.yaml,.yml,.toml,.log,text/*,application/pdf";
/// Adds one file on the home Mac. `same` throws if someone else signed in meanwhile: what is left must not go to them.
async function addFile(path, file, same) {
  same();
  if (file.size > 50 * 1048576) throw new Error("This file is over the 50 MB limit.");
  const response = await fetch("/api" + path, { method: "POST", body: file,
    headers: { ...session.headers(), "Content-Type": "application/octet-stream", "X-File-Name": encodeURIComponent(file.name) } })
    .catch(() => { throw new Error("The home server isn’t answering."); });
  const next = await response.json().catch(() => null);
  same();
  if (!response.ok) throw new Error(next?.error ?? "This file couldn’t be added.");
  return next;
}

/// What the next question of a chat goes with: files and facts as the server lists them, photos, and how many are being added.
/// Those of a new chat are in `state.asking`. A chat that changed them has its own in `state.changing` until it sends them.
function questionFiles(views = []) { return { files: new Map(views.map((view) => [view.entry.id, view])), photos: [], adding: 0 }; }

/// Shows them again in the message box that is in view, after one arrived or was sent.
let drawFiles = () => {};

/// Chooses files and facts for a chat, in a project also the project's, and adds files to the chat alone. Their names are
/// above Send. `saved` is the chat, if it exists. It keeps its files until a question goes with others.
function filePicker(turn, project, saved, problem) {
  const id = saved?.chat.id;
  const now = () => id ? state.changing.get(id) ?? questionFiles(saved.files) : state.asking;
  const change = (act) => {
    const next = now();
    act(next);
    if (id) state.changing.set(id, next);
    settle();
    drawFiles();
    return next;
  };
  const ids = () => [...now().files.keys()];
  const isNew = (view) => !saved?.files.some(({ entry }) => entry.id === view.entry.id);
  const changed = () => Boolean(id) && (now().files.size !== saved.files.length || [...now().files.values()].some(isNew));
  /// A choice that is back to what the chat has is no choice, so a change made in another window still shows.
  const settle = () => { if (id && !now().adding && !now().photos.length && !changed()) state.changing.delete(id); };
  const quote = (views) => views.map(({ entry }) => `“${entry.title}”`).join(", ");

  const list = h("ul", { "aria-label": "Files for your next question" }), note = h("p", { className: "quiet" }), results = h("ul", { className: "results" });
  const photos = h("ul", { className: "photos", "aria-label": "Photos for your next question" });
  const names = h("div", { className: "going" }, photos, list, note, h("div", { role: "status" }, results));
  const takeOut = (view) => async () => {
    const at = [...list.children].findIndex((row) => row.dataset.id === view.entry.id);
    // One that no question went with yet is removed from the home Mac. The server keeps it if another chat has it.
    if (onMac && view.onlyInChats && isNew(view)) {
      await api("DELETE", "/chat-files/" + view.entry.id).catch((error) => { if (error.status !== 404) throw error; });
    }
    results.replaceChildren();
    change(({ files }) => files.delete(view.entry.id));
    if (!panel.hidden) drawChoices();
    (list.children[Math.min(at, list.children.length - 1)]?.lastChild ?? back()).focus();
    say(`“${view.entry.title}” is taken out.`);
  };
  /// Where the keyboard goes on from when what it was on is gone.
  const back = () => button.checkVisibility() ? button : picker.opener;
  const photoRow = (photo) => h("li", {}, h("img", { src: photo.url, alt: photo.name }),
    h("button", { type: "button", className: "plain", "aria-label": "Take out " + photo.name, title: "Take out", onclick: () => {
      const at = now().photos.indexOf(photo);
      results.replaceChildren();
      change((next) => { next.photos = next.photos.filter((other) => other !== photo); });
      (photos.children[Math.min(at, photos.children.length - 1)]?.lastChild ?? back()).focus();
      say(`“${photo.name}” is taken out.`);
    } }, "×"));
  let drawn = [];
  const row = (view) => h("li", { "data-id": view.entry.id }, h("button", { type: "button", className: "link", onclick: () => openReader(view.entry.id) }, view.entry.title),
    h("button", { type: "button", className: "plain", "aria-label": "Take out " + view.entry.title, title: "Take out", onclick: (event) => run(event.currentTarget, problem, takeOut(view)) }, "×"));
  const draw = () => {
    const { files, adding } = now(), views = [...files.values()];
    // Rows that stay are left alone, so the keyboard keeps its place.
    for (const row of [...list.children]) if (!files.has(row.dataset.id)) row.remove();
    const there = new Set([...list.children].map((row) => row.dataset.id));
    list.append(...views.filter(({ entry }) => !there.has(entry.id)).map(row));
    list.hidden = !views.length;
    const shown = now().photos;
    if (shown.length !== drawn.length || shown.some((photo, index) => photo !== drawn[index])) photos.replaceChildren(...shown.map(photoRow));
    drawn = [...shown];
    photos.hidden = !shown.length;
    const photo = shown.length && (shown.length === 1 ? "your photo" : "your photos");
    const added = views.filter(isNew), gone = (saved?.files ?? []).filter(({ entry }) => !files.has(entry.id));
    note.textContent = adding && !results.childNodes.length ? "A file is still being added…" : !id ? `Nothing is sent until you press Send. Then ${[photo, (views.length || !photo) && "matching passages"].filter(Boolean).join(" and ")} ${shown.length === 1 && !views.length ? "goes" : "go"} to the model’s provider.`
      : [photo && `${photo[0].toUpperCase() + photo.slice(1)} ${shown.length === 1 ? "goes" : "go"} with your next question.`,
        added.length && `${quote(added)} ${added.length === 1 ? "goes" : "go"} along from your next question on.`,
        gone.length && `Your next question goes without ${quote(gone)}. The conversation so far still goes along, with what was said about ${gone.length === 1 ? "it" : "them"}.`,
      ].filter(Boolean).join(" ") || "Matching passages go along with each question.";
    note.hidden = !views.length && !gone.length && !shown.length && panel.hidden && !(adding && !results.childNodes.length);
    names.hidden = note.hidden && !results.childNodes.length;
    input.disabled = adding > 0;
    choose.disabled = adding > 0;
    button.textContent = "Files in Home" + (files.size ? ` (${files.size})` : "");
  };

  let offered = [];
  const choices = h("div", {});
  const drawChoices = () => {
    // Those that are only in this chat can be put back until the next question goes without them.
    const all = [...(saved?.files ?? []).filter((view) => view.onlyInChats), ...offered];
    choices.replaceChildren(all.length
      ? h("ul", { className: "models" }, all.map((view) => h("li", {}, h("label", {},
        h("input", { type: "checkbox", checked: now().files.has(view.entry.id), onchange: (event) => change(({ files }) => {
          if (event.target.checked) files.set(view.entry.id, view); else files.delete(view.entry.id);
        }) }), h("span", {}, view.entry.title, h("small", {}, describe(view.entry) + (view.onlyInChats ? " · Only in this chat" : view.shared ? " · Shared" : view.project ? " · " + projectName(view.project) : "")))))))
      : h("p", { className: "quiet" }, "No files or facts yet."));
  };
  const add = async (added) => {
    if (now().adding) { results.replaceChildren(h("li", { className: "bad" }, "A file is still being added. Try again when it’s there.")); draw(); return; }
    const same = session.same();
    results.replaceChildren();
    // These belong to this chat, also when another one is opened meanwhile.
    const into = change((next) => { next.adding++; });
    // One at a time, so a bad file never holds up the others. The names of those that were added are in the list already.
    const line = h("li", {}), arrived = [];
    results.append(line);
    const tellAbout = (text, className = "") => line.before(h("li", { className }, text));
    for (const file of added) {
      line.textContent = `Adding ${file.name}…`;
      drawFiles();
      try {
        if (isPhoto(file)) {
          if (into.photos.length >= photoLimit) throw new Error(`A question can have up to ${photoLimit} photos.`);
          const photo = await readyPhoto(file);
          same();
          into.photos = [...into.photos, photo];
          arrived.push(file.name);
          continue;
        }
        if (!onMac) throw new Error("Other files can be added on the Mac where Home runs. Photos work here.");
        const view = await addFile("/chat-files", file, same), { id: arrivedAs, fingerprint } = view.entry;
        // Each upload is a file of its own. The same content twice in one question would only be paid for twice.
        const twin = [...into.files.values()].find(({ entry }) => entry.fingerprint === fingerprint)?.entry.title;
        if (twin === undefined) { into.files.set(arrivedAs, view); arrived.push(file.name); continue; }
        tellAbout(`${file.name} is already here${twin === file.name ? "" : ` as “${twin}”`}.`);
        // If this fails, it goes within a day like any other that isn't sent.
        api("DELETE", "/chat-files/" + arrivedAs).catch(() => {});
      } catch (error) { tellAbout(`${file.name}: ${error.message}`, "bad"); }
    }
    if (arrived.length) line.textContent = `Added ${arrived.length > 1 ? count(arrived.length, "file") : arrived[0]}. Nothing was sent.`; else line.remove();
    into.adding--;
    input.value = "";
    settle();
    drawFiles();
    if (document.activeElement === document.body) back()?.focus();
  };
  const input = h("input", { type: "file", multiple: true, hidden: true, accept: "image/*" + (onMac ? "," + fileTypes : ""), "aria-label": "Photos or files", onchange: () => add([...input.files]) });
  const choose = h("button", { type: "button", className: "plain", title: onMac ? "Photos, PDF and plain text. They’re for this chat only, and go when it is deleted." : "They’re for this chat only, and go when it is deleted.", onclick: () => input.click() }, onMac ? "Photos or files" : "Photos");
  /// Photos and files can also be pasted into the message, or dropped on the chat.
  const takeFrom = (message, ...places) => {
    message.addEventListener("paste", (event) => {
      const pasted = [...event.clipboardData.files];
      // Some apps copy a picture of their text along with the text.
      if (!pasted.length || event.clipboardData.getData("text/plain")) return;
      event.preventDefault();
      add(pasted);
    });
    for (const place of places) {
      place.addEventListener("dragover", (event) => { if (event.dataTransfer.types.includes("Files")) { event.preventDefault(); event.dataTransfer.dropEffect = "copy"; } });
      place.addEventListener("drop", (event) => { if (event.dataTransfer.files.length) { event.preventDefault(); add([...event.dataTransfer.files]); } });
    }
  };
  const panel = h("div", { className: "picker whole", hidden: true }, choices,
    project ? h("button", { type: "button", onclick: () => openProject(project) }, "Project files") : h("button", { type: "button", onclick: openFiles }, "Files and facts"));
  const button = h("button", { type: "button", className: "plain", "aria-expanded": "false", onclick: async () => {
    panel.hidden = !panel.hidden;
    button.setAttribute("aria-expanded", String(!panel.hidden));
    draw();
    if (panel.hidden) return;
    if (!choices.childNodes.length) choices.append(h("p", { className: "quiet", role: "status" }, "Opening your files…"));
    try {
      offered = (await Promise.all([...project ? ["?project=" + project] : [], ""].map((place) => api("GET", "/files" + place)))).flatMap((view) => view.files);
      if (turn !== opening) return;
      const there = new Set(offered.map(({ entry }) => entry.id));
      if ([...now().files.values()].some((view) => !view.onlyInChats && !there.has(view.entry.id))) change(({ files }) => { for (const view of files.values()) if (!view.onlyInChats && !there.has(view.entry.id)) files.delete(view.entry.id); });
      drawChoices();
    } catch (error) { choices.replaceChildren(h("p", { className: "bad", role: "alert" }, error.message)); }
  } });
  settle();
  const picker = {
    names, panel, button, draw, takeFrom, choose: [choose, input], opener: null,
    close: () => { panel.hidden = true; button.setAttribute("aria-expanded", "false"); draw(); },
    photos: () => [...now().photos],
    putBack: (again) => { if (again.length) change((next) => { next.photos = again; }); }, adding: () => now().adding > 0, now: () => [...now().files.values()],
    /// The IDs to send. A chat that exists keeps its files when there are none here.
    chosen: () => id ? (changed() ? ids() : undefined) : ids().length ? ids() : undefined,
    /// A question went with these, so they are the chat's now. What was changed meanwhile is for the next one.
    sent: (views, sentPhotos) => {
      const same = String(ids()) === String(views.map(({ entry }) => entry.id)), asked = now();
      asked.photos = asked.photos.filter((photo) => !sentPhotos.includes(photo));
      if (!id) { if (same) state.asking = { ...questionFiles(), photos: asked.photos }; drawFiles(); return; }
      saved.files = views;
      saved.chat.files = views.map(({ entry }) => entry.id);
      if (same && !asked.photos.length) state.changing.delete(id);
      results.replaceChildren();
      if (!panel.hidden) drawChoices();
      drawFiles();
    },
  };
  draw();
  return picker;
}

/// Puts saved text into the message box to look over. Nothing is sent, and what was already written stays.
function templatePicker(turn, input, changed) {
  const panel = h("div", { className: "picker", hidden: true });
  const problem = rowProblem();
  const button = h("button", { type: "button", className: "plain", "aria-expanded": "false", onclick: async () => {
    if (!panel.hidden) { close(); return; }
    panel.hidden = false;
    button.setAttribute("aria-expanded", "true");
    panel.replaceChildren(h("p", { className: "quiet", role: "status" }, "Opening your templates…"));
    try {
      const templates = await api("GET", "/templates");
      if (turn === opening) draw(templates);
    } catch (error) { panel.replaceChildren(h("p", { className: "bad", role: "alert" }, error.message)); }
  } }, "Templates");
  const close = () => { panel.hidden = true; button.setAttribute("aria-expanded", "false"); };
  const insert = ({ text }) => {
    const written = input.value.trimEnd();
    const next = written ? written + "\n\n" + text : text;
    problem.hidden = next.length <= input.maxLength && !input.readOnly;
    if (!problem.hidden) { problem.textContent = input.readOnly ? "Your message is being sent. Try again in a moment." : "With this template the message would be too long."; return; }
    input.value = next;
    changed();
    close();
    input.focus();
    input.setSelectionRange(next.length, next.length);
    input.scrollTop = input.scrollHeight;
    say("Template added to your message.");
  };
  /// Adds a template, or changes `old`. A new one starts with what is written in the message box.
  const edit = (old) => {
    const back = () => (panel.isConnected ? button : main.querySelector("h1")).focus();
    const text = h("textarea", { name: "text", rows: 6, required: true, maxLength: 20000, value: old?.text ?? input.value });
    const wrong = rowProblem();
    const { dialog, close } = ask(old ? "Change a template" : "New template", "Save",
      async (values) => draw(await api(old ? "PUT" : "POST", old ? "/templates/" + old.id : "/templates", { name: values.name, text: text.value })),
      old ? "Template changed." : "Template saved.", back,
      field("Name", { name: "name", maxLength: 60, autocomplete: "off", value: old?.name ?? "" }), h("label", {}, "Text", text),
      old && sureButton("Remove template", "Remove it for good?", wrong, async () => { draw(await api("DELETE", "/templates/" + old.id)); close(); }, "Template removed."), wrong);
    dialog.querySelector("input").focus();
  };
  const draw = (templates) => {
    problem.hidden = true;
    panel.replaceChildren(templates.length ? h("ul", { className: "models templates" }, templates.map((template) => h("li", {},
      h("button", { type: "button", className: "plain use", onclick: () => insert(template) }, h("span", {}, template.name), h("small", {}, template.text.slice(0, 120))),
      h("button", { type: "button", className: "plain", "aria-label": "Edit " + template.name, onclick: () => edit(template) }, "Edit"))))
      : h("p", { className: "quiet" }, "No templates yet. Save text you use often, and add it to a message with one press."),
    problem, h("div", { className: "row" }, h("p", { className: "quiet" }, "Only you see yours."), h("button", { type: "button", onclick: () => edit() }, "New template")));
  };
  return { panel, button, close };
}

/// Shows a file's text, starting at the cited passage, over the page it was opened from.
async function openReader(id, ordinal = 0, fingerprint) {
  const body = h("div", { className: "reading" }, h("p", { className: "quiet", role: "status" }, "Opening…"));
  const title = h("h2", {}, "");
  const tools = h("div", { className: "row" });
  const dialog = h("dialog", { "aria-label": "Reading a file or fact", onclose: () => dialog.remove() }, h("div", { className: "head" }, title, h("button", { type: "button", onclick: () => dialog.close() }, "Close")), tools, body);
  root.append(dialog);
  dialog.showModal();
  const passage = (item, marked) => h("section", { className: marked ? "cited" : "" }, h("p", { className: "quiet" }, item.place, item.heading && " · " + item.heading), h("p", {}, item.text));
  try {
    let from = ordinal;
    const { file, passages, more } = await api("GET", `/files/${id}?from=${from}`);
    const { entry } = file;
    title.textContent = entry.title;
    const problem = h("p", { className: "bad", role: "alert", hidden: true });
    const text = h("div", {}, passages.map((item) => passage(item, fingerprint !== undefined && item.ordinal === ordinal)));
    const later = h("button", { type: "button", hidden: !more, onclick: () => run(later, problem, async () => {
      const next = await api("GET", `/files/${id}?from=${Number(text.dataset.end) + 1}`);
      text.append(...next.passages.map((item) => passage(item)));
      text.dataset.end = next.passages.at(-1).ordinal;
      later.hidden = !next.more;
    }) }, "Show more");
    text.dataset.end = passages.at(-1)?.ordinal ?? 0;
    const earlier = h("button", { type: "button", hidden: from === 0, onclick: () => run(earlier, problem, async () => {
      const start = Math.max(0, from - 40);
      const { passages } = await api("GET", `/files/${id}?from=${start}`);
      text.prepend(...passages.filter((item) => item.ordinal < from).map((item) => passage(item)));
      from = start;
      earlier.hidden = from === 0;
    }) }, "Show earlier text");
    const save = h("button", { type: "button", "data-busy": "Preparing…", onclick: () => run(save, problem, async () => {
      saveFile(await download(`/files/${id}/original`), entry.kind === "fact" ? entry.title + ".txt" : entry.title);
    }) }, "Download");
    tools.append(h("span", { className: "quiet" }, describe(entry)), save);
    body.replaceChildren(...[
      fingerprint && entry.fingerprint !== fingerprint && h("p", { className: "bad", role: "note" }, "This was corrected after the reply. The text below is the corrected version."),
      entry.unreadPages > 0 && h("p", { className: "quiet" }, `${count(entry.unreadPages, "page")} had no readable text, such as a scan, and can’t be searched.`),
      problem, passages[0]?.page && pagePicture(id, passages[0].page), earlier, text, later].filter(Boolean));
  } catch (error) {
    title.textContent ||= "Can’t open this";
    body.replaceChildren(h("p", { className: "bad", role: "alert" }, error.message));
  }
}

// Digests

const zone = () => Intl.DateTimeFormat().resolvedOptions().timeZone;
/// In this browser's time zone, or in another one with its name.
const moment = (date, timeZone, named = timeZone && timeZone !== zone()) => new Date(date).toLocaleString(undefined, { weekday: "short", day: "numeric", month: "short", hour: "numeric", minute: "2-digit", timeZone, timeZoneName: named ? "short" : undefined });
/// When a run was due, or another time of it, as its schedule says it. Without the schedule, this browser's time, and it says which zone that is.
const dueTime = (run, time = run.due) => moment(time, run.zone ?? zone(), run.zone !== zone());
// 1 January 2023 was a Sunday, which is day 1.
const weekdays = Array.from({ length: 7 }, (_, index) => new Date(2023, 0, 1 + index).toLocaleDateString(undefined, { weekday: "long" }));
const clockTime = ({ hour, minute }) => new Date(2023, 0, 1, hour, minute).toLocaleTimeString(undefined, { hour: "numeric", minute: "2-digit" });

function rhythm(timing) {
  // A digest has one weekday. A question can have more, every few weeks, or a day of the month.
  const days = () => (timing.weekdays ?? [timing.weekday]).map((day) => weekdays[day - 1]).join(", ");
  const when = timing.frequency === "once" ? `Once, ${moment(timing.at, timing.zone)}` : (timing.frequency === "daily" ? "Every day"
    : timing.frequency === "monthly" ? `Every month on day ${timing.day}${timing.day > 28 ? " or the last day" : ""}`
      : timing.weeks > 1 ? `Every ${timing.weeks} weeks on ${days()}` : `Every ${days()}`) + ` at ${clockTime(timing)}`;
  return timing.zone === zone() ? when : `${when} (${timing.zone})`;
}

const openDigests = () => openPage("digests", "Digests", async () => {
  const turn = opening;
  let view = await api("GET", "/digests");
  const questions = await questionParts();
  await readNews().catch(() => {});
  const news = h("section", { className: "section" }), results = h("div", {}), schedules = h("div", {}), digests = h("div", {}), adding = h("div", {});
  // Counts what buttons brought in, so a refresh that was asked for earlier doesn't undo it.
  let changes = 0, asking = false;
  const take = (next) => { changes++; view = next; draw(); drawForm(); };
  const list = (items, empty) => items.length ? h("ul", { className: "files" }, items) : h("p", { className: "quiet" }, empty);
  // Each part is drawn again only when it changed, so a button isn't replaced under someone's finger and a half-filled
  // form stays.
  const shown = new Map();
  const redraw = (part, data, make) => {
    const now = JSON.stringify(data);
    if (shown.get(part) === now) return;
    shown.set(part, now);
    part.replaceChildren(...make());
  };
  const mark = (items) => async () => {
    await readNews(items);
    draw();
    questions.draw();
  };
  const open = async (item) => {
    if (item.chat) return openChat(item.chat);
    await mark([item])();
    // The result is further down on this page, in full.
    const row = main.querySelector(`[data-row="${item.kind}-${item.id}"]`);
    row?.scrollIntoView({ block: "center" });
    row?.focus({ preventScroll: true });
  };
  const drawNews = () => {
    news.hidden = !state.news?.length;
    redraw(news, state.news, () => {
      if (news.hidden) return [];
      const problem = rowProblem(), items = state.news;
      return [h("h2", {}, "New"), h("ul", { className: "files" }, items.map((item) => h("li", { "data-row": `new-${item.kind}-${item.id}` }, h("div", { className: "head" },
        h("div", {}, h("strong", {}, item.name), h("small", {}, `${item.kind === "digest" ? "Digest" : "Question"} for ${dueTime(item)}. ${item.done ? "Completed" : "Needs a look"}`)),
        h("button", { type: "button", "aria-label": `Open ${item.name}, ${dueTime(item)}`, onclick: (event) => run(event.currentTarget, problem, () => open(item)) }, "Open"))))),
      problem, items.length > 1 && h("div", { className: "row" }, h("button", { type: "button", onclick: (event) => run(event.currentTarget, problem, async () => { await mark(items)(); main.querySelector("h1").focus(); }, "All marked as opened.") }, "Mark all as opened"))].filter(Boolean);
    });
  };
  const draw = () => {
    drawNews();
    redraw(results, [view.runs, state.news], () => [list(view.runs.map((run) => runRow(run, take)), "No results yet. They appear here after a digest runs.")]);
    redraw(schedules, [view.schedules, view.digests.length > 0], () => [list(view.schedules.map((schedule) => scheduleRow(schedule, take)), view.digests.length ? "Nothing is scheduled. Choose Schedule beside a digest below." : "Nothing is scheduled.")]);
    redraw(digests, [view.digests, view.files], () => [list(view.digests.map((digest) => digestRow(digest, view.files, take)), view.files.length ? "No digests yet. Make one below." : "Digests are made from your text files, and there are none yet.")]);
  };
  const drawForm = () => redraw(adding, view.files, () => view.files.length ? [digestForm(view.files, (next) => { shown.delete(adding); take(next); })]
    : [h("div", { className: "row" }, h("button", { type: "button", onclick: openFiles }, "Add a text file"))]);
  draw();
  drawForm();
  const timer = setInterval(async () => {
    if (turn !== opening) { clearInterval(timer); return; }
    // An open form or a waiting question stays as it is.
    if (asking || document.hidden || digests.querySelector("form") || schedules.querySelector(".panel") || main.contains(document.activeElement) && document.activeElement.classList.contains("danger")) return;
    asking = true;
    const before = changes, next = await api("GET", "/digests").catch(() => null);
    await readNews().catch(() => {});
    if (turn === opening) await questions.refresh();
    asking = false;
    if (next && before === changes && turn === opening && !digests.querySelector("form") && !schedules.querySelector(".panel")) { view = next; draw(); }
  }, 5000);
  const part = (title, ...content) => h("section", { className: "section" }, h("h2", {}, title), ...content);
  return [h("p", { className: "quiet" }, "A digest picks out the open checklist items in your texts, or their first lines. It’s made on the home Mac and sends nothing to a provider. Only you see yours."), news,
    part("Results", results), part("Schedules", h("p", { className: "quiet" }, "Your browser can be closed. Home must be on. If the Mac was asleep, a run up to an hour late still happens, once."), schedules),
    part("Your digests", digests), part("New digest", adding), ...questions.parts];
});

/// Cancel, or Try again. Both are safe to press twice: the server does each of them once.
function runButtons(item, problem, { take, confirming, confirm, go }) {
  const label = (word) => `${word}: ${item.name}, ${dueTime(item)}`;
  if (item.canCancel) return h("button", { type: "button", "data-key": "cancel-" + item.id, "aria-label": label("Cancel"), onclick: (event) => run(event.currentTarget, problem, async () => {
    const next = await api("POST", `/task-runs/${item.id}/cancel`, {}), now = next.runs.find(({ id }) => id === item.id);
    take(next);
    go(now);
    tell(now?.canCancel ? "Asked to cancel. The list will say how it ended." : !["stopped", "cancelled"].includes(now?.status) ? "It had ended already." : now?.chat ? "Cancelled. What had arrived is in its chat, and the provider may still charge for it." : "Cancelled.");
  }) }, "Cancel");
  if (!item.retry || confirming(item)) return null;
  return h("button", { type: "button", "data-key": "again-" + item.id, "aria-label": label("Try again"), onclick: (event) => {
    if (item.retry === "safe") return tryAgain(event.currentTarget, item, problem, false, { take, go });
    confirm(item);
    document.querySelector(".repeat button")?.focus();
  } }, "Try again");
}

const tryAgain = (button, item, problem, acceptRepeat, { take, go }) => run(button, problem, async () => {
  const next = await api("POST", `/task-runs/${item.id}/retry`, { acceptRepeat }), now = next.runs.find(({ retryOf }) => retryOf === item.id);
  take(next);
  go(now);
  tell(now?.outcome === "blocked" ? "It wasn’t sent. The list says why." : "Asked again.");
});

/// The provider may have the question already, so only a separate yes sends it once more.
function repeatPanel(item, problem, { take, confirm, go }) {
  return h("div", { className: "panel repeat", role: "group", "aria-label": `Try ${item.name} again`, onkeydown: (event) => { if (event.key === "Escape") leave(); } },
    h("p", {}, "The provider may have received this question already. If you send it once more, it may be answered and charged twice."),
    h("div", { className: "row" }, h("button", { type: "button", "data-key": "keep-" + item.id, onclick: () => leave() }, "Don’t send it"),
      h("button", { type: "button", className: "main", "data-key": "send-" + item.id, onclick: (event) => tryAgain(event.currentTarget, item, problem, true, { take, go }) }, "Send it once more")));
  function leave() {
    confirm(null);
    document.querySelector(`[data-key="again-${item.id}"]`)?.focus();
  }
}

const runWords = { done: ["Completed", "good"], running: ["In progress", ""], skipped: ["Skipped", "bad"], failed: ["Failed", "bad"], stopped: ["Stopped", ""],
  cancelled: ["Cancelled", ""], uncertain: ["Not known", "bad"], deleted: ["Chat deleted", ""] };
const modelTrouble = { off: "Its model is turned off", removed: "Its model was removed", unknown: "Its model hasn’t answered here with the current key", unavailable: "Its model didn’t work last time", unsupported: "Its model doesn’t work here" };
const approvalTrouble = { missing: "You haven’t approved it", expired: "Your approval has ended", changed: "It or one of its files changed after you approved it" };

const missedWords = { skip: "It’s skipped.", withinHour: "It runs if it’s less than an hour late.", latest: "The latest one runs when Home is back." };

/// Everything one approval covers, as it is saved. `from` names the model and the files.
function approvalPanel({ task, note }, from, { approve, close }) {
  const problem = rowProblem();
  const { budget, timing, source } = task;
  const days = field("Approve for how many days, 1 to 90", { name: "days", type: "number", min: 1, max: 90, step: 1, inputMode: "numeric", value: 30 });
  const until = h("p", { className: "quiet", role: "status" });
  const explain = () => { until.textContent = days.lastChild.checkValidity() ? `It ends on ${moment(Date.now() + Number(days.lastChild.value) * 86400000)}. After that nothing is sent until you approve it again.` : "Enter 1 to 90 days."; };
  days.lastChild.addEventListener("input", explain);
  explain();
  const go = h("button", { type: "submit", className: "main" }, "Approve exactly this");
  const line = (name, ...content) => [h("dt", {}, name), h("dd", {}, ...content)];
  return h("form", { className: "panel review", onsubmit: (event) => {
    event.preventDefault();
    run(go, problem, async () => { await approve(Number(days.lastChild.value)); });
  } }, h("h3", { tabIndex: -1 }, "What you would approve"), note && h("p", { className: "bad", role: "alert" }, note),
  h("dl", {}, line("Question", h("span", { className: "asked" }, task.prompt)),
    line("Provider and model", `${source.provider}, ${friendly(task.model)}`, h("small", {}, "Model ID: ", h("code", {}, task.model))),
    line("Files", source.files.length ? h("ul", {}, source.files.map((name) => h("li", {}, name))) : "None"),
    line("When", rhythm({ ...timing, at: timing.at * 1000 }), h("small", {}, `Time zone: ${timing.zone}`), task.upcoming.length > 0 && h("small", {}, "Next: " + moment(task.upcoming[0], timing.zone))),
    line("If Home was off at that time", missedWords[timing.missed]),
    line("Most in a month", `${budget.tokens.toLocaleString()} tokens` + (budget.money ? ` and ${budget.money.currency} ${budget.money.amount}` : ". No limit in money")),
    line("Approval now", { missing: "None", given: `Until ${moment(task.approvedUntil)}. A new one replaces it.`, expired: `Ended ${moment(task.approvedUntil)}`, changed: "Ended, because the question or a file changed" }[task.approval]),
    line("Code for this exact version", h("code", {}, task.scope.slice(0, 12)), h("small", {}, "It changes when anything above or the text of a file does, and then the approval ends."))),
  h("p", { className: "quiet" }, "Home will send this to the provider by itself, also while no page is open, and the provider may charge for it. This home’s shared instructions go along and aren’t part of the approval."),
  days, until, problem, h("div", { className: "row" }, go, h("button", { type: "button", onclick: close }, "Cancel")));
}

/// Questions that Home asks by itself, and what became of each run. Without any, and while Home can't ask, there is nothing to show.
async function questionParts() {
  if (!onMac) return { draw() {}, async refresh() {}, parts: [] };
  let view = await api("GET", "/tasks"), changes = 0;
  const tasks = h("div", {}), runs = h("div", {});
  const from = ({ model, provider, files, missing }) => [`${friendly(model)} · ${provider}`, ...files, missing > 0 && `${count(missing, "file")} removed`].filter(Boolean).join(", ");
  const list = (items, empty) => items.length ? h("ul", { className: "files" }, items) : h("p", { className: "quiet" }, empty);
  const take = (next) => { changes++; view = next; if (review) review.list = next.tasks; draw(); };
  // The question being reviewed, as it was when the review was opened. Only that is ever approved.
  let review = null;
  const setReview = (next) => { review = next; shown[false] = null; };
  const startReview = (task, note) => { setReview({ task, note, list: view.tasks }); draw(); tasks.querySelector(".review h3").focus(); };
  const endReview = (id) => { setReview(null); draw(); tasks.querySelector(`[data-row="${id}"] [data-review]`)?.focus(); };
  // The time of a single run comes back in seconds, as it was sent.
  const taskRow = (task) => {
    const problem = rowProblem(), stopped = ["paused", "stopped", "failed"].includes(task.state);
    const state = task.upcoming.length ? "Next: " + moment(task.upcoming[0], task.timing.zone) : task.state === "failed" ? "Stopped. The last run below says why" : stateName[task.state];
    const set = (active) => (event) => run(event.currentTarget, problem, async () => take(await api("PATCH", "/tasks/" + task.id, { active })), active ? "Question started." : "Question stopped.");
    return h("li", { "data-row": task.id }, h("div", { className: "head" },
      h("div", {}, h("strong", {}, task.name), h("small", {}, `${rhythm({ ...task.timing, at: task.timing.at * 1000 })}. ${state}`), h("small", {}, from(task.source))),
      h("div", { className: "row" }, task.state === "active" && h("button", { type: "button", onclick: set(false) }, "Stop"),
        stopped && view.available && !(task.state === "failed" && task.timing.frequency === "once") && h("button", { type: "button", onclick: set(true) }, "Start again"),
        view.available && !over(task) && task.scope && review?.task.id !== task.id && h("button", { type: "button", "data-review": "", "aria-label": (task.approval === "given" ? "Review the approval of " : "Review and approve ") + task.name, onclick: () => startReview(task) },
          task.approval === "given" ? "Review" : "Review and approve"),
        sureButton("Remove", "Remove this question?", problem, async () => take(await api("DELETE", "/tasks/" + task.id)), "Question removed. Its answers are still in your chats."))),
    task.state === "active" && modelTrouble[task.standing] && h("p", { className: "bad" }, `${modelTrouble[task.standing]}, so the next run won’t be sent.`),
    task.state === "active" && approvalTrouble[task.approval] && h("p", { className: "bad" }, `${approvalTrouble[task.approval]}, so its runs are skipped.`),
    !over(task) && !task.scope && h("p", { className: "bad" }, "A file it asks about was removed, so it can’t be approved. Make a new question instead."),
    task.approval === "given" && h("div", { className: "row" }, h("p", { className: "quiet" }, `You approved it until ${moment(task.approvedUntil)}.`),
      sureButton("Take back the approval", "Take it back?", problem, async () => take(await api("DELETE", `/tasks/${task.id}/approval`)), "Approval taken back. Nothing more is sent for it.")),
    review?.task.id === task.id && approvalPanel(review, from, {
      approve: async (days) => {
        const { task: seen } = review;
        try {
          const next = await api("POST", `/tasks/${seen.id}/approval`, { scope: seen.scope, days });
          setReview(null);
          take(next);
          tasks.querySelector(`[data-row="${seen.id}"] [data-review]`)?.focus();
          tell("Question approved.");
        } catch (error) {
          if (error.status !== 409) throw error;
          // It isn't what was reviewed any more. What it is now is shown, and only another press approves that.
          const next = await api("GET", "/tasks"), now = next.tasks.find((other) => other.id === seen.id);
          setReview(null);
          take(next);
          if (!now?.scope || now.scope === seen.scope || !next.available) throw error;
          startReview(now, "It or one of its files changed while you were reviewing it, so nothing was approved. This is how it is now.");
        }
      }, close: () => endReview(task.id) }),
    h("details", {}, h("summary", { "aria-label": "What it asks: " + task.name }, "What it asks"), h("p", { className: "asked" }, task.prompt)), problem);
  };
  /// It won't run again whatever anyone approves.
  const over = (task) => ["done", "missed"].includes(task.state) || task.state === "failed" && task.timing.frequency === "once";
  const runRow = (item) => {
    const problem = rowProblem(), [word, className] = runWords[item.status], again = view.runs.find(({ id }) => id === item.retriedBy);
    return h("li", { "data-row": "question-" + item.id, tabIndex: -1 }, h("div", { className: "head" },
      h("div", {}, h("strong", {}, item.name), " ", h("span", { className: "badge " + className }, word), isNew("question", item.id) && [" ", h("span", { className: "badge" }, "New")],
        h("small", {}, item.retryOf ? `You asked for this again, ${dueTime(item, item.started)}` : "For " + dueTime(item)), item.source && h("small", {}, from(item.source)),
        item.retriedBy && h("small", {}, again ? `Tried again, ${dueTime(again, again.started)}` : "Tried again")),
      h("div", { className: "row" }, item.chat && h("button", { type: "button", "data-key": "open-" + item.id, "aria-label": `Open the chat of ${item.name}, ${dueTime(item)}`, onclick: () => openChat(item.chat) }, "Open the chat"),
        runButtons(item, problem, controls))),
    item.problem && h("p", { className: className === "bad" ? "bad" : "quiet" }, item.problem),
    controls.confirming(item) && repeatPanel(item, problem, controls), problem);
  };
  // The run whose repeat waits for a yes. It stays open while the list is drawn again.
  let confirming = null;
  const controls = {
    take,
    confirming: (item) => item.id === confirming && item.retry === "mayRepeat",
    confirm: (item) => { confirming = item?.id ?? null; draw(); },
    /// The button that was pressed is gone, so the keyboard goes on from its run.
    go: (item) => runs.querySelector(`[data-row="question-${item?.id}"]`)?.focus()
  };
  let shown = {};
  const draw = () => {
    // The list stays as it was when a review was opened, so what is typed there isn't lost. If the question changed meanwhile, the server refuses the approval.
    if (review) view = { ...view, tasks: review.list };
    // As above, a part that didn't change stays as it is.
    for (const [part, data, make] of [
      [tasks, view.tasks, () => list(view.tasks.map(taskRow), "No questions are scheduled.")], [runs, view.runs, () => list(view.runs.map(runRow), "No question has run yet.")]]) {
      const now = JSON.stringify([data, view.available, part === runs && [state.news, confirming]]);
      if (shown[part === runs] === now) continue;
      shown[part === runs] = now;
      // A refresh can change one run while someone is on another.
      const { key, row } = runs.contains(document.activeElement) ? document.activeElement.dataset : {};
      part.replaceChildren(make());
      if (part === runs && (key || row)) runs.querySelector(key ? `[data-key="${key}"]` : `[data-row="${row}"]`)?.focus();
    }
  };
  draw();
  const refresh = async () => {
    const before = changes, next = await api("GET", "/tasks").catch(() => null);
    if (next && before === changes && !(tasks.contains(document.activeElement) && document.activeElement.classList.contains("danger"))) view = next;
    draw();
  };
  const none = !view.available && !view.tasks.length && !view.runs.length;
  return { draw, refresh: none ? async () => {} : refresh, parts: none ? [] : [
    h("section", { className: "section" }, h("h2", {}, "Scheduled questions"),
      h("p", { className: "quiet" }, view.available ? "Home sends these to the provider by itself, also while no page is open, so they count toward your use. Only you see yours."
        : "Scheduled questions are turned off in this home, so nothing runs. An admin can turn them on in Features."), tasks, view.available && composer(take)),
    h("section", { className: "section" }, h("h2", {}, "Question history"), runs)] };
}

/// The moment of a date and time as a clock in `timeZone` shows it. Nothing when clocks skip it, and the first when it comes twice.
function momentIn(text, timeZone) {
  const wanted = new Date(text + "Z").getTime();
  if (Number.isNaN(wanted)) return undefined;
  const parts = new Intl.DateTimeFormat("en-US", { timeZone, hourCycle: "h23", year: "numeric", month: "numeric", day: "numeric", hour: "numeric", minute: "numeric" });
  const shown = (time) => {
    const { year, month, day, hour, minute } = Object.fromEntries(parts.formatToParts(time).map(({ type, value }) => [type, Number(value)]));
    return Date.UTC(year, month - 1, day, hour, minute);
  };
  // How far the clock is from UTC a day before and a day after covers a change in between.
  return [-86400000, 86400000].map((step) => wanted - (shown(wanted + step) - (wanted + step))).sort((a, b) => a - b).find((time) => shown(time) === wanted);
}

const timeZones = () => [...new Set([zone(), "UTC", ...Intl.supportedValuesOf?.("timeZone") ?? []])];

/// A button that opens the form for a new scheduled question.
function composer(take) {
  const problem = rowProblem(), place = h("div", {});
  const open = h("button", { type: "button", onclick: () => run(open, problem, async () => {
    const [models, { files }] = await Promise.all([api("GET", "/models"), api("GET", "/files")]);
    if (!open.isConnected) return;
    const close = () => { place.replaceChildren(); open.hidden = false; };
    place.replaceChildren(questionForm(models.filter((model) => model.available), files, (next) => { close(); take(next); open.focus(); }, () => { close(); open.focus(); }));
    open.hidden = true;
    place.querySelector("input").focus();
  }) }, "New scheduled question");
  return h("div", { className: "composer" }, h("div", { className: "row" }, open), problem, place);
}

/// Everything about a question is chosen here, because it can't be edited later. Saving it approves nothing.
function questionForm(models, files, done, cancel) {
  const problem = rowProblem();
  const choices = (name, options, value) => h("select", { name }, options.map(([key, label, disabled]) => h("option", { value: key, disabled: Boolean(disabled), selected: key === value }, label)));
  const two = (number) => String(number).padStart(2, "0");
  // Nobody watches a run, so the server takes only a model that has answered here. The others say why they can't be chosen.
  const why = { unknown: "hasn’t answered here yet", unavailable: "unavailable last time", unsupported: "doesn’t work here" };
  const model = choices("model", [["", "Choose a model", true], ...models.map((each, index) =>
    [String(index), `${friendly(each.model, each.label)} · ${each.provider}` + (each.standing === "working" ? "" : ` (${why[each.standing] ?? "not available"})`), each.standing !== "working"])], "");
  model.required = true;
  const frequency = choices("frequency", [["daily", "Every day"], ["weekly", "On chosen days of the week"], ["monthly", "On a day of the month"], ["once", "Once"]], "daily");
  const area = choices("zone", timeZones().map((name) => [name, name.replaceAll("_", " ")]), zone());
  const missed = choices("missed", [["withinHour", "Run it if it’s less than an hour late"], ["skip", "Skip it"], ["latest", "Run the latest one when Home is back"]], "withinHour");
  const time = field("Time", { name: "time", type: "time", value: "08:00" });
  const tomorrow = new Date(Date.now() + 86400000);
  const at = field("Date and time", { name: "at", type: "datetime-local", value: `${tomorrow.getFullYear()}-${two(tomorrow.getMonth() + 1)}-${two(tomorrow.getDate())}T08:00` });
  const days = h("fieldset", {}, h("legend", {}, "Days"), h("div", { className: "row days" }, weekdays.map((name, index) =>
    h("label", { className: "check" }, h("input", { type: "checkbox", name: "weekday", value: index + 1 }), name))));
  const weeks = h("label", {}, "How many weeks apart", choices("weeks", Array.from({ length: 8 }, (_, index) => [String(index + 1), index ? `Every ${index + 1} weeks` : "Every week"]), "1"));
  const day = field("Day of the month", { name: "day", type: "number", min: 1, max: 31, step: 1, inputMode: "numeric", value: 1 });
  const dayNote = h("p", { className: "quiet" }, "In a shorter month, it’s the last day.");
  const show = () => {
    const kind = frequency.value;
    for (const [part, kinds] of [[time, ["daily", "weekly", "monthly"]], [at, ["once"]], [days, ["weekly"]], [weeks, ["weekly"]], [day, ["monthly"]], [dayNote, ["monthly"]]]) {
      part.hidden = !kinds.includes(kind);
      // A hidden field must not hold back the form.
      for (const control of part.querySelectorAll("input, select")) control.disabled = part.hidden;
    }
  };
  /// The times as the server takes them. It checks them again.
  const when = () => {
    const data = new FormData(form), kind = frequency.value, result = { frequency: kind, zone: area.value, missed: missed.value };
    if (kind === "once") {
      const found = momentIn(data.get("at"), area.value);
      if (found === undefined) throw new Error(data.get("at") ? "Clocks go forward then, so that time doesn’t exist. Choose another one." : "Choose a date and time.");
      return { ...result, at: found / 1000 };
    }
    if (!data.get("time")) throw new Error("Choose a time.");
    const [hour, minute] = data.get("time").split(":").map(Number);
    if (kind === "weekly") {
      const chosen = data.getAll("weekday").map(Number);
      if (!chosen.length) throw new Error("Choose at least one day.");
      return { ...result, hour, minute, weekdays: chosen, weeks: Number(data.get("weeks")) };
    }
    return { ...result, hour, minute, ...kind === "monthly" && { day: Number(data.get("day")) } };
  };

  const preview = h("div", { role: "status" });
  let asked = 0;
  const look = h("button", { type: "button", onclick: () => run(look, problem, async () => {
    if (day.lastChild.disabled === false && !day.lastChild.reportValidity()) return;
    const turn = ++asked, timing = when();
    const { dates } = await api("POST", "/tasks/preview", timing);
    if (turn !== asked) return;
    const say = (date, timeZone) => new Date(date).toLocaleString(undefined, { weekday: "short", day: "numeric", month: "short", year: "numeric", hour: "numeric", minute: "2-digit", timeZone, timeZoneName: "short" });
    preview.replaceChildren(h("p", {}, dates.length > 1 ? "The next runs would be:" : "It would run:"),
      h("ol", {}, dates.map((date) => h("li", {}, say(date, timing.zone), timing.zone !== zone() && h("small", {}, "Here: " + say(date, zone()))))),
      h("p", { className: "quiet" }, "Nothing is saved or sent yet."));
  }) }, "Show the next runs");
  /// What was shown no longer fits what is chosen.
  const stale = () => { asked++; preview.replaceChildren(); };

  const save = h("button", { type: "submit", className: "main" }, "Save question");
  const chooseFiles = files.length > 0 && h("details", { className: "about" }, h("summary", {}, "Files it may use"),
    h("p", { className: "quiet" }, "Matching passages go to the provider each time it runs."),
    h("ul", { className: "models" }, files.map(({ entry, shared }) => h("li", {}, h("label", {}, h("input", { type: "checkbox", name: "file", value: entry.id }),
      h("span", {}, entry.title, h("small", {}, describe(entry) + (shared ? " · Shared" : ""))))))));
  const form = h("form", { className: "panel question", onsubmit: (event) => {
    event.preventDefault();
    run(save, problem, async () => {
      const data = new FormData(form), chosen = models[model.value], timing = when();
      const amount = data.get("amount").trim(), currency = data.get("currency").trim();
      done(await api("POST", "/tasks", { name: data.get("name"), prompt: data.get("prompt"), provider: chosen.providerID, model: chosen.model, files: data.getAll("file"), when: timing,
        limit: { tokens: Math.round(Number(data.get("tokens")) * 1000), ...amount && { amount }, ...currency && { currency } } }));
    }, "Question saved. It isn’t approved, so nothing is sent.");
  } }, field("Name", { name: "name", maxLength: 60, autocomplete: "off" }),
  h("label", {}, "What to ask", h("textarea", { name: "prompt", rows: 4, required: true, maxLength: 32000 })),
  h("label", {}, "Model", model), h("p", { className: "quiet" }, "No other model is used in its place. One that hasn’t answered here can be chosen after you try it in a chat."), chooseFiles,
  h("label", {}, "Run", frequency), days, weeks, day, dayNote, time, at, h("label", {}, "Time zone", area),
  h("label", {}, "If Home was off at that time", missed), h("div", { className: "row" }, look), preview,
  field("Most it may use in a month, in thousands of tokens", { name: "tokens", type: "number", min: 0.001, max: 1000000, step: 0.001, inputMode: "decimal" }),
  h("fieldset", {}, h("legend", {}, "Most it may cost in a month (optional)"), h("div", { className: "row cap" },
    h("label", {}, "Amount", h("input", { name: "amount", inputMode: "decimal", autocomplete: "off", maxLength: 20, placeholder: "2.50" })),
    h("label", {}, "Currency", h("input", { name: "currency", autocomplete: "off", autocapitalize: "characters", spellcheck: false, maxLength: 3, placeholder: "USD" }))),
  h("p", { className: "quiet" }, "This needs a price for the model, which an admin enters. Costs are estimates.")),
  h("p", { className: "quiet" }, "A saved question can’t be edited, and it runs only after you approve it separately."), problem,
  h("div", { className: "row" }, save, h("button", { type: "button", onclick: cancel }, "Cancel")));
  for (const part of [frequency, area, missed, days, weeks, day, time, at]) part.addEventListener("input", () => { show(); stale(); });
  show();
  return form;
}

function rowProblem() { return h("p", { className: "bad", role: "alert", hidden: true }); }

function runRow(run, take) {
  const problem = rowProblem();
  const late = new Date(run.finished) - new Date(run.due) > 120000;
  return h("li", { "data-row": "digest-" + run.id, tabIndex: -1 }, h("div", { className: "head" },
    h("div", {}, h("strong", {}, run.name), isNew("digest", run.id) && [" ", h("span", { className: "badge" }, "New")], h("small", {}, (run.scheduled ? "Scheduled for " + dueTime(run) : "Run by hand, " + moment(run.due)) + (late ? `, ran ${moment(run.finished, run.zone)}` : ""))),
    sureButton("Remove", "Remove this result?", problem, async () => take(await api("DELETE", "/runs/" + run.id)), "Result removed.")), problem,
  run.problem ? h("p", { className: "bad" }, run.problem) : !run.lines.length ? h("p", { className: "quiet" }, "Nothing open. Every checklist item is done.")
    : h("ul", { className: "lines" }, run.lines.map((line) => h("li", {}, line.text === undefined ? h("span", { className: "quiet" }, "This text was removed or changed.")
      : [h("span", {}, line.text.trim()), " ", h("button", { type: "button", className: "link", onclick: () => openReader(line.source, line.ordinal ?? 0) }, `${line.title}, line ${line.line}`)]))));
}

const stateName = { active: "", paused: "Paused after moving to this Mac", stopped: "Stopped", done: "Done", missed: "The time passed while Home was off", failed: "Stopped, because a file was removed" };

function scheduleRow(schedule, take) {
  const problem = rowProblem();
  const set = (active) => (event) => run(event.currentTarget, problem, async () => take(await api("PATCH", "/schedules/" + schedule.id, { active })), active ? "Schedule started." : "Schedule stopped.");
  const theirs = schedule.awaitsHandoff, asking = h("div", {});
  const over = theirs && state.account.role === "owner" && h("button", { type: "button", onclick: () => {
    asking.replaceChildren(takeOverPanel(schedule, take, () => { asking.replaceChildren(); over.focus(); }));
    asking.querySelector("h3").focus();
  } }, "Take over…");
  const again = !theirs && ["paused", "stopped"].includes(schedule.state) || (schedule.state === "failed" && schedule.timing.frequency !== "once");
  return h("li", { "data-row": schedule.id }, h("div", { className: "head" },
    h("div", {}, h("strong", {}, schedule.name), h("small", {}, rhythm(schedule.timing) + ". " + (theirs ? "Paused here. localGPT.app may still run it" : schedule.next ? "Next: " + moment(schedule.next, schedule.timing.zone) : stateName[schedule.state]))),
    h("div", { className: "row" }, schedule.state === "active" && h("button", { type: "button", onclick: set(false) }, "Stop"), again && h("button", { type: "button", onclick: set(true) }, "Start again"), over,
      sureButton("Remove", "Remove this schedule?", problem, async () => take(await api("DELETE", "/schedules/" + schedule.id)), "Schedule removed."))), problem, asking);
}

/// The app's schedule ends for good, so this says so and asks for a yes of its own.
function takeOverPanel(schedule, take, close) {
  const problem = rowProblem();
  const yes = h("button", { type: "button", className: "main", onclick: () => run(yes, problem, async () => {
    const next = await api("POST", "/migration/schedules/" + schedule.id, {}), mine = next.schedules.find(({ id }) => id === schedule.id);
    take(next);
    tell(mine?.next ? `Home runs it now. Next: ${moment(mine.next, mine.timing.zone)}.` : "localGPT.app doesn’t run it any more. No run is left in Home either.");
  }) }, "Stop it there, run it here");
  return h("div", { className: "panel", role: "group", "aria-label": `Take over ${schedule.name}`, onkeydown: (event) => { if (event.key === "Escape") close(); } },
    h("h3", { tabIndex: -1 }, "Take it over from localGPT.app?"),
    h("ul", { className: "lines" }, h("li", {}, "localGPT.app stops this schedule for good. It can’t be started again there."),
      h("li", {}, "Home goes on after the last run there, so no time runs twice. Home must be on then."),
      h("li", {}, "If Home can’t tell whether localGPT.app still runs it, nothing changes, and it stays paused here.")),
    problem, h("div", { className: "row" }, yes, h("button", { type: "button", onclick: close }, "Cancel")));
}

function digestRow(digest, files, take) {
  const problem = rowProblem();
  const row = h("li", { "data-row": digest.id }, h("div", { className: "head" },
    h("div", {}, h("strong", {}, digest.name), h("small", {}, [...digest.files.map(({ entry }) => entry.title), digest.missing > 0 && `${digest.missing} removed`].filter(Boolean).join(", "))),
    h("div", { className: "row" },
      ...digest.missing > 0 ? [] : [h("button", { type: "button", onclick: (event) => run(event.currentTarget, problem, async () => take(await api("POST", `/digests/${digest.id}/run`, {})), "Done. The result is at the top.") }, "Run now"),
        h("button", { type: "button", onclick: () => { if (!row.querySelector("form")) row.append(scheduleForm(digest, take)); } }, "Schedule"),
        h("button", { type: "button", onclick: () => { state.asking = questionFiles(digest.files); openChat(null); } }, "Ask")],
      files.length > 0 && h("button", { type: "button", onclick: () => { if (!row.querySelector("form")) row.append(digestForm(files, take, digest)); } }, "Edit"),
      sureButton("Remove", "Remove it and its schedules?", problem, async () => take(await api("DELETE", "/digests/" + digest.id)), "Digest removed."))), problem);
  return row;
}

function scheduleForm(digest, take) {
  const problem = rowProblem();
  const two = (number) => String(number).padStart(2, "0");
  const soon = new Date(Date.now() + 5 * 60000);
  const frequency = h("select", { name: "frequency" }, [["daily", "Every day"], ["weekly", "Every week"], ["once", "Once"], ["soon", "In 20 seconds, to try it"]].map(([value, label]) => h("option", { value }, label)));
  const day = h("label", {}, "Day", h("select", { name: "weekday" }, weekdays.map((name, index) => h("option", { value: index + 1 }, name))));
  const time = field("Time", { name: "time", type: "time", value: "08:00" });
  const at = field("Date and time", { name: "at", type: "datetime-local", value: `${soon.getFullYear()}-${two(soon.getMonth() + 1)}-${two(soon.getDate())}T${two(soon.getHours())}:${two(soon.getMinutes())}` });
  const show = () => {
    day.hidden = frequency.value !== "weekly";
    time.hidden = !["daily", "weekly"].includes(frequency.value);
    at.hidden = frequency.value !== "once";
    // A hidden field must not hold back the form.
    for (const part of [time, at]) part.querySelector("input").disabled = part.hidden;
  };
  frequency.addEventListener("change", show);
  show();
  const save = h("button", { type: "submit", className: "main" }, "Save schedule");
  const form = h("form", { className: "panel", onsubmit: (event) => {
    event.preventDefault();
    run(save, problem, async () => {
      const values = Object.fromEntries(new FormData(form));
      const [hour, minute] = (values.time ?? "0:0").split(":").map(Number);
      take(await api("POST", `/digests/${digest.id}/schedules`, { frequency: values.frequency, zone: zone(), hour, minute, weekday: Number(values.weekday),
        at: values.at ? new Date(values.at).getTime() / 1000 : undefined }));
      form.remove();
    }, "Schedule saved.");
  } }, h("label", {}, "Run", frequency), day, time, at, h("p", { className: "quiet" }, `Times are in ${zone()}.`), problem,
  h("div", { className: "row" }, save, h("button", { type: "button", onclick: () => form.remove() }, "Cancel")));
  return form;
}

/// Makes a digest, or changes `old`.
function digestForm(files, take, old) {
  const problem = rowProblem();
  const save = h("button", { type: "submit", className: "main" }, old ? "Save changes" : "Save digest");
  const covered = new Set(old?.files.map(({ entry }) => entry.id));
  const form = h("form", { className: old ? "panel" : "", onsubmit: (event) => {
    event.preventDefault();
    run(save, problem, async () => {
      const data = new FormData(form);
      take(await api(old ? "PUT" : "POST", old ? "/digests/" + old.id : "/digests", { name: data.get("name"), files: data.getAll("file") }));
      // Saved without a change, the row isn't drawn again.
      if (old) form.remove();
    }, old ? "Digest changed." : "Digest saved.");
  } }, field("Name", { name: "name", maxLength: 60, value: old?.name ?? "" }),
  h("fieldset", {}, h("legend", {}, "Texts to cover, up to 4"), h("ul", { className: "models" }, files.map(({ entry, shared }) => h("li", {}, h("label", {}, h("input", { type: "checkbox", name: "file", value: entry.id, checked: covered.has(entry.id) }),
    h("span", {}, entry.title, h("small", {}, describe(entry) + (shared ? " · Shared" : "")))))))), problem,
  h("div", { className: "row" }, save, old && h("button", { type: "button", onclick: () => form.remove() }, "Cancel")));
  return form;
}

/// The cited page as it looks in the PDF.
function pagePicture(id, page) {
  const holder = h("details", { open: true }, h("summary", {}, `Page ${page} as it looks`), h("p", { className: "quiet" }, "Drawing the page…"));
  download(`/files/${id}/pages/${page}`).then((picture) => {
    const reader = new FileReader();
    reader.onload = () => holder.lastChild.replaceWith(h("img", { src: reader.result, alt: `Page ${page}` }));
    reader.readAsDataURL(picture);
  }).catch((error) => { holder.lastChild.textContent = error.message; });
  return holder;
}

const openFiles = () => openPage("files", "Files and facts", async () => {
  let view = await api("GET", "/files");
  const own = h("div", {}), shared = h("div", {}), search = searchSection();
  const take = (next) => { view = next; draw(); };
  const draw = () => {
    search.offer(view.files);
    for (const [holder, isShared] of [[own, false], [shared, true]]) {
      const items = view.files.filter((file) => file.shared === isShared);
      holder.replaceChildren(items.length ? h("ul", { className: "files" }, items.map((file) => fileRow(file, !isShared || view.canShare, take)))
        : h("p", { className: "quiet" }, isShared ? "Nothing is shared yet." : "Nothing here yet. Files you add above and facts you add below appear here."));
    }
  };
  draw();
  return [h("p", { className: "quiet" }, "Ask about these in a chat with + and “Files in Home”. Your own files are for you alone. Everyone here can read and ask about shared ones"
      + (view.canShare ? ", which admins look after." : ". Admins look after them.")),
    onMac && h("p", {}, h("button", { type: "button", className: "link", onclick: () => openMemory() }, "Choose facts that go with every question")),
    search.form, uploadSection(view.canShare, take),
    h("section", { className: "section" }, h("h2", {}, "Yours"), own), h("section", { className: "section" }, h("h2", {}, "Shared with everyone"), shared),
    factSection(view.canShare, take)].filter(Boolean);
});

function fileRow({ entry }, canChange, take, places) {
  const problem = h("p", { className: "bad", role: "alert", hidden: true });
  const row = h("li", { "data-row": entry.id }, h("div", { className: "head" },
    h("div", {}, h("button", { type: "button", className: "link", onclick: () => openReader(entry.id) }, entry.title),
      h("small", {}, describe(entry) + (entry.unreadPages ? ` · ${count(entry.unreadPages, "page")} without readable text` : "") + (places ? " · In " + places : ""))),
    canChange && h("div", { className: "row" },
      entry.kind === "fact" && h("button", { type: "button", onclick: (event) => run(event.currentTarget, problem, async () => {
        if (row.querySelector("form")) return;
        const text = await (await download(`/files/${entry.id}/original`)).text();
        row.append(factForm({ title: entry.title, text }, "Save correction", (form) => api("PUT", "/facts/" + entry.id, form), take));
      }) }, "Edit"),
      sureButton("Remove", "Remove it for good?", problem, async () => take(await api("DELETE", "/files/" + entry.id)), "Removed."))), problem);
  return row;
}

function factForm(old, label, save, take, extra) {
  const problem = h("p", { className: "bad", role: "alert", hidden: true });
  const button = h("button", { type: "submit", className: "main" }, label);
  const form = h("form", { className: "panel", onsubmit: (event) => {
    event.preventDefault();
    run(button, problem, async () => {
      const { title, text, shared } = Object.fromEntries(new FormData(form));
      const next = await save({ title, text, shared: Boolean(shared) });
      form.reset();
      take(next);
    }, "Fact saved.");
  } }, field("Name", { name: "title", maxLength: 200, value: old.title }),
  h("label", {}, "Fact", h("textarea", { name: "text", rows: 3, required: true, maxLength: 60000, defaultValue: old.text })), extra, problem, h("div", { className: "row" }, button));
  return form;
}

/// Every word of a fact. A long one scrolls in a place of its own, also with the keyboard.
const exactly = (title, text) => h("div", { className: "asked", ...text.length > 500 || text.split("\n").length > 8 ? { tabIndex: 0, role: "group", "aria-label": "All words of " + title } : {} }, text);

/// Which facts go with every question this person asks. The first list is the server's own, and a question carries what is in it.
const openMemory = () => openPage("files", "Memory", async () => {
  const projects = await api("GET", "/projects");
  let place = "", memory, files, turn = 0;
  const read = async (where) => {
    const project = where && "?project=" + where;
    // A project's list has its own facts only, so this person's are read beside it.
    const [now, own, others] = await Promise.all([api("GET", "/memory" + project), api("GET", "/files"), where ? api("GET", "/files" + project) : null]);
    return { now, facts: [...own.files.filter((file) => !file.shared), ...others?.files ?? []].filter(({ entry }) => entry.kind === "fact"), shared: own.files.some((file) => file.shared && file.entry.kind === "fact") };
  };
  const load = async (where = place) => {
    const asked = ++turn, next = await read(where);
    // Another place was chosen meanwhile.
    if (asked === turn) take(where, next);
  };
  const take = (where, next) => {
    [place, memory, files] = [where, next.now, next];
    draw();
  };
  const problem = rowProblem(), power = h("div", {}), chosen = h("section", { className: "section" }), others = h("section", { className: "section" });
  const nameOf = (project) => projects.find(({ id }) => id === project)?.name;
  const from = (project) => project ? `Only in ${nameOf(project)}` : "Yours, in every chat";
  const list = (items, empty) => items.length ? h("ul", { className: "files" }, items) : h("p", { className: "quiet" }, empty);
  const put = (id, body) => api("PUT", "/memory/facts/" + id, body);
  /// The button that was pressed is gone, so the keyboard goes on from the fact, or from the list it left.
  const go = (id) => (main.querySelector(`[data-row="fact-${id}"]`) ?? chosen.querySelector("h2")).focus();

  const chosenRow = (fact) => {
    const trouble = rowProblem(), { id, title, text, fingerprint, project, state } = fact;
    return h("li", { "data-row": "fact-" + id, tabIndex: -1 }, h("div", { className: "head" },
      h("div", {}, h("strong", {}, title), " ", h("span", { className: "badge " + (state !== "used" ? "bad" : memory.on ? "good" : "") }, { used: memory.on ? "Goes along" : "Chosen", changed: "Changed", noRoom: "No room" }[state]), h("small", {}, from(project))),
      h("div", { className: "row" },
        state === "changed" && h("button", { type: "button", "aria-label": `Send these new words: ${title}`, onclick: (event) => run(event.currentTarget, trouble, () => agree(id, fingerprint, "The new words are chosen.")) }, "Send these new words"),
        h("button", { type: "button", "aria-label": `Don’t send: ${title}`, onclick: (event) => run(event.currentTarget, trouble, async () => { await put(id, { remember: false }); await load(); go(id); }, "It won’t go with your next question.") }, "Don’t send"))),
    state === "changed" && h("p", { className: "bad" }, "Someone changed it after you agreed, so it isn’t sent. These are the words now:"),
    state === "noRoom" && h("p", { className: "bad" }, "The facts above it fill what fits with a question, so this one isn’t sent."),
    exactly(title, text), trouble);
  };
  /// Says yes to the words with this fingerprint, which are the ones on the page.
  const agree = async (id, fingerprint, done) => {
    try { await put(id, { remember: true, fingerprint }); } catch (error) {
      const next = error.status === 409 && await read(place), now = next && [...next.now.facts, ...next.facts.map(({ entry }) => entry)].find((fact) => fact.id === id);
      if (!now || now.fingerprint === fingerprint) throw error;
      // It isn't what was on the page any more. What it is now is shown, and only another press says yes to that.
      take(place, next);
      const row = main.querySelector(`[data-row="fact-${id}"]`);
      row.append(h("p", { className: "bad", role: "alert" }, "It changed while you were reading, so your yes didn’t count. Read it again."));
      row.focus();
      return;
    }
    await load();
    go(id);
    tell(done);
  };
  const otherRow = ({ entry, project }) => {
    const trouble = rowProblem();
    const row = h("li", { "data-row": "fact-" + entry.id, tabIndex: -1 }, h("div", { className: "head" },
      h("div", {}, h("strong", {}, entry.title), h("small", {}, from(project))),
      h("button", { type: "button", "aria-label": `Choose: ${entry.title}`, onclick: (event) => run(event.currentTarget, trouble, async () => {
        if (row.querySelector(".words")) return;
        const text = await (await download(`/files/${entry.id}/original`)).text();
        row.append(words(entry, project, text, () => row.querySelector(".words").remove()));
        row.querySelector(".words p").focus();
      }) }, "Choose")), trouble);
    return row;
  };
  /// Shows exactly what would be sent, and asks.
  const words = (entry, project, text, close) => {
    const trouble = rowProblem();
    const yes = h("button", { type: "button", className: "main", onclick: () => run(yes, trouble, () => agree(entry.id, entry.fingerprint, memory.on ? "It goes along from your next question on." : "Chosen. It goes along once memory is on.")) }, "Yes, send this");
    const leave = () => { const row = main.querySelector(`[data-row="fact-${entry.id}"]`); close(); row.querySelector("button").focus(); };
    return h("div", { className: "panel words", role: "group", "aria-label": "Send " + entry.title, onkeydown: (event) => { if (event.key === "Escape") leave(); } },
      h("p", { tabIndex: -1 }, `This would go to the provider with every question you ask ${project ? "in " + nameOf(project) : "in a chat"}:`),
      exactly(entry.title, text), trouble, h("div", { className: "row" }, yes, h("button", { type: "button", onclick: leave }, "Cancel")));
  };
  const draw = () => {
    const taken = new Set(memory.facts.map(({ id }) => id)), rest = files.facts.filter(({ entry }) => !taken.has(entry.id)), going = memory.facts.filter(({ state }) => state === "used").length;
    const flip = h("button", { type: "button", className: memory.on ? "" : "main", onclick: () => run(flip, problem, async () => {
      await api("PUT", "/memory", { on: !memory.on });
      await load();
      power.querySelector("button").focus();
    }, memory.on ? "Memory is off." : "Memory is on.") }, memory.on ? "Turn memory off" : "Turn memory on");
    power.replaceChildren(h("p", {}, h("strong", {}, memory.on ? "Memory is on. " : "Memory is off. "), !memory.on ? "No fact goes along by itself." : going ? `${count(going, "fact")} ${going === 1 ? "goes" : "go"} with your questions${place ? " in " + nameOf(place) : ""}.` : "No fact is chosen yet."), h("div", { className: "row" }, flip));
    chosen.replaceChildren(h("h2", { tabIndex: -1 }, memory.on ? "What goes with your questions" : "What would go with your questions"),
      list(memory.facts.map(chosenRow), "Nothing yet. Choose a fact below."),
      memory.facts.length ? h("p", { className: "quiet" }, "A reply that already repeated a fact stays in its chat, and goes along with later questions there. To be sure that a fact isn’t sent any more, delete that chat too.") : "");
    others.replaceChildren(h("h2", {}, "Other facts"), list(rest.map(otherRow), files.facts.length ? "All of them are chosen." : "There are no facts here yet. You can add one under Files and facts."),
      files.shared ? h("p", { className: "quiet" }, "Facts that are shared with everyone here can’t be chosen yet.") : "");
  };
  const where = projects.length > 0 && h("label", {}, "For questions you ask", h("select", { name: "place", onchange: (event) => {
    const select = event.currentTarget;
    problem.hidden = true;
    load(select.value).catch((error) => { select.value = place; problem.textContent = error.message; problem.hidden = false; });
  } }, h("option", { value: "" }, "outside a project"), projects.map(({ id, name }) => h("option", { value: id }, "in " + name))));
  await load();
  return [h("p", { className: "quiet" }, "Facts you choose here go to the provider with every question you ask in a chat, so you don’t have to repeat them. Only you see and change your choice."),
    h("section", { className: "section" }, power, problem, where), chosen, others,
    h("details", { className: "about" }, h("summary", {}, "What to know"), h("p", {}, "Facts add to the tokens of every question, so they count toward your use. Scheduled questions, digests and the offline demo don’t get them. Writing a fact down doesn’t choose it, and no model can choose one."))];
});

const shareChoice = (canShare) => canShare && h("label", { className: "check" }, h("input", { type: "checkbox", name: "shared" }), "Share with everyone here");

function factSection(canShare, take, project) {
  return h("section", { className: "section" }, h("h2", {}, "Add a fact"),
    h("p", { className: "quiet" }, "Something short that you’ve checked, such as an appliance’s model number. A correction is used from the next question on."),
    factForm({ title: "", text: "" }, "Save fact", (form) => api("POST", "/facts", { ...form, project }), take, shareChoice(canShare)));
}

function uploadSection(canShare, take, project) {
  const results = h("ul", { className: "results" });
  const share = shareChoice(canShare);
  const input = h("input", { type: "file", multiple: true, accept: fileTypes, onchange: async () => {
    const files = [...input.files], shared = Boolean(share && share.querySelector("input").checked);
    input.disabled = true;
    results.replaceChildren();
    const same = session.same();
    // One at a time, so a bad file never holds up the others.
    for (const file of files) {
      const line = h("li", {}, `Adding ${file.name}…`);
      results.append(line);
      try {
        const next = await addFile("/files" + (project ? "?project=" + project : shared ? "?shared=true" : ""), file, same);
        line.textContent = `Added ${file.name}.`;
        take(next);
      } catch (error) { line.className = "bad"; line.textContent = `${file.name}: ${error.message}`; }
    }
    input.value = "";
    input.disabled = false;
  } });
  return h("section", { className: "section" }, h("h2", {}, "Add files"), h("p", { className: "quiet" }, "PDF and plain text, up to 50 MB each. Scanned pages can’t be read yet. Files stay encrypted on the home Mac."),
    share, h("label", {}, "Choose files", input), h("div", { role: "status" }, results));
}

/// A project's collections: which one is shown, and the form to make or change one. `take` gets the files after a change,
/// and `draw` shows them after another choice.
function collectionSection(project, take, draw) {
  const path = `/projects/${project}/collections`, problem = rowProblem(), holder = h("div", {});
  let chosen = "", view;
  const now = () => view.collections.find((each) => each.id === chosen);
  const choice = h("select", { onchange: () => { chosen = choice.value; holder.replaceChildren(); problem.hidden = true; draw(); say(now() ? `${count(now().files.length, "file")} in ${now().name}` : "All files"); } });
  /// For the keyboard, when what it was on is gone.
  const near = () => (label.hidden ? add : choice).focus();
  const close = (button) => { holder.replaceChildren(); if (button.hidden) near(); else button.focus(); };
  const change = h("button", { type: "button", onclick: () => open(now(), change) }, "Change collection");
  const remove = sureButton("Delete collection", "Delete it? Its files stay.", problem, async () => {
    const next = await api("DELETE", `${path}/${chosen}`);
    chosen = "";
    holder.replaceChildren();
    take(next);
    near();
  }, "Collection deleted. Its files are still here.");
  const add = h("button", { type: "button", onclick: () => open(null, add) }, "New collection");
  const open = (old, button) => {
    const problem = rowProblem(), save = h("button", { type: "submit", className: "main" }, old ? "Save collection" : "Create collection");
    const name = field("Collection name", { name: "name", maxLength: 60, autocomplete: "off", value: old?.name ?? "" });
    const boxes = view.files.map(({ entry }) => h("li", {}, h("label", {}, h("input", { type: "checkbox", value: entry.id, defaultChecked: Boolean(old?.files.includes(entry.id)) }), h("span", {}, entry.title, h("small", {}, describe(entry))))));
    const form = h("form", { className: "panel", onsubmit: (event) => {
      event.preventDefault();
      run(save, problem, async () => {
        // Only what changed here, because someone else may be sorting too.
        const files = [...form.querySelectorAll("[type=checkbox]")].filter((box) => box.checked !== box.defaultChecked), ids = (on) => files.filter((box) => box.checked === on).map((box) => box.value);
        const next = await (old ? api("PATCH", `${path}/${old.id}`, { name: name.lastChild.value, add: ids(true), remove: ids(false) }) : api("POST", path, { name: name.lastChild.value, files: ids(true) }));
        if (!old) chosen = next.collections.find((each) => !view.collections.some((other) => other.id === each.id))?.id ?? "";
        take(next);
        close(button);
      }, old ? "Collection saved." : "Collection created.");
    } }, name, boxes.length > 0 && h("fieldset", {}, h("legend", {}, "Files and facts in it"), h("ul", { className: "models" }, boxes)), problem,
    h("div", { className: "row" }, save, h("button", { type: "button", onclick: () => close(button) }, "Cancel")));
    holder.replaceChildren(form);
    name.lastChild.focus();
  };
  const label = h("label", {}, "Show", choice);
  return {
    part: h("div", { className: "sorting" }, label, h("div", { className: "row" }, change, remove, add), problem, holder),
    busy: () => holder.childNodes.length > 0 || change.parentNode.querySelector("[data-asking], :disabled"),
    showAll: () => { chosen = ""; },
    /// Returns the collection to show, or nothing for all files.
    offer(next) {
      view = next;
      const held = document.activeElement;
      if (chosen && !now()) { chosen = ""; tell("This collection was deleted. All files are shown."); }
      const options = [["", `All files (${view.files.length})`], ...view.collections.map((each) => [each.id, `${each.name} (${each.files.length})`])];
      if (JSON.stringify(options) !== JSON.stringify([...choice.options].map((each) => [each.value, each.textContent]))) choice.replaceChildren(...options.map(([value, text]) => h("option", { value }, text)));
      choice.value = chosen;
      label.hidden = !view.collections.length;
      change.hidden = remove.hidden = !chosen;
      if ([choice, change, remove].includes(held) && held.closest("[hidden]")) near();
      return now();
    },
  };
}

/// Searches this person's own and shared files, or only a project's.
function searchSection(project) {
  const problem = h("p", { className: "bad", role: "alert", hidden: true });
  const results = h("div", { role: "status" });
  const button = h("button", { type: "submit", "data-busy": "Searching…" }, "Search");
  const input = h("input", { type: "search", name: "text", required: true, maxLength: 500, "aria-label": "Search files and facts", placeholder: "Search files and facts" });
  const chosen = new Set();
  const summary = h("summary", {}), choices = h("ul", { className: "models" });
  const ask = h("button", { type: "button", onclick: () => { state.asking = questionFiles(known.filter(({ entry }) => chosen.has(entry.id))); openChat(null); } }, "Ask about these");
  const label = () => {
    summary.textContent = chosen.size ? `Only in ${count(chosen.size, "chosen file")}` : "Choose which to search or ask about";
    ask.hidden = !chosen.size;
  };
  const scope = h("details", {}, summary, choices, ask);
  // A project's collection, whose files are then the only ones here.
  let within, known = [];
  const offer = (files, collection) => {
    known = files;
    if (within?.id !== collection?.id) results.replaceChildren();
    within = collection;
    input.placeholder = collection ? "Search in " + collection.name : "Search files and facts";
    input.setAttribute("aria-label", input.placeholder);
    for (const id of chosen) if (!files.some(({ entry }) => entry.id === id)) chosen.delete(id);
    scope.hidden = !files.length;
    choices.replaceChildren(...files.map(({ entry, shared }) => h("li", {}, h("label", {}, h("input", { type: "checkbox", checked: chosen.has(entry.id), onchange: (event) => {
      if (event.target.checked) chosen.add(entry.id); else chosen.delete(entry.id);
      // Earlier results came from another choice.
      results.replaceChildren();
      label();
    } }), h("span", {}, entry.title, h("small", {}, describe(entry) + (shared ? " · Shared" : "")))))));
    label();
  };
  const form = h("form", { className: "search", onsubmit: (event) => {
    event.preventDefault();
    run(button, problem, async () => {
      const found = await api("POST", "/files/search", { text: input.value, files: chosen.size ? [...chosen] : within?.files, project });
      results.replaceChildren(found.length ? h("ul", { className: "files" }, found.map((item) => h("li", {},
        h("button", { type: "button", className: "link", onclick: () => openReader(item.source, item.ordinal, undefined) }, `${item.title}, ${item.place}`),
        h("small", {}, item.text.slice(0, 240) + (item.text.length > 240 ? "…" : "")))))
        : h("p", { className: "quiet" }, "Nothing matches these words."));
    });
  } }, h("div", { className: "row" }, input, button), scope, problem, results);
  return { form, offer };
}

// A small Markdown reader that builds elements directly. Unknown syntax stays as plain text.

const inlinePattern = new RegExp([
  /\\([!-/:-@[-`{-~])/, // 1: an escaped mark
  /(`+)([^`]|[^`][\s\S]*?[^`])\2(?!`)/, // 3: code
  /\*\*([^\s*](?:[\s\S]*?[^\s*])?)\*\*/, // 4: strong
  /(?<![\w*])\*([^\s*](?:[^*]*[^\s*])?)\*(?![\w*])/, // 5: emphasis
  /(?<!\w)__([^\s_](?:[\s\S]*?[^\s_])?)__(?!\w)/, // 6: strong
  /(?<!\w)_([^\s_](?:[^_]*[^\s_])?)_(?!\w)/, // 7: emphasis
  /~~([^\s~](?:[^~]*[^\s~])?)~~/, // 8: struck out
  /\[([^\]]+)\]\((https?:\/\/[^\s)]+)\)/, // 9, 10: a link
  /<?(https?:\/\/[^\s<>"]*[^\s<>"'.,;:!?)\]*_~])>?/, // 11: a bare address
  /<br\s*\/?>/, // a line break, which models use in tables
].map((part) => part.source).join("|"), "g");

const webLink = (address, content) => h("a", { href: address, target: "_blank", rel: "noopener noreferrer", title: address }, content);

function inline(text) {
  const nodes = [];
  let end = 0;
  for (const match of text.matchAll(inlinePattern)) {
    if (match.index > end) nodes.push(text.slice(end, match.index));
    end = match.index + match[0].length;
    if (match[1] !== undefined) nodes.push(match[1]);
    else if (match[3] !== undefined) nodes.push(h("code", {}, match[3].trim() || match[3]));
    else if (match[4] ?? match[6]) nodes.push(h("strong", {}, inline(match[4] ?? match[6])));
    else if (match[5] ?? match[7]) nodes.push(h("em", {}, inline(match[5] ?? match[7])));
    else if (match[8] !== undefined) nodes.push(h("s", {}, inline(match[8])));
    else if (match[10] !== undefined) nodes.push(webLink(match[10], inline(match[9])));
    else if (match[11] !== undefined) nodes.push(webLink(match[11], match[11]));
    else nodes.push(h("br"));
  }
  if (end < text.length) nodes.push(text.slice(end));
  return nodes;
}

/// Splits a table row at its bars, but not at escaped ones or those inside code.
function cells(line) {
  const parts = [""];
  for (const [piece] of line.trim().replace(/^\||(?<!\\)\|$/g, "").matchAll(/\\\||(`+)[^`]+\1(?!`)|[\s\S]/g)) {
    if (piece === "|") parts.push(""); else parts[parts.length - 1] += piece === "\\|" ? "|" : piece;
  }
  return parts.map((cell) => cell.trim());
}

const item = /^(\s*)(?:([-*+])|(\d{1,9})[.)])\s+(.*)$/;

function markdown(text, depth = 0) {
  if (depth > 20) return [h("p", {}, text)];
  const lines = text.replace(/\r\n?/g, "\n").split("\n");
  const blocks = [];
  let at = 0;
  const starts = (line) => /^\s*(```|~~~)|^#{1,6}\s|^\s*>|^\s*([-*_])(\s*\2){2,}\s*$/.test(line) || item.test(line);
  while (at < lines.length) {
    const line = lines[at];
    const fence = line.match(/^(\s*)(`{3,}|~{3,})\s*([\w+#.-]*)[^`]*$/);
    if (!line.trim()) { at++; continue; }
    if (fence) {
      const code = [];
      const [, indent, marks, language] = fence;
      const closes = (line) => { const end = line.trim(); return end.length >= marks.length && end === marks[0].repeat(end.length); };
      for (at++; at < lines.length && !closes(lines[at]); at++) code.push(lines[at].startsWith(indent) ? lines[at].slice(indent.length) : lines[at].trimStart());
      at++;
      blocks.push(codeBlock(code.join("\n"), language));
    } else if (/^#{1,6}\s/.test(line)) {
      const [, marks, title] = line.match(/^(#+)\s+(.*?)\s*#*$/) ?? [null, "#", line];
      blocks.push(h(marks.length < 3 ? "h3" : "h4", {}, inline(title)));
      at++;
    } else if (/^\s*([-*_])(\s*\1){2,}\s*$/.test(line)) {
      blocks.push(h("hr"));
      at++;
    } else if (/^\s*>/.test(line)) {
      const quote = [];
      for (; at < lines.length && /^\s*>/.test(lines[at]); at++) quote.push(lines[at].replace(/^\s*> ?/, ""));
      blocks.push(h("blockquote", {}, markdown(quote.join("\n"), depth + 1)));
    } else if (item.test(line)) {
      const [, indent, bullet, number] = line.match(item);
      const entries = [];
      for (; at < lines.length; at++) {
        const next = lines[at].match(item);
        if (next && next[1].length <= indent.length) {
          if (next[1].length < indent.length || Boolean(next[2]) !== Boolean(bullet)) break;
          entries.push([next[4]]);
        } else if (!lines[at].trim()) {
          const after = lines[at + 1] ?? "";
          if (!after.trim() || (!item.test(after) && !/^\s{2,}/.test(after))) break;
          entries.at(-1).push("");
        } else if (next || /^\s{2,}/.test(lines[at])) {
          entries.at(-1).push(lines[at].slice(Math.min(lines[at].search(/\S/), indent.length + 2)));
        } else if (starts(lines[at]) || !lines[at - 1].trim()) break;
        else entries.at(-1).push(lines[at]);
      }
      const contents = entries.map((entry) => {
        const task = entry[0].match(/^\[([ xX])\]\s+(.*)$/);
        if (task) entry[0] = task[2];
        const inside = markdown(entry.join("\n"), depth + 1);
        if (task) inside.unshift(h("input", { type: "checkbox", checked: task[1] !== " ", disabled: true, "aria-label": task[1] !== " " ? "Done" : "Not done" }));
        if (task) return h("li", { className: "task" }, inside[1]?.tagName === "P" ? [inside[0], h("span", {}, ...inside[1].childNodes), ...inside.slice(2)] : inside);
        return h("li", {}, inside[0]?.tagName === "P" ? [...inside[0].childNodes, ...inside.slice(1)] : inside);
      });
      blocks.push(bullet ? h("ul", {}, contents) : h("ol", { start: Number(number) }, contents));
    } else if (line.includes("|") && /^\s*\|?\s*:?-+:?\s*(\|\s*:?-+:?\s*)*\|?\s*$/.test(lines[at + 1] ?? "") && lines[at + 1].includes("|")) {
      const head = cells(line);
      const sides = cells(lines[at + 1]).map((mark) => /^:-+:$/.test(mark) ? "center" : /^-+:$/.test(mark) ? "right" : "");
      const rows = [];
      for (at += 2; at < lines.length && lines[at].includes("|"); at++) rows.push(cells(lines[at]));
      blocks.push(h("div", { className: "table", tabIndex: 0, role: "region", "aria-label": "Table" }, h("table", {},
        h("thead", {}, h("tr", {}, head.map((cell, index) => h("th", { scope: "col", className: sides[index] ?? "" }, inline(cell))))),
        h("tbody", {}, rows.map((row) => h("tr", {}, head.map((_, index) => h("td", { className: sides[index] ?? "" }, inline(row[index] ?? "")))))))));
    } else {
      const paragraph = [];
      do paragraph.push(lines[at++]); while (at < lines.length && lines[at].trim() && !starts(lines[at]));
      blocks.push(h("p", {}, paragraph.flatMap((part, index) => index ? [h("br"), ...inline(part)] : inline(part))));
    }
  }
  return blocks;
}

/// A button that copies text exactly as it was written, and says whether that worked.
function copyButton(label, text) {
  const said = h("span", { "aria-live": "polite" }, label);
  const button = h("button", { type: "button", className: "plain copy", onclick: async () => {
    try { await navigator.clipboard.writeText(text); said.textContent = "Copied"; } catch { said.textContent = "Couldn’t copy"; }
    setTimeout(() => { said.textContent = label; }, 1500);
  } }, said);
  return button;
}

const codeWords = new Set(("abstract as async await bool boolean break case catch char class const continue def default defer del do double elif else enum except export "
  + "extends extension false False final finally float fn for foreach from func function global go guard if implements import in init int interface is lambda let long "
  + "match mut namespace new nil None not null or and override package pass private protected protocol pub public raise return self Self short static string struct super "
  + "switch then this throw throws true True try type typeof undefined union unless until use using var virtual void where while with yield echo fi done esac local "
  + "SELECT FROM WHERE INSERT INTO VALUES UPDATE SET DELETE CREATE TABLE JOIN LEFT INNER ON GROUP ORDER BY LIMIT AND OR NOT NULL AS").split(" "));
const hashComments = /^(python|py|ruby|rb|bash|sh|shell|zsh|yaml|yml|toml|r|perl|make|makefile|dockerfile|elixir)$/;
const plainText = /^(|text|txt|plain|plaintext|markdown|md|output|console|diff|html|xml|css|scss)$/;

/// Colors comments, strings, numbers and common keywords. It only sorts text into spans, so the code stays as written.
function colored(code, language) {
  const name = language.toLowerCase();
  if (plainText.test(name) || code.length > 50000) return [code];
  const comment = hashComments.test(name) ? "(?<![^\\s])#.*" : name === "sql" || name === "lua" ? "--.*" : "(?<!:)\\/\\/.*|\\/\\*[\\s\\S]*?(?:\\*\\/|$)";
  const pattern = new RegExp(`(${comment})|("""[\\s\\S]*?"""|"(?:\\\\.|[^"\\\\\\n])*"|'(?:\\\\.|[^'\\\\\\n])*'|\`(?:\\\\.|[^\`\\\\])*\`)|\\b(\\d[\\w.]*)|([A-Za-z_]\\w*)`, "g");
  const nodes = [];
  let end = 0;
  for (const match of code.matchAll(pattern)) {
    const kind = match[1] !== undefined ? "comment" : match[2] !== undefined ? "string" : match[3] !== undefined ? "number" : codeWords.has(match[4]) ? "word" : null;
    if (!kind) continue;
    nodes.push(code.slice(end, match.index), h("span", { className: "code-" + kind }, match[0]));
    end = match.index + match[0].length;
  }
  return [...nodes, code.slice(end)];
}

function codeBlock(code, language) {
  return h("div", { className: "code" }, h("div", {}, h("span", { className: "quiet" }, language), copyButton("Copy code", code)),
    h("pre", { tabIndex: 0, role: "region", "aria-label": language ? `Code, ${language}` : "Code" }, h("code", {}, colored(code, language))));
}

// Requests (#175–#177): something an adult asks Home to look after until they say it is done. Each is private to its
// reporter, who may share chosen lines with one adult and ask them to take it on. The page title and the address never
// hold a request's words, because a browser keeps them in its history.

const requestStates = { open: "Open", awaitingConfirmation: "Waiting for you to check the fix", resolved: "Fixed", cancelled: "Cancelled" };
const requestEvents = { created: "Reported", changed: "Changed", proposedFix: "Said it is fixed", result: "Found", stillBroken: "Still broken", confirmed: "Confirmed fixed", cancelled: "Cancelled" };
const shareAnswers = { waiting: "asked to take it on", accepted: "took it on", declined: "declined to take it on" };
const shareFields = [["title", "What it is"], ["nextStep", "Next step"], ["checkAt", "When to check"]];
const requestDraft = "localgpt.requestDraft";

/// Offered in the menu only where requests are on, to adults, on the Mac. Other devices can't reach their addresses yet.
let requestsTurn = 0;
async function offerRequests() {
  const button = document.querySelector("#requests"), mine = ++requestsTurn, id = state.account?.id;
  if (!button) return;
  if (!state.account || isChild() || !onMac) { button.hidden = true; return; }
  const on = await api("GET", "/features").then((view) => view?.requests === true, () => false);
  if (mine === requestsTurn && state.account?.id === id && !isChild()) button.hidden = !on;
}

/// Runs an action on a request. When someone changed it meanwhile, says so and offers the latest.
async function actOnRequest(button, problem, action, done) {
  let stale = false;
  await run(button, problem, async () => {
    try { await action(); } catch (error) { stale = error.status === 409; throw error; }
  }, done);
  if (stale && problem.isConnected) problem.append(" ", h("button", { type: "button", className: "link", onclick: () => openRequests() }, "Show the latest"));
}

const localTime = (date) => {
  const two = (number) => String(number).padStart(2, "0");
  return `${date.getFullYear()}-${two(date.getMonth() + 1)}-${two(date.getDate())}T${two(date.getHours())}:${two(date.getMinutes())}`;
};
/// An ISO time from a date and time field, or an empty string for none.
const isoFrom = (value) => value ? new Date(value).toISOString() : "";

const openRequests = () => openPage("requests", "Requests", async () => {
  const mine = opening;
  let [requests, shared, people] = await Promise.all([api("GET", "/requests"), api("GET", "/shared"), api("GET", "/requests/people")]);
  const yours = h("div", {}), received = h("div", {});
  const take = (changed) => { requests = requests.some(({ id }) => id === changed.id) ? requests.map((item) => item.id === changed.id ? changed : item) : [changed, ...requests]; draw(); };

  const history = (request) => h("details", {}, h("summary", {}, "What happened"),
    h("ul", { className: "lines" }, request.evidence.map((entry) => h("li", {}, `${requestEvents[entry.kind] ?? entry.kind} by ${entry.by}, ${moment(entry.at)}`, entry.text && [": ", entry.text]))));

  const sharePanel = (request, holder) => {
    const problem = rowProblem();
    const to = h("select", { name: "to" }, people.map((person) => h("option", { value: person.id }, person.name)));
    const boxes = shareFields.map(([id, label]) => h("label", { className: "check" },
      h("input", { type: "checkbox", name: id, checked: id === "title", disabled: id === "title" || (id === "nextStep" ? !request.nextStep : id === "checkAt" && !request.checkAt) }), label));
    const handoff = h("label", { className: "check" }, h("input", { type: "checkbox", name: "handoff" }), "Ask them to take it on");
    const shown = h("div", { className: "plugin-preview", hidden: true });
    const choice = () => ({ to: to.value, fields: shareFields.map(([id]) => id).filter((id, index) => boxes[index].querySelector("input").checked), handoff: handoff.querySelector("input").checked });
    const look = h("button", { type: "submit" }, "Preview");
    const panel = h("form", { className: "share", onsubmit: (event) => {
      event.preventDefault();
      actOnRequest(look, problem, async () => {
        const preview = await api("POST", `/requests/${request.id}/share`, choice());
        const send = h("button", { type: "button", className: "primary" }, "Share with " + preview.recipientName);
        send.addEventListener("click", () => actOnRequest(send, problem, async () => {
          take(await api("POST", `/requests/${request.id}/shares`, { ...choice(), answerBy: preview.answerBy ?? "", fingerprint: preview.fingerprint }));
        }, `Shared with ${preview.recipientName}.`));
        shown.replaceChildren(h("h4", { tabIndex: -1 }, `${preview.recipientName} will see exactly this`),
          h("dl", {}, preview.lines.flatMap((line) => [h("dt", {}, line.label), h("dd", {}, line.field === "checkAt" ? moment(line.value) : line.value)])),
          h("p", { className: "quiet" }, preview.handoff ? `They’ll be asked to take it on, and have until ${moment(preview.answerBy)} to answer. Until they accept, it stays yours.`
            : "Nothing is asked of them. Your private note and the history stay with you."),
          h("div", { className: "row" }, send, h("button", { type: "button", onclick: () => { panel.remove(); holder.focus(); } }, "Cancel")));
        shown.hidden = false;
        shown.querySelector("h4").focus();
      });
    } }, people.length ? [h("label", {}, "Share with", to), h("fieldset", {}, h("legend", {}, "What they see"), boxes), handoff, problem, h("div", { className: "row" }, look,
      h("button", { type: "button", onclick: () => { panel.remove(); holder.focus(); } }, "Cancel"))]
      : h("p", { className: "quiet" }, "There’s no other adult in this home to share with."), shown);
    return panel;
  };

  const requestRow = (request) => {
    const problem = rowProblem();
    const step = (label, body, done, className) => {
      const button = h("button", { type: "button", className }, label);
      button.addEventListener("click", () => actOnRequest(button, problem, async () => take(await api("POST", `/requests/${request.id}/steps`, { version: request.version, ...body })), done));
      return button;
    };
    const withWords = (label, title, stepName, done) => h("button", { type: "button", onclick: (event) => {
      const words = h("textarea", { name: "text", rows: 3, required: true, maxLength: 500 });
      ask(title, "Save", async ({ text }) => take(await api("POST", `/requests/${request.id}/steps`, { version: request.version, step: stepName, text })), done,
        () => (event.target.isConnected ? event.target : main.querySelector("h1")).focus(), h("label", {}, "In a few words", words));
      words.focus();
    } }, label);
    const edit = h("button", { type: "button", onclick: () => {
      const back = () => (edit.isConnected ? edit : main.querySelector("h1")).focus();
      const { dialog } = ask("Change this request", "Save", async (values) => take(await api("PATCH", `/requests/${request.id}`, {
        version: request.version, title: values.title, nextStep: values.nextStep, checkAt: isoFrom(values.checkAt), note: values.note })), "Request changed.", back,
      field("What needs looking after", { name: "title", maxLength: 200, autocomplete: "off", value: request.title }),
      h("label", {}, "Next step", h("input", { name: "nextStep", maxLength: 300, autocomplete: "off", value: request.nextStep })),
      h("label", {}, "Check again", h("input", { name: "checkAt", type: "datetime-local", value: request.checkAt ? localTime(new Date(request.checkAt)) : "" })),
      h("label", {}, "Private note, only for you", h("textarea", { name: "note", rows: 2, maxLength: 500, value: request.note })));
      dialog.querySelector("input").focus();
    } }, "Change");
    const share = h("button", { type: "button", onclick: () => {
      const open = row.querySelector("form.share");
      if (open) { open.remove(); return; }
      share.after(sharePanel(request, share));
      row.querySelector("form.share select, form.share button")?.focus();
    } }, "Share");
    const closed = request.state === "resolved" || request.state === "cancelled";
    const actions = closed ? [sureButton("Remove", "Remove it for good?", problem, async () => { requests = await api("DELETE", "/requests/" + request.id); draw(); }, "Request removed.")]
      : request.state === "awaitingConfirmation"
        ? [step("It’s fixed", { step: "confirm" }, "Marked as fixed. Reminders stop.", "primary"), withWords("Still broken", "What’s still wrong?", "stillBroken", "It stays open."), edit, share]
        : [withWords("Say it’s fixed", "What was done?", "fix", "Now check it, then say whether it’s fixed."), edit, share];
    // Like sureButton, but a tab that shows an old version is offered the latest.
    if (!closed) actions.push(askTwice("Cancel request", "Cancel it?", (button) => actOnRequest(button, problem,
      async () => take(await api("POST", `/requests/${request.id}/steps`, { version: request.version, step: "cancel" })), "Request cancelled.")));
    const shares = request.shares.filter((item) => !item.withdrawn).map((item) => {
      const wrong = rowProblem();
      return h("li", {}, h("span", {}, `${item.recipient} sees ${item.lines.map((line) => line.label.toLowerCase()).join(", ")}`,
        item.handoff ? `, ${item.ranOut ? "didn’t answer in time" : shareAnswers[item.answer]}` : ""), " ",
        sureButton("Withdraw", "Withdraw it?", wrong, async () => take(await api("DELETE", `/requests/${request.id}/shares/${item.id}`)), `${item.recipient} no longer sees it.`), wrong);
    });
    const row = h("section", { className: "section request", "data-row": "request-" + request.id },
      h("div", { className: "head" }, h("h3", {}, request.title), h("span", { className: "badge" }, requestStates[request.state])),
      h("p", {}, request.responsible === state.account.name ? "You have the next step." : `${request.responsible} has the next step.`, request.nextStep && [" ", request.nextStep]),
      request.checkAt && h("p", { className: "quiet" }, "Check again " + moment(request.checkAt)),
      h("p", { className: "quiet" }, "Done when: " + request.closing),
      request.note && h("p", { className: "quiet" }, "Only you see this: " + request.note),
      shares.length > 0 && h("ul", { className: "lines shared-with", "aria-label": "Shared with" }, shares),
      h("div", { className: "row" }, actions), problem, history(request));
    return row;
  };

  const receivedRow = (item) => {
    const problem = rowProblem();
    const answer = (accept) => {
      const button = h("button", { type: "button", className: accept ? "primary" : "" }, accept ? "Take it on" : "Decline");
      button.addEventListener("click", () => actOnRequest(button, problem, async () => {
        const changed = await api("POST", `/shared/${item.id}/answer`, { accept });
        shared = shared.map((other) => other.id === changed.id ? changed : other);
        draw();
      }, accept ? `It’s yours now. ${item.from} can still see it.` : `Declined. It stays with ${item.from}.`));
      return button;
    };
    const fixed = h("button", { type: "button", onclick: () => {
      const words = h("textarea", { name: "text", rows: 3, required: true, maxLength: 500 });
      ask("What was done?", "Save", async ({ text }) => { await api("POST", `/shared/${item.id}/fix`, { text }); }, `${item.from} will be asked to check it.`,
        () => (fixed.isConnected ? fixed : main.querySelector("h1")).focus(), h("label", {}, "In a few words", words));
      words.focus();
    } }, "Say it’s fixed");
    const title = item.lines.find((line) => line.field === "title")?.value ?? "";
    const waiting = item.handoff && item.answer === "waiting" && !item.ranOut;
    return h("section", { className: "section request", "data-row": "shared-" + item.id },
      h("div", { className: "head" }, h("h3", {}, title), h("span", { className: "quiet" }, "From " + item.from)),
      h("dl", {}, item.lines.filter((line) => line.field !== "title").flatMap((line) => [h("dt", {}, line.label), h("dd", {}, line.field === "checkAt" ? moment(line.value) : line.value)])),
      waiting ? h("p", {}, `${item.from} asks you to take this on. Answer by ${moment(item.answerBy)}.`)
        : item.handoff && h("p", { className: "quiet" }, item.ranOut ? `The time to answer has passed, so it’s still ${item.from}’s.` : item.answer === "accepted" ? "You took this on." : `You declined, so it stays with ${item.from}.`),
      h("div", { className: "row" }, waiting && [answer(true), answer(false)], item.answer === "accepted" && fixed), problem);
  };

  const draw = () => {
    yours.replaceChildren(...(requests.length ? requests.map(requestRow) : [h("p", { className: "quiet" }, "Nothing yet. Say what needs looking after above.")]));
    received.replaceChildren(...(shared.length ? shared.map(receivedRow) : [h("p", { className: "quiet" }, "Nothing has been shared with you.")]));
  };

  // A new request keeps one key until it has arrived, so sending it again after a lost answer makes no second one.
  const problem = rowProblem();
  const title = field("What needs looking after", { name: "title", maxLength: 200, autocomplete: "off", placeholder: "Kitchen tap dripping again" });
  const nextStep = h("label", {}, "Next step", h("input", { name: "nextStep", maxLength: 300, autocomplete: "off" }));
  const checkAt = h("label", {}, "Check again", h("input", { name: "checkAt", type: "datetime-local" }));
  const note = h("label", {}, "Private note, only for you", h("textarea", { name: "note", rows: 2, maxLength: 500 }));
  const add = h("button", { type: "submit" }, "Add request");
  const form = h("form", { className: "section", onsubmit: (event) => {
    event.preventDefault();
    const submission = sessionStorage.getItem(requestDraft) ?? crypto.randomUUID();
    sessionStorage.setItem(requestDraft, submission);
    const values = Object.fromEntries(new FormData(form));
    actOnRequest(add, problem, async () => {
      take(await api("POST", "/requests", { submission, title: values.title, nextStep: values.nextStep, checkAt: isoFrom(values.checkAt), note: values.note }));
      sessionStorage.removeItem(requestDraft);
      form.reset();
    }, "Request added. It’s private until you share it.");
  } }, h("h2", {}, "Something to look after"), title, nextStep, checkAt, note, problem, h("div", { className: "row" }, add));

  draw();
  refreshPage = async (turn) => {
    const busy = () => mine !== turn || turn !== opening || main.querySelector("[data-asking], :disabled, form.share, dialog[open]");
    if (busy()) return;
    const before = [requests, shared], next = await Promise.all([api("GET", "/requests"), api("GET", "/shared")]).catch((error) => {
      // Turned off meanwhile: nothing of it stays in view.
      if (error.status === 404 && turn === opening) { openChat(null); tell("Requests are off in this home now."); }
      return null;
    });
    if (next && !busy() && before[0] === requests && before[1] === shared && JSON.stringify(next) !== JSON.stringify(before)) { [requests, shared] = next; draw(); }
  };
  return [h("p", { className: "quiet" }, "Home keeps each request until you say it’s done. Only you see yours, unless you share part of one."),
    form, h("h2", {}, "Yours"), yours, h("h2", {}, "Shared with you"), received];
});

// Providers

const presets = [
  { label: "OpenAI", kind: "openai", keys: "https://platform.openai.com/api-keys" },
  { label: "Anthropic", kind: "anthropic", keys: "https://platform.claude.com/settings/keys" },
  { label: "Google Gemini", kind: "compatible", address: "https://generativelanguage.googleapis.com/v1beta/openai", keys: "https://aistudio.google.com/apikey" },
  { label: "NVIDIA", kind: "compatible", address: "https://integrate.api.nvidia.com/v1", keys: "https://build.nvidia.com/settings/api-keys" },
  { label: "Another provider", kind: "compatible", address: "", other: true },
];

const openAdmin = () => openPage("admin", "Providers and models", async () => {
  let [providers, instructions] = await Promise.all([api("GET", "/admin/providers"), api("GET", "/admin/instructions")]);
  const refreshModels = async () => takeModels(await api("GET", "/models"));
  const sections = h("div", {});
  const draw = () => sections.replaceChildren(...providers.map((provider) => providerSection(provider, async (changed) => {
    providers = changed ? providers.map((other) => other.id === changed.id ? changed : other) : providers.filter((other) => other.id !== provider.id);
    await refreshModels();
    if (!changed) draw();
  })));
  draw();
  return [h("p", { className: "quiet" }, "Keys are encrypted on this Mac and never shown again. Only the models you turn on appear in chat."),
    sections,
    addSection(async (provider) => { providers.push(provider); await refreshModels(); draw(); }, !providers.length),
    instructionsSection(instructions)];
});

/// Runs an action with its button disabled, and shows what went wrong beside it. `done` confirms a change that is easy to miss.
async function run(button, problem, action, done) {
  const label = button.textContent, row = button.closest("[data-row]")?.dataset.row;
  button.disabled = true;
  problem.hidden = true;
  if (button.dataset.busy) button.textContent = button.dataset.busy;
  try {
    await action();
    if (done && state.account) tell(done);
  } catch (error) {
    problem.textContent = error.message;
    // What this button acts on is gone, so the page is out of date.
    if (error.status === 404 && reopen && main.contains(problem)) problem.append(" ", h("button", { type: "button", className: "link", onclick: reopen }, "Show the latest"));
    problem.hidden = false;
    // It may have been in a project that this person can't use any more.
    if (error.status === 404 && state.project) readProjects().catch(() => {});
  }
  button.textContent = label;
  button.disabled = false;
  // A disabled button loses the keyboard's place. It returns there. If the button is gone, it goes to the same row of
  // the list, or to the top. Only an open window can take it while there is one.
  if (document.activeElement !== document.body) return;
  const place = document.querySelector("dialog[open]") ?? main;
  const same = row ? [...place?.querySelectorAll(`[data-row="${CSS.escape(row)}"] :is(input[readonly], button)`) ?? []] : [];
  (button.isConnected && !button.closest("[hidden]") ? button
    : same.find((other) => other.readOnly || other.textContent === label) ?? same[0] ?? place?.querySelector("h1, .head button"))?.focus({ preventScroll: true });
}

function addSection(added, open) {
  const problem = h("p", { className: "bad", role: "alert", hidden: true });
  const type = h("select", { name: "type" }, presets.map((preset, index) => h("option", { value: index }, preset.label)));
  const name = field("Name", { name: "name", maxLength: 60, value: presets[0].label });
  const address = field("Web address", { name: "address", placeholder: "https://…/v1", autocapitalize: "off", spellcheck: false });
  const key = field("API key", { name: "key", type: "password", autocomplete: "off" });
  const save = h("button", { type: "submit", className: "main", "data-busy": "Connecting…" }, "Connect");
  const change = () => {
    const preset = presets[type.value];
    name.lastChild.value = preset.other ? "" : preset.label;
    address.hidden = preset.kind !== "compatible";
    // A known provider needs nothing but a key.
    more.open = Boolean(preset.other);
    help.replaceChildren(...preset.keys ? ["Get a key from ", h("a", { href: preset.keys, target: "_blank", rel: "noopener noreferrer" }, preset.label + "’s website"), ", then paste it here."]
      : ["Works with any service that offers an OpenAI-compatible address, including a model running on this Mac."]);
    address.lastChild.required = preset.kind === "compatible";
    address.lastChild.value = preset.address ?? "";
    key.lastChild.required = !preset.other;
  };
  const more = h("details", {}, h("summary", {}, "Name and address"), h("div", { className: "fields" }, name, address));
  const help = h("p", { className: "quiet" });
  type.addEventListener("change", change);
  change();
  const form = h("form", { className: "panel", hidden: !open, onsubmit: (event) => {
    event.preventDefault();
    run(save, problem, async () => {
      const values = Object.fromEntries(new FormData(form));
      const provider = await api("POST", "/admin/providers", { name: values.name, kind: presets[values.type].kind, address: values.address || null, key: values.key });
      form.reset();
      change();
      form.hidden = true;
      toggle.hidden = false;
      await added(provider);
    }, "Connected. Now turn on a model.");
  } }, h("label", {}, "Provider", type), help, key, more, problem, h("div", { className: "row" }, save));
  const toggle = h("button", { type: "button", hidden: open, onclick: () => { form.hidden = false; toggle.hidden = true; type.focus(); } }, "Add a provider");
  return h("section", { className: "section" }, toggle, form);
}

const providerProblems = {
  key: ["Key not accepted", "Replace the key, or check on the provider’s website that it is still active. Then test a model."],
  billing: ["Out of credit", "Add credit or raise the spending limit on the provider’s website. Then test a model."],
  limit: ["Too many messages", "The provider asked to slow down. Wait a little before the next message."],
  unavailable: ["Having problems", "The trouble is on the provider’s side. Try again later."],
  connection: ["Can’t be reached", "Check this Mac’s internet connection and the provider’s address."],
};

/// How the provider did when it was last used, and what to do about a problem.
function healthLines({ health, keyProven, keyEnding }) {
  const [word, advice] = providerProblems[health.problem] ?? [health.connected ? "Connected" : "Not used yet"];
  return [h("p", {}, h("span", { className: "badge " + (health.problem ? "bad" : health.connected ? "good" : "") }, word), " ",
      h("span", { className: "quiet" }, [health.problem && "Since " + moment(health.failed), health.connected && "Last connected " + moment(health.connected)].filter(Boolean).join(" · "))),
    advice && h("p", {}, advice),
    !health.problem && !keyProven && keyEnding && h("p", { className: "quiet" }, "The key is saved but not proven yet, because this provider lists its models without checking it. Test a model to be sure.")];
}

function providerSection(provider, changed) {
  const problem = h("p", { className: "bad", role: "alert", hidden: true });
  const health = h("div", { className: "health" });
  const count = h("span", { className: "quiet" });
  const models = h("ul", { className: "models" });
  // Which models show their details, and what their last test said. Both outlast a redraw.
  const opened = new Set(), results = new Map();
  let all = false;
  const more = h("button", { type: "button", className: "plain", onclick: () => {
    const before = models.children.length;
    all = true;
    draw();
    // This button is gone now, so the keyboard goes on from the first model that wasn't there.
    if (document.activeElement === document.body || document.activeElement === more) (models.children[before]?.querySelector("input:enabled, summary") ?? search).focus();
  } });
  const hint = h("span", { className: "quiet" });
  const search = h("input", { type: "search", placeholder: "Find a model", "aria-label": "Find a model from " + provider.name, oninput: () => draw() });
  const path = "/admin/providers/" + provider.id;
  const take = async (next) => { provider = next; draw(); await changed(next); };
  const summarize = () => {
    const on = provider.models.filter((model) => model.enabled).length;
    count.textContent = on ? `${on} of ${provider.models.length} models on` : "No models are on yet. Turn on the ones you want in chat.";
    health.replaceChildren(...healthLines(provider).filter(Boolean));
  };
  const draw = () => {
    const wanted = search.value.trim().toLowerCase();
    const likely = (model) => model.enabled || (provider.documented?.length ? provider.documented.includes(model.id) : model.canChat);
    const matching = provider.models.filter((model) => (friendly(model.id, model.label) + " " + model.id).toLowerCase().includes(wanted));
    const found = wanted || all ? matching : matching.filter(likely);
    const hidden = matching.length - found.length;
    more.hidden = !hidden;
    more.textContent = `Show ${hidden} more`;
    hint.hidden = !hidden;
    hint.textContent = provider.documented?.length ? "Showing models that NVIDIA documents for chat." : "Models that aren’t for chat are hidden.";
    const rank = (model) => (model.enabled ? 0 : 10) + (model.canChat ? [1, 0, 2, 3][model.trial] : 4);
    found.sort((a, b) => rank(a) - rank(b));
    summarize();
    models.replaceChildren(...found.slice(0, 200).map(modelRow));
    if (!found.length) {
      const exact = search.value.trim();
      models.append(h("li", {}, h("label", {}, exact
        ? h("button", { type: "button", onclick: (event) => run(event.currentTarget, problem, async () => { search.value = ""; opened.add(exact); await take(await api("PUT", path + "/models", { model: exact, enabled: true })); }) }, `Turn on “${exact}”`)
        : "This provider listed no models. Type a model ID above to add it.")));
    }
  };
  const modelRow = (model) => {
    const name = friendly(model.id, model.label), { word, className } = standing(model);
    const twin = provider.models.some((other) => other !== model && friendly(other.id, other.label) === name);
    const badge = h("span", { className: "badge " + className }, word);
    const details = h("details", { open: opened.has(model.id), ontoggle: () => { if (details.open) opened.add(model.id); else opened.delete(model.id); } },
      h("summary", { "aria-label": "Details of " + name }, "Details"), modelDetails(model, name));
    return h("li", {}, h("label", {}, h("input", { type: "checkbox", checked: model.enabled, disabled: !model.canChat, onchange: (event) => choose(model, event.currentTarget, details) }),
      h("span", {}, name, twin && h("small", {}, model.id)), badge), details);
  };
  const modelDetails = (model, name) => {
    const wrong = h("p", { className: "bad", role: "alert", hidden: true });
    const past = results.get(model.id);
    const go = h("button", { type: "button", className: "main", "data-busy": "Testing…", onclick: () => run(go, wrong, async () => {
      const result = await api("POST", path + "/test", { model: model.id });
      results.set(model.id, result);
      await take(result.provider);
      tell(result.worked ? `${name} works.` : `${name} didn’t pass the test.`);
      // The row was drawn again. The keyboard goes on from its new button.
      [...models.querySelectorAll("[data-model]")].find((node) => node.dataset.model === model.id)?.focus();
    }) }, model.trial === 0 ? "Send a test" : "Test again");
    go.dataset.model = model.id;
    return h("div", { className: "fields" },
      h("p", { className: "quiet" }, "Model ID: ", h("code", {}, model.id)),
      model.source !== "listed" && h("p", { className: "quiet" }, model.source === "manual" ? "Added by hand. The provider doesn’t list it." : "No longer in the provider’s list, so it may stop working."),
      past ? h("p", { className: past.worked ? "" : "bad" }, past.message) : standing(model).about && h("p", { className: "quiet" }, standing(model).about),
      model.canChat && h("p", { className: "quiet" }, `A test sends one short message to ${provider.name}, which may charge a small amount for it. Nothing from your chats is sent.`),
      wrong, model.canChat && h("div", { className: "row" }, go));
  };
  const choose = async (model, box, details) => {
    box.disabled = true;
    problem.hidden = true;
    try {
      const next = await api("PUT", path + "/models", { model: model.id, enabled: box.checked });
      provider = next;
      summarize();
      await changed(next);
      // Offers the test at the moment it is useful. Nothing is sent until it is asked for.
      if (box.checked && model.trial === 0) details.open = true;
    } catch (error) {
      box.checked = !box.checked;
      problem.textContent = error.message;
      problem.hidden = false;
    }
    box.disabled = false;
    // A disabled box loses the keyboard's place too.
    if (document.activeElement === document.body) box.focus({ preventScroll: true });
  };

  // A failed attempt changes what is known about the provider too.
  const refresh = h("button", { type: "button", "data-busy": "Checking…", onclick: () => run(refresh, problem, async () => {
    try { await take(await api("POST", path + "/refresh", {})); } catch (error) {
      const latest = (await api("GET", "/admin/providers").catch(() => [])).find((other) => other.id === provider.id);
      if (latest) await take(latest);
      throw error;
    }
  }, "Connected. The list is up to date.") }, "Check connection");
  const keyInput = field("New API key", { type: "password", autocomplete: "off" });
  const ending = h("span", { className: "quiet" });
  const drawKey = () => { ending.textContent = provider.address.replace("https://", "") + (provider.keyEnding ? " · key ending " + provider.keyEnding : " · no key"); };
  const saveKey = h("button", { type: "submit", className: "main", "data-busy": "Connecting…" }, "Replace key");
  const replace = h("button", { type: "button", onclick: () => { keyForm.hidden = false; keyInput.lastChild.focus(); } }, "Replace key");
  const closeKey = () => { keyForm.reset(); keyForm.hidden = true; replace.focus(); };
  const keyForm = h("form", { className: "panel", hidden: true, onsubmit: (event) => {
    event.preventDefault();
    run(saveKey, problem, async () => {
      const next = await api("PATCH", path, { key: keyInput.lastChild.value });
      results.clear();
      await take(next);
      closeKey();
      drawKey();
    }, "Key replaced. Models need testing again.");
  } }, keyInput, h("p", { className: "quiet" }, "What was known about each model is cleared, because another key may not have the same access."),
  h("div", { className: "row" }, saveKey, h("button", { type: "button", onclick: closeKey }, "Cancel")));
  const remove = sureButton("Remove", "Remove it and its key?", problem, async () => { await api("DELETE", path); await changed(null); }, "Provider removed.");
  draw();
  drawKey();
  return h("section", { className: "section" },
    h("div", { className: "head" }, h("h2", {}, provider.name), h("div", { className: "row" }, refresh,
      replace, remove)),
    ending, health, keyForm, problem,
    h("div", { className: "row" }, count), search, models, h("div", { className: "row" }, hint, more));
}

function instructionsSection({ text, standard }) {
  const problem = h("p", { className: "bad", role: "alert", hidden: true });
  const input = h("textarea", { rows: 5, value: text, oninput: () => { saved.textContent = ""; } });
  const saved = h("span", { className: "quiet", role: "status" });
  const save = h("button", { type: "submit" }, "Save instructions");
  return h("section", { className: "section" }, h("form", { onsubmit: (event) => {
    event.preventDefault();
    run(save, problem, async () => {
      await api("PUT", "/admin/instructions", { text: input.value });
      saved.textContent = "Saved. New messages will use this.";
    });
  } }, h("label", {}, "Instructions for every chat", input),
  h("p", { className: "quiet" }, "Sent to the provider with each message, along with the date and time, and the names of the model and provider, so the AI can say where it runs. Don’t put anything private here."),
  problem, h("div", { className: "row" }, save,
    h("button", { type: "button", onclick: () => { input.value = standard; saved.textContent = "Not saved yet."; } }, "Use the standard text"), saved)));
}

// People

/// A button that asks once more before it acts, so nothing happens by accident.
/// Going elsewhere takes the question back. The button losing focus doesn't count, because in Safari pressing it does that.
function askTwice(label, question, action, className = "danger") {
  const calm = (event) => {
    if (event.type === "keydown" && event.key !== "Escape") return;
    // A press on the button itself, or focus passing to something around it.
    if (event.type === "pointerdown" && button.contains(event.target)) return;
    if (event.type === "focusin" && event.target.contains(button)) return;
    reset();
  };
  const reset = () => {
    button.textContent = label;
    delete button.dataset.asking;
    for (const type of ["pointerdown", "focusin", "keydown"]) document.removeEventListener(type, calm, true);
  };
  const button = h("button", { type: "button", className, onclick: () => {
    if (button.textContent === question) {
      reset();
      action(button);
    } else {
      button.textContent = question;
      button.dataset.asking = "";
      button.focus(); // Safari doesn't focus a clicked button, and Return should confirm.
      for (const type of ["pointerdown", "focusin", "keydown"]) document.addEventListener(type, calm, true);
    }
  } }, label);
  return button;
}

const sureButton = (label, question, problem, action, done) => askTwice(label, question, (button) => run(button, problem, action, done));

/// Leaves the chat and shows a page once its content has loaded.
async function openPage(id, title, load) {
  const turn = ++opening;
  hush();
  state.reply?.abort();
  state.reply = null;
  state.chat = null;
  reopen = () => openPage(id, title, load);
  const arrived = expect(turn, title);
  let content;
  try {
    await checkAccount();
    if (turn !== opening) return;
    content = await load();
  } catch (error) {
    content = trouble(error, reopen);
    if (error.status === 404 && turn === opening) readProjects().catch(() => {});
  }
  arrived();
  if (turn !== opening || !state.account) return;
  settled = turn;
  drawList(id);
  show(title, null, null, h("div", { className: "scroll" }, h("div", { className: "column" }, content)));
  // Says which page this is, and lets the keyboard go on from its top.
  main.querySelector("h1").focus();
}

const roleNames = { owner: "Owner", admin: "Admin", member: "Member", child: "Child" };

const openPeople = () => openPage("people", "People", async () => {
  const mine = opening;
  let [view, devices] = await Promise.all([api("GET", "/admin/people"), deviceList(false), lookAfterChildren()]);
  const list = h("div", {});
  let news, fresh = null;
  const draw = () => { news = state.children; list.replaceChildren(...view.people.map((entry) => personSection(entry, view, take, fresh))); };
  /// `rules` are those of a child who was just invited.
  const take = (next, rules = null) => { view = next; fresh = rules; draw(); };
  draw();
  refreshPage = async (turn) => {
    // Never under someone's hands: a new link is shown only once, and a question may be waiting for its answer.
    const busy = () => mine !== turn || turn !== opening || view.linkFor || list.querySelector("[data-asking], :disabled");
    if (mine === turn && turn === opening) await devices?.look();
    if (busy()) return;
    const before = view, next = await api("GET", "/admin/people");
    if (!busy() && view === before && JSON.stringify([next, state.children]) !== JSON.stringify([view, news])) take(next);
  };
  return [h("p", { className: "quiet" }, "Members can chat. Admins can also manage providers, models and members. The owner manages everyone. "
    + (view.canInviteChildren ? "The owner and admins are the parents of a child’s account and set its rules." : "No page here shows another person’s chats.")),
    list, devices?.node, onMac ? inviteSection(view, take)
      : h("p", { className: "quiet" }, "Invite people on the Mac where Home runs. Invitations and links for a new password open only there."
        + (view.canInviteChildren ? " A child’s rules, questions and chats are there too." : "")),
    onMac && view.canInviteChildren && h("section", { className: "section" }, h("h2", {}, "How Home talks with children"),
      h("p", {}, "Home’s replies to a child, the notes to you, the topics and the rules for each age are one text, for every child in this home."),
      h("div", { className: "row" }, h("button", { type: "button", onclick: openGuide }, "Read or change the text")))].filter(Boolean);
});

/// Parts of Home that start off. Each says what it does before anyone turns it on, and what ends before it is turned off.
const features = [
  { id: "children", title: "Children’s accounts",
    about: "Invite a child in People. You choose the models, hours, limits and topics for each child, and the owner and admins can read a child’s chats.",
    before: "Home checks each question of a child with the AI before it’s answered. No check catches everything, so look at the chats now and then. Providers have age rules of their own, and Home shows them before you allow one.",
    after: "Turning this off stops children’s replies at once, and they can’t ask until it’s on again. Their accounts, chats and rules are kept.",
    ask: "Stop children from asking?" },
  { id: "questions", title: "Scheduled questions",
    about: "Everyone except children can have Home ask a question by itself at set times, under Digests.",
    before: "These are sent while nobody is watching, and the provider may charge for them. Each question has a monthly limit, and nothing is sent until its person approves it.",
    after: "Turning this off sends no more of them. An answer that is already on its way still arrives. The questions and their results are kept.",
    ask: "Send no more questions?" },
  { id: "requests", title: "Requests",
    about: "Adults can ask Home to look after something, like a dripping tap, until they say it’s done. Each request is private to the person who made it, who can share chosen parts of it with another adult.",
    before: "Home doesn’t act on requests by itself yet. It keeps them, and who has the next step.",
    after: "Turning this off hides everyone’s requests. They are kept, and come back when it’s on again.",
    ask: "Hide all requests?" },
];

const openFeatures = () => openPage("features", "Features", async () => {
  const mine = opening, list = h("div", {});
  let on = await api("GET", "/features");
  const part = ({ id, title, about, before, after, ask }) => {
    const problem = rowProblem();
    const set = (value) => async () => { on = await api("PUT", "/admin/features", { [id]: value }); draw(); lookAfterChildren(); offerRequests(); };
    return h("section", { className: "section", "data-row": id },
      h("div", { className: "head" }, h("h2", {}, title), h("span", { className: "quiet" }, on[id] ? "On" : "Off")),
      h("p", {}, about), h("p", { className: "quiet" }, on[id] ? after : before), problem,
      h("div", { className: "row" }, on[id] ? sureButton("Turn off", ask, problem, set(false), `${title} are off.`)
        : askTwice("Turn on", "Turn on for this home?", (button) => run(button, problem, set(true), `${title} are on.`), "")));
  };
  const devices = () => h("section", { className: "section", "data-row": "devices" },
    h("div", { className: "head" }, h("h2", {}, "Access from other devices"), h("span", { className: "quiet" }, on.devices ? "On" : "Off")),
    h("p", {}, "Open this home on phones and other computers, through a private network that you set up."),
    state.account.role === "owner" ? h("div", { className: "row" }, h("button", { type: "button", onclick: () => openAccess() }, on.devices ? "Change access" : "Set up access"))
      : h("p", { className: "quiet" }, "Only the owner can change this."));
  const draw = () => list.replaceChildren(...features.map(part), devices());
  draw();
  refreshPage = async (turn) => {
    const busy = () => mine !== turn || turn !== opening || list.querySelector("[data-asking], :disabled");
    if (busy()) return;
    const before = on, next = await api("GET", "/features");
    if (!busy() && on === before && JSON.stringify(next) !== JSON.stringify(on)) { on = next; draw(); }
  };
  return [h("p", { className: "quiet" }, "Each of these starts off. You can turn it on or off at any time, and nothing is lost."), list];
});

/// Plain words for the permissions that Home's connectors ask for. Any other name is shown as the server gives it.
const scopeNames = { "playlists.read": "See your playlists" };

/// Each connection has two separate answers. The owner decides whether it is available in this home at all. Each person
/// then decides, only for themselves, whether to connect their own account, after reading what it asks to do. Names,
/// labels and permissions come from the server and are shown as text.
const openConnections = () => openPage("connections", "Connections", async () => {
  const mine = opening, list = h("div", {});
  let view = await api("GET", "/connections"), connecting = null;
  const path = (item, rest = "") => "/connections/" + encodeURIComponent(item.id) + rest;
  const take = (next) => { view = next; connecting = null; draw(); };
  const card = (item) => {
    const problem = rowProblem();
    const status = !item.enabled ? "Not available" : !item.linked ? "Not connected" : item.online ? "Connected" : "Can’t be reached";
    const scopes = (item.scopes ?? []).length ? h("ul", { className: "scopes" }, item.scopes.map((scope) => h("li", {}, scopeNames[scope] ?? scope))) : h("p", { className: "quiet" }, "It asks for nothing else.");
    const connect = (label) => h("button", { type: "button", className: label === "Connect" ? "main" : "", onclick: () => {
      connecting = item.id;
      draw();
      list.querySelector(`[data-row="connection-${CSS.escape(item.id)}"] .consent button`)?.focus();
    } }, label);
    const consent = () => h("div", { className: "consent panel", role: "group", "aria-label": `Connect ${item.name}` },
      h("p", {}, `Connecting lets Home use your own ${item.name} account for you. It asks to:`), scopes,
      h("p", { className: "quiet" }, "Only you see what it reads. Nobody else in this home can use your account, and you can disconnect at any time."),
      h("div", { className: "row" },
        h("button", { type: "button", className: "main", onclick: (event) => run(event.currentTarget, problem, async () => take(await api("POST", path(item, "/link"), { consent: true, scopes: item.scopes ?? [] })), `${item.name} connected.`) }, "Allow and connect"),
        h("button", { type: "button", onclick: () => {
          connecting = null;
          draw();
          list.querySelector(`[data-row="connection-${CSS.escape(item.id)}"] .yours button`)?.focus();
        } }, "Cancel")));
    // Turning a connection off for the home leaves each person's link, which only they can remove.
    const yours = !item.enabled && item.linked
      ? [h("p", {}, "It’s off for this home, so Home doesn’t use your account now."),
        h("p", { className: "quiet" }, "Still connected as ", h("strong", {}, item.accountLabel || "your account"), ". Only you can disconnect it."),
        h("div", { className: "row" }, sureButton("Disconnect", "Disconnect your account?", problem, async () => take(await api("DELETE", path(item, "/link"))), `${item.name} disconnected.`))]
      : !item.enabled
      ? h("p", { className: "quiet" }, view.canManage ? "It’s off for this home, so nobody can connect it." : "The owner hasn’t made this available in this home.")
      : connecting === item.id ? consent()
      : item.linked ? [h("p", {}, "Connected as ", h("strong", {}, item.accountLabel || "your account"), "."),
        !item.online && h("p", { className: "warning" }, "Home can’t reach this account right now. Nothing new is read until it can. You can reconnect, or try again later."),
        h("div", { className: "row" }, !item.online && connect("Reconnect"),
          sureButton("Disconnect", "Disconnect your account?", problem, async () => take(await api("DELETE", path(item, "/link"))), `${item.name} disconnected.`))]
      : [h("p", { className: "quiet" }, "Not connected. Nothing is read until you connect your own account."), h("div", { className: "row" }, connect("Connect"))];
    const home = view.canManage && h("div", { className: "home" }, h("h3", {}, "For this home"),
      h("p", { className: "quiet" }, item.enabled ? "Available. Each person decides for themselves whether to connect." : "Not available. Turning it on lets each person choose to connect their own account. It connects nobody."),
      h("div", { className: "row" }, item.enabled
        ? sureButton("Turn off for everyone", "Turn off for everyone?", problem, async () => take(await api("PUT", "/admin/connections/" + encodeURIComponent(item.id), { enabled: false })), `${item.name} is off for this home.`)
        : h("button", { type: "button", onclick: (event) => run(event.currentTarget, problem, async () => take(await api("PUT", "/admin/connections/" + encodeURIComponent(item.id), { enabled: true })), `${item.name} is available in this home.`) }, "Make available")));
    return h("section", { className: "section connection", "data-row": "connection-" + item.id },
      h("div", { className: "head" }, h("h2", {}, item.name), h("span", { className: "quiet" }, status)),
      item.purpose && h("p", {}, item.purpose),
      connecting !== item.id && [h("p", { className: "quiet" }, item.enabled && item.linked ? "It can:" : "It would ask to:"), scopes],
      h("div", { className: "yours" }, h("h3", {}, "Yours"), yours), problem, home);
  };
  const draw = () => list.replaceChildren(...(view.connections.length ? view.connections.map(card) : [h("p", { className: "quiet" }, "There are no connections in this home yet.")]));
  draw();
  refreshPage = async (turn) => {
    const busy = () => mine !== turn || turn !== opening || connecting || list.querySelector("[data-asking], :disabled");
    if (busy()) return;
    let next;
    try { next = await api("GET", "/connections"); } catch (error) {
      if ([403, 404].includes(error.status) && mine === opening) loseConnections();
      return;
    }
    if (!busy() && JSON.stringify(next) !== JSON.stringify(view)) take(next);
  };
  return [h("p", { className: "quiet" }, "Connect your own accounts so Home can use them for you. Each connection is yours alone, and you can disconnect at any time."), list];
});

/// The words and choices for every child, as one text. What someone typed and didn't save waits here until they sign out.
const openGuide = () => openPage("people", "How Home talks with children", async () => {
  const mine = opening, problem = rowProblem(), notice = h("div", {}), about = h("p", { className: "quiet" });
  let view = await api("GET", "/admin/children/guide");
  const input = h("textarea", { rows: 24, required: true, oninput: () => note() });
  const save = h("button", { type: "submit", className: "main" }, "Save");
  const undo = askTwice("Undo my changes", "Lose what you typed?", () => { state.guide = null; take(view); input.focus(); });
  const standard = askTwice("Use the app’s text", "Replace all of it here?", () => { input.value = view.standard; note(); tell("Nothing is saved yet. Read it, then save."); });
  const newer = askTwice("Show the newer text", "Lose what you typed?", async (button) => run(button, problem, async () => { const next = await api("GET", "/admin/children/guide"); state.guide = null; take(next); }));
  /// Keeps what differs from the text in use, together with the version that it began from.
  function note() {
    state.guide = input.value === view.text ? null : { text: input.value, fingerprint: view.fingerprint };
    undo.hidden = !state.guide;
    standard.hidden = input.value === view.standard;
    about.textContent = state.guide ? "You have changes that aren’t saved." : view.text === view.standard ? "This is the text that came with the app." : "This home has its own text.";
  }
  function take(next) {
    view = next;
    input.value = view.text;
    newer.hidden = true;
    const wrong = view.problem;
    notice.replaceChildren(wrong ? h("p", { className: "warning" }, h("strong", {}, `The file has a mistake in line ${wrong.line}. `), wrong.message + " Home goes on with the last good text, which is below. ",
      wrong.text && h("button", { type: "button", className: "link", onclick: () => { input.value = wrong.text; note(); toLine(input, wrong.line); } }, "Correct the file’s text")) : "");
    note();
  }
  const kept = state.guide;
  take(view);
  if (kept) {
    input.value = kept.text;
    note();
    // Someone else's change since then isn't saved over without a look.
    state.guide = kept;
    if (kept.fingerprint !== view.fingerprint) { view = { ...view, fingerprint: kept.fingerprint }; newer.hidden = false; }
  }
  refreshPage = async (turn) => {
    const next = await api("GET", "/admin/children/guide");
    if (mine === turn && turn === opening && !state.guide && !save.disabled && next.fingerprint !== view.fingerprint) take(next);
  };
  return [h("div", { className: "row" }, h("button", { type: "button", onclick: openPeople }, "All people")),
    h("p", {}, "Home uses a change from the next question on, for every child. What you set on a child’s own page still counts for that child."),
    h("p", { className: "quiet" }, "Leave out names and family matters. The instructions and the lists of topics and worries go to the AI provider with a child’s questions."), notice,
    h("form", { onsubmit: (event) => {
      event.preventDefault();
      run(save, problem, async () => {
        try {
          const next = await api("PUT", "/admin/children/guide", { text: input.value, fingerprint: view.fingerprint });
          state.guide = null;
          take(next);
        } catch (error) {
          newer.hidden = error.status !== 409;
          const line = error.status === 400 && error.message.match(/^Line (\d+):/);
          if (line) toLine(input, Number(line[1]));
          throw error;
        }
      }, "Saved. It counts from the next question.");
    } }, h("label", {}, "Text", input), about, problem, h("div", { className: "row" }, save, undo, newer, standard)),
    h("p", { className: "quiet" }, "The same text is in a file on the home Mac, where you can also change it: ", h("code", {}, view.file))];
});

/// Selects a line of a text field and brings it into view. A copy of the field measures how far down it is, because long
/// lines wrap.
function toLine(input, line) {
  const lines = input.value.split("\n"), start = lines.slice(0, line - 1).join("\n").length + (line > 1 ? 1 : 0);
  const copy = input.cloneNode();
  copy.rows = 1;
  copy.value = input.value.slice(0, start);
  copy.setAttribute("aria-hidden", "true");
  copy.style.cssText = `position: absolute; visibility: hidden; height: 0; min-height: 0; width: ${input.offsetWidth}px`;
  input.after(copy);
  const down = copy.scrollHeight;
  copy.remove();
  input.focus({ preventScroll: true });
  input.setSelectionRange(start, start + (lines[line - 1]?.length ?? 0));
  input.scrollTop = down - input.clientHeight / 2;
  input.scrollIntoView({ block: "nearest" });
}

const day = (date) => new Date(date).toLocaleDateString(undefined, { weekday: "long", day: "numeric", month: "long" });

function personSection({ person, isYou, canManage, canChangeRole }, view, take, fresh) {
  const problem = h("p", { className: "bad", role: "alert", hidden: true });
  const path = "/admin/people/" + person.id;
  const status = person.status === "off" ? "Access turned off"
    : person.status === "invited" ? (person.linkExpires ? `Invited, not joined yet. The link works until ${day(person.linkExpires)}.` : "Invited, but the link has expired.")
      : person.linkExpires && `A link for a new password works until ${day(person.linkExpires)}.`;
  const change = (method, end, body) => async () => take(await api(method, path + end, body));
  const button = (label, action, done) => { const control = h("button", { type: "button", onclick: () => run(control, problem, action, done) }, label); return control; };
  const other = person.role === "member" ? "admin" : "member";
  return h("section", { className: "section", "data-row": person.id },
    h("div", { className: "head" }, h("h2", {}, person.name + (isYou ? " (you)" : "")), h("span", { className: "quiet" }, roleNames[person.role])),
    status && h("p", { className: "quiet" }, status), problem,
    view.linkFor === person.id && linkPanel(view.link, person),
    fresh?.id === person.id && childSetUp(person.name, fresh, async (values) => { await api("PATCH", path + "/rules", values); take(view); }),
    person.role === "child" && canManage && childNewsLines(person.id).map((line) => h("p", {}, line)),
    canManage && h("div", { className: "row" },
      onMac && person.role === "child" && h("button", { type: "button", className: "main", onclick: () => openChild(person) }, "Rules and questions"),
      person.status === "off" && button("Turn on access", change("PATCH", "", { access: true }), `${person.name} can sign in again.`),
      onMac && person.status === "invited" && button("New invitation link", change("POST", "/link", {})),
      onMac && person.status === "active" && button("Link for a new password", change("POST", "/link", {})),
      onMac && canChangeRole && person.role === "child" && person.status !== "off" && sureButton("Make member", "End all rules?", problem, change("PATCH", "", { role: "member" }), `${person.name} is now a member, without a child’s rules.`),
      onMac && canChangeRole && person.role === "member" && view.canInviteChildren && person.status !== "off" && sureButton("Make child account", "Close files, projects and schedules?", problem, change("PATCH", "", { role: "child" }), `${person.name} now has a child’s account. Choose a model in its rules.`),
      canChangeRole && person.role !== "child" && person.status !== "off" && button(other === "admin" ? "Make admin" : "Make member", change("PATCH", "", { role: other }), `${person.name} is now ${other === "admin" ? "an admin" : "a member"}.`),
      person.status === "active" && sureButton("Turn off access", "Sign out and turn off?", problem, change("PATCH", "", { access: false }), `${person.name} is signed out and can’t sign in.`),
      person.status === "invited" && sureButton("Cancel invitation", "Cancel it for good?", problem, change("DELETE", ""), "Invitation cancelled.")));
}

function linkPanel(code, person) {
  return copyPanel((person.status === "invited" ? "Invitation for " : "New password link for ") + person.name, `${location.origin}/#join=${code}`,
    `It works once, for 3 days, and is shown only now. Anyone who has it can sign in as ${person.name}, so share it privately. Other devices can’t use it, so open it in a browser on this Mac.`);
}

/// A link that is shown once, with a button that copies it.
function copyPanel(label, address, about) {
  const link = h("input", { readOnly: true, value: address, onfocus: () => link.select() });
  const copy = h("button", { type: "button", className: "main", onclick: async () => {
    try { await navigator.clipboard.writeText(link.value); copy.textContent = "Copied"; } catch { link.focus(); copy.textContent = "Press ⌘C to copy"; }
  } }, "Copy link");
  return h("div", { className: "panel" }, h("label", {}, label, link), h("div", { className: "row" }, copy), h("p", { className: "quiet" }, about));
}

// Devices

/// Home keeps only the day a device was last used, by the world's clock.
function lastUsed(date) {
  const days = Math.floor(Date.now() / 864e5) - Math.floor(new Date(date) / 864e5);
  return days <= 0 ? "Used today" : days === 1 ? "Last used yesterday" : "Last used " + new Date(date).toLocaleDateString(undefined, { day: "numeric", month: "long", year: "numeric", timeZone: "UTC" });
}

/// This person's own devices, or for admins everyone else's. Null for a child, and while Home lets no other devices in and has none.
async function deviceList(yours) {
  if (state.account.role === "child") return null;
  const read = () => api("GET", "/devices");
  let [devices, features] = await Promise.all([read(), api("GET", "/features")]);
  if (!features.devices && !devices.length) return null;
  const node = h("div", {});
  const row = ({ device, person, isThis }) => {
    const problem = rowProblem();
    return h("li", { "data-row": device.id }, h("div", { className: "head" },
      h("div", {}, h("strong", {}, device.name), isThis && [" ", h("span", { className: "badge" }, "This device")],
        h("small", {}, [!yours && person, lastUsed(device.lastUsed), "Added " + new Date(device.added).toLocaleDateString(undefined, { day: "numeric", month: "long", year: "numeric" })].filter(Boolean).join(" · "))),
      sureButton("Remove", isThis ? "Remove and sign out here?" : `Remove ${device.name}?`, problem, async () => {
        await api("DELETE", "/devices/" + device.id);
        if (isThis) { session.end(); addDevice(); } else await look(true);
      }, `${device.name} is signed out and can’t open this home any more.`)), problem);
  };
  const draw = () => {
    const shown = devices.filter((each) => each.isYours === yours);
    if (yours) node.replaceChildren(shown.length ? h("ul", { className: "files" }, shown.map(row)) : h("p", { className: "quiet" }, "You haven’t added another device."));
    else node.replaceChildren(...shown.length ? [h("section", { className: "section" }, h("h2", {}, "Other people’s devices"), h("ul", { className: "files" }, shown.map(row)))] : []);
  };
  /// Draws the list again when it changed, but never under someone's hands. Says how many of them there are now.
  const look = async (now) => {
    const next = await read();
    if (JSON.stringify(next) !== JSON.stringify(devices) && (now || !node.contains(document.activeElement) && !node.querySelector("[data-asking], :disabled"))) { devices = next; draw(); }
    return devices.length;
  };
  draw();
  return { node, look };
}

/// A new device needs a link from the Mac once, so a password alone never opens Home from elsewhere.
function deviceSection(devices) {
  const problem = rowProblem(), link = h("div", {});
  let before = null;
  const make = h("button", { type: "button", onclick: () => run(make, problem, async () => {
    const made = await api("POST", "/devices/code", {});
    before = await devices.look();
    link.replaceChildren(copyPanel("Link for a new device", made.link,
      `Open it on the device before ${new Date(made.expires).toLocaleTimeString(undefined, { hour: "numeric", minute: "2-digit" })}, then enter your name and password there. It works once and is shown only now.`));
    link.querySelector("input").focus();
  }) }, "Make a link for a new device");
  return {
    node: h("section", { className: "section" }, h("h2", {}, "Your devices"),
      h("p", { className: "quiet" }, "Phones, tablets and other computers that can open this home. Remove one that is lost, and it’s signed out at once. The Mac where Home runs isn’t listed."),
      devices.node, onMac ? [problem, h("div", { className: "row actions" }, make), link] : h("p", { className: "quiet" }, "Devices are added on the Mac where Home runs.")),
    /// The link is used up once the device is there.
    async look() { const now = await devices.look(); if (before !== null && now > before) { before = null; link.replaceChildren(); } },
  };
}

function inviteSection({ canInviteAdmins, canInviteChildren }, take) {
  const problem = h("p", { className: "bad", role: "alert", hidden: true });
  const save = h("button", { type: "submit", className: "main" }, "Create invitation");
  const about = h("p", { className: "quiet", hidden: true }, "A child can ask nothing until you choose a model in its rules. Hours, limits and topics start with careful values that you can change.");
  const fit = () => { about.hidden = role.value !== "child"; };
  const role = h("select", { name: "role", onchange: fit }, h("option", { value: "member" }, "Member"),
    canInviteAdmins && h("option", { value: "admin" }, "Admin"), canInviteChildren && h("option", { value: "child" }, "Child"));
  const form = h("form", { className: "panel", onsubmit: (event) => {
    event.preventDefault();
    run(save, problem, async () => {
      const view = await api("POST", "/admin/people", Object.fromEntries(new FormData(form)));
      // The questions about a new child come with its rules. Without them, they are asked on its own page.
      const rules = role.value === "child" ? await api("GET", `/admin/people/${view.linkFor}/rules`).catch(() => null) : null;
      await lookAfterChildren();
      take(view, rules);
      form.reset();
      fit();
      root.querySelector("main .panel input[readonly]")?.focus();
    });
  } }, field("Name they’ll sign in with", { name: "name", maxLength: 60, autocomplete: "off" }),
  h("label", {}, "Role", role), about,
  problem, h("div", { className: "row" }, save));
  return h("section", { className: "section" }, h("h2", {}, "Invite someone"), form);
}

// A child's rules, for parents

/// What a child's page and Home's reply to a worry offer besides a grown-up. A helpline starts off, and until a parent
/// has answered, the choice stays open.
function helpChoice({ rules: { help }, helplines }) {
  const known = helplines.findIndex((line) => line.name === help.line?.name && line.contact === help.line?.contact), own = help.line && known < 0;
  const name = h("input", { maxLength: 80, required: true, autocomplete: "off", value: own ? help.line.name : "" });
  const contact = h("input", { maxLength: 80, required: true, autocomplete: "off", placeholder: "Such as: call 555-0100", value: own ? help.line.contact : "" });
  const other = h("div", { className: "fields" }, h("label", {}, "Name of the helpline", name), h("label", {}, "How to reach it", contact));
  const pick = h("select", { required: true, onchange: () => fit() }, !help.decided && h("option", { value: "", disabled: true }, "Choose one, or none"), h("option", { value: "none" }, "None"),
    helplines.map((line, index) => h("option", { value: index }, `${line.name}: ${line.contact}`)), h("option", { value: "own" }, "Another one"));
  const about = h("p", { className: "quiet" });
  const emergency = h("input", { type: "checkbox", checked: help.emergency.shown, onchange: () => fit() });
  const number = h("input", { type: "tel", maxLength: 20, required: true, autocomplete: "off", value: help.emergency.number, "aria-label": "Emergency number" });
  // A field that is out of sight must not hold back the form.
  const fit = () => {
    other.hidden = name.disabled = contact.disabled = pick.value !== "own";
    number.hidden = number.disabled = !emergency.checked;
    about.textContent = ["", "none"].includes(pick.value) ? "Without one, the child’s page and Home’s replies name no helpline." : "It shows at the top of every page of the child, and in Home’s reply to a worry. "
      + (pick.value === "own" ? "Try it yourself first, to be sure that it is right." : "It is for the United States.");
  };
  pick.value = own ? "own" : known >= 0 ? String(known) : help.decided ? "none" : "";
  fit();
  return { fields: h("div", { className: "fields" }, h("label", {}, "Helpline", pick), about, other,
    h("label", { className: "check" }, emergency, h("span", {}, "Name the emergency number", h("small", {}, "On the child’s page with the rules, and in Home’s reply to a worry."))), number),
  values: () => ({ helpline: pick.value === "none" ? {} : pick.value === "own" ? { name: name.value.trim(), contact: contact.value.trim() } : helplines[pick.value],
    emergency: { shown: emergency.checked, number: number.value.trim() || help.emergency.number } }) };
}

/// What Home doesn't tell the parents, in the server's own words.
function alertNote(words) {
  const [, first, rest] = words.match(/^(.*?[.!?])\s+(.*)$/s) ?? [null, words, ""];
  return h("p", { className: "warning" }, h("strong", {}, first), rest && " " + rest);
}

/// Asked once, when a child's account is new.
function childSetUp(name, view, save) {
  const problem = rowProblem(), choice = helpChoice(view), button = h("button", { type: "submit", className: "main" }, "Save");
  const year = view.rules.born ? null : h("input", { type: "number", inputMode: "numeric", min: new Date().getFullYear() - 20, max: new Date().getFullYear(), placeholder: "Not needed" });
  return h("form", { className: "panel", "aria-label": `Set up ${name}’s account`, onsubmit: (event) => {
    event.preventDefault();
    run(button, problem, () => save({ ...choice.values(), ...year?.value && { born: { year: Number(year.value) } } }), "Saved. You can change it later.");
  } }, h("h3", {}, `Set up ${name}’s account`), year && h("label", {}, "Year of birth, to start with rules for the age", year),
  h("p", {}, `Should ${name}’s page show a helpline?`), choice.fields, alertNote(view.alertNote), problem, h("div", { className: "row" }, button));
}

/// Reads what waits for the parents. A failure shows nothing new, because the next look comes soon.
async function lookAfterChildren() {
  if (!managesHome() || !onMac) return;
  const children = await api("GET", "/admin/children").catch(() => null);
  if (!children || !state.account) return;
  state.children = children;
  drawWaiting();
}

function drawWaiting() {
  const button = document.querySelector("#people"), waiting = state.children.reduce((sum, { waiting, time }) => sum + waiting + (time.asked ? 1 : 0), 0);
  button?.querySelector(".badge")?.remove();
  if (waiting && managesHome()) button?.append(h("span", { className: "badge good" }, ` ${waiting} waiting`));
}

const childNewsLines = (id) => state.children.filter((child) => child.id === id).flatMap(({ time, waiting }) =>
  [time.asked && "Asked for more time.", waiting > 0 && `${count(waiting, "question")} or alert${waiting === 1 ? "" : "s"} to look at.`, time.state === "paused" && "Paused."].filter(Boolean));

const openChild = (person) => openPage("people", person.name, async () => {
  const mine = opening, path = "/admin/people/" + person.id, name = person.name;
  let view, questions;
  const now = h("div", {}), asked = h("div", {}), rules = h("div", {});
  const change = async (method, end, body, place) => takeRules(await api(method, path + end, body), place);
  const save = (values, place) => change("PATCH", "/rules", values, place);
  const drawNow = () => now.replaceChildren(...childNow(name, view, save, (minutes) => change("PUT", "/more-time", minutes === undefined ? {} : { minutes })));
  const drawAsked = () => asked.replaceChildren(...childQuestions(name, questions, (chat) => openChildChat(person, { id: chat }), async (id, decision) => {
    questions = await api("PUT", `${path}/questions/${id}`, { decision });
    drawAsked();
    lookAfterChildren();
    // The topics may have changed with it.
    if (decision === "always") takeRules(await api("GET", path + "/rules"));
  }));
  /// The settings are drawn again only after a change, so nothing under someone's hands goes away. The keyboard goes on
  /// from `place`.
  function takeRules(next, place) {
    view = next;
    drawNow();
    const open = [...rules.querySelectorAll("details[open]")].map((part) => part.id);
    rules.replaceChildren(...childSettings(name, view, save, takeProvider));
    for (const part of rules.querySelectorAll("details")) part.open = open.includes(part.id);
    if (place) rules.querySelector(place)?.focus({ preventScroll: true });
    lookAfterChildren();
  }
  const takeProvider = async () => takeRules(await api("GET", path + "/rules"), "#rule-models summary");
  [view, questions] = await Promise.all([api("GET", path + "/rules"), api("GET", path + "/questions")]);
  takeRules(view);
  drawAsked();
  refreshPage = async (turn) => {
    const busy = () => mine !== turn || turn !== opening || main.querySelector("[data-asking], button:disabled");
    if (mine !== turn) return;
    const before = [view, questions], next = await readAgain(mine, () => Promise.all([api("GET", path + "/rules"), api("GET", path + "/questions")]));
    if (busy() || view !== before[0] || questions !== before[1]) return;
    if (JSON.stringify(next[0].time) !== JSON.stringify(view.time)) { view = { ...view, time: next[0].time }; drawNow(); }
    if (JSON.stringify(next[1]) !== JSON.stringify(questions)) { questions = next[1]; drawAsked(); }
  };
  return [h("div", { className: "row" }, h("button", { type: "button", onclick: openPeople }, "All people"), h("button", { type: "button", onclick: () => openChildChats(person) }, `Read ${name}’s chats`)),
    view.guideProblem && h("p", { className: "warning" }, h("strong", {}, "The text for children has a mistake. "), view.guideProblem + " ", h("button", { type: "button", className: "link", onclick: openGuide }, "Correct it")), now, asked, rules];
});

/// Every chat of a child, for the parents to read. Nothing here changes one, and the child's own page says that they can.
const openChildChats = (person) => openPage("people", `${person.name}’s chats`, async () => {
  const path = `/admin/people/${person.id}/chats`, list = h("div", {});
  const draw = ({ chats, older }) => list.replaceChildren(chats.length ? h("ul", { className: "files" }, chats.map((chat) => h("li", {},
    h("button", { type: "button", className: "link", onclick: () => openChildChat(person, chat) }, chat.title), h("small", {}, [moment(chat.updated), chatModelName(chat), chat.archived && "Archived"].filter(Boolean).join(" · "))))) : h("p", {}, "No chats yet."),
    older ? h("p", { className: "quiet" }, `${count(older, "chat")} from before this was a child’s account ${older === 1 ? "stays" : "stay"} private.`) : "");
  await followPage(path, draw, list);
  return [h("div", { className: "row" }, h("button", { type: "button", onclick: () => openChild(person) }, "Rules and questions")),
    h("p", { className: "quiet" }, `You can read these and not change them. ${person.name}’s own page says that parents can read them. Deleted chats aren’t kept.`), list];
});

const openChildChat = (person, { id, title }) => openPage("people", title ?? `${person.name}’s chat`, async () => {
  const list = h("div", { className: "section" });
  await followPage(`/admin/people/${person.id}/chats/${id}`, ({ messages }) => list.replaceChildren(...messages.map(bubble)), list);
  return [h("div", { className: "row" }, h("button", { type: "button", onclick: () => openChildChats(person) }, `All of ${person.name}’s chats`)),
    h("p", { className: "quiet" }, `What ${person.name} wrote is on the right.`), list];
});

/// Reads again for an open page about a child. When Home now refuses, because the account isn't a child's any more, this
/// person isn't a parent any more or the chat is gone, everything that was shown goes at once, also from under the keyboard.
async function readAgain(turn, read) {
  try { return await read(); } catch (error) {
    if (turn === opening && [400, 403, 404].includes(error.status)) {
      refreshPage = null;
      reopen = openPeople;
      show("Not available any more", null, null, h("div", { className: "scroll" }, h("div", { className: "column" },
        h("p", { role: "alert" }, error.message), h("div", { className: "row" }, h("button", { type: "button", onclick: openPeople }, "All people")))));
      main.querySelector("h1").focus();
    }
    throw error;
  }
}

/// Draws what is at `path`, and again when it has changed, unless the keyboard is in it.
async function followPage(path, draw, place) {
  const mine = opening;
  let shown = await api("GET", path);
  draw(shown);
  refreshPage = async (turn) => {
    if (mine !== turn) return;
    const next = await readAgain(mine, () => api("GET", path));
    if (turn !== opening || place.contains(document.activeElement) || JSON.stringify(next) === JSON.stringify(shown)) return;
    draw(shown = next);
  };
}

/// Today: how much was used, a wish for more time, and the pause.
function childNow(name, { time, rules }, save, give) {
  const problem = rowProblem();
  const act = (label, action, done, className) => { const button = h("button", { type: "button", className, onclick: () => run(button, problem, action, done) }, label); return button; };
  const minutes = [[15, "15 minutes"], [30, "30 minutes"], [60, "1 hour"]].map(([minutes, label]) => act("Give " + label, () => give(minutes), `${name} has ${label} from now.`));
  const words = { open: time.extraUntil ? `Extra time until ${clock(time.extraUntil)}.` : "Can ask questions now.", closed: "Outside the hours" + (time.opens ? `, until ${whenNext(time.opens).replace(/^at /, "")}.` : "."),
    used: "Today’s limit is used up.", paused: "Paused. No question is answered until you end it." }[time.state];
  return [h("section", { className: "section" }, h("h2", {}, "Today"),
    h("p", { role: "status" }, `${words} ${count(time.used.messages, "question")} and ${time.used.minutes ? "about " + count(time.used.minutes, "minute") : "less than a minute"} today.`), problem,
    time.asked && time.state !== "paused" ? h("div", { className: "panel" }, h("p", {}, `${name} asked for more time at ${clock(time.asked)}.`), h("div", { className: "row" }, ...minutes, act("Not now", () => give(), `${name} can ask again in half an hour.`)))
      : time.state !== "paused" && h("details", {}, h("summary", {}, "Give more time"), h("div", { className: "row actions" }, ...minutes, time.extraUntil && act("End the extra time", () => give(), "The extra time is over."))),
    h("div", { className: "row actions" }, rules.paused ? act("End the pause", () => save({ paused: false }), `${name} can go on, within the rules.`, "main")
      : act("Pause now", () => save({ paused: true }), `Paused. Replies to ${name} have stopped.`)))];
}

/// Questions that Home kept for a parent, and alerts. The ones nobody has looked at come first.
function childQuestions(name, questions, read, decide) {
  const waiting = questions.filter(({ state }) => state === "waiting"), earlier = questions.filter(({ state }) => state !== "waiting");
  const row = (item) => {
    const problem = rowProblem();
    const act = (label, decision, done) => { const button = h("button", { type: "button", onclick: () => run(button, problem, () => decide(item.id, decision), done) }, label); return button; };
    const answer = { waiting: "", allowed: "You said yes. It hasn’t been asked again yet.", used: "You said yes, and it was asked again.", kept: "You kept it for a talk.", seen: "" }[item.state];
    // Alerts about self-harm and hints to check in come without the question, and there is no more to them than their words.
    const alert = ["alert", "selfHarm"].includes(item.kind) && h("strong", {}, "Alert: ");
    return h("li", {}, h("p", {}, alert, item.question ? `“${item.question}”` : item.why), h("small", {}, moment(item.at)), item.question && h("p", { className: "quiet" }, item.why), answer && h("p", {}, answer), problem,
      h("div", { className: "row" }, item.kind !== "held" ? item.state === "waiting" && act("I’ve read it", "seen", "Marked as read.")
        : item.state !== "used" && [item.state !== "allowed" && act("Allow it once", "once", `${name} can ask it again now.`),
          item.state !== "allowed" && act(`Always allow: ${item.topics.join(", ")}`, "always", "Questions like this are answered with care from now on."),
          item.state !== "kept" && act("Keep it for a talk", "keep", "It stays unanswered.")],
        // The server names no chat where it left out the question.
        item.chat && h("button", { type: "button", onclick: () => read(item.chat) }, "Read the chat")));
  };
  return [h("section", { className: "section" }, h("h2", {}, "Questions and alerts"),
    h("p", { className: "quiet" }, "You see them only here, when you open Home. It doesn’t send a message to your phone."),
    waiting.length ? h("ul", { className: "files" }, waiting.map(row)) : h("p", {}, "Nothing is waiting for you."),
    earlier.length > 0 && h("details", {}, h("summary", {}, `Earlier (${earlier.length})`), h("ul", { className: "files" }, earlier.map(row))))];
}

const levels = [["open", "Answer it"], ["careful", "Answer with care"], ["parent", "Ask a parent first"]];
const voices = [["simple", "Easy words, for a young child"], ["older", "Clear words, for a child who reads well"], ["teen", "Plain words, for a teenager"]];
const options = (list, value) => list.map(([name, label]) => h("option", { value: name, selected: name === value }, label));
const asTime = (minutes) => `${String(Math.floor(minutes / 60) % 24).padStart(2, "0")}:${String(minutes % 60).padStart(2, "0")}`;
const asMinutes = (text) => { const [hours, minutes] = text.split(":").map(Number); return hours * 60 + minutes; };
const spanWords = (span) => span ? `${clockTime({ hour: Math.floor(span.from / 60), minute: span.from % 60 })} to ${span.to === 1440 ? "midnight" : clockTime({ hour: Math.floor(span.to / 60), minute: span.to % 60 })}` : "no time";

/// Every rule, in groups that open. Help and alerts stay open, because a parent has to see what Home doesn't do.
function childSettings(name, view, save, takeProvider) {
  const { rules, age, presets, suggested, providers, topicTitles } = view;
  /// A group with one button for all of it.
  const group = (id, title, now, fields, values, extra) => {
    const problem = rowProblem(), button = h("button", { type: "submit", className: "main" }, "Save");
    return h("details", { id: "rule-" + id, className: "rule" }, h("summary", {}, title, h("small", {}, now)),
      // Safari can take a cleared time for a wrong one and then not send the form, without a word. `values` checks the times.
      h("form", { noValidate: id === "time", onsubmit: (event) => { event.preventDefault(); run(button, problem, async () => save(values(), `#rule-${id} summary`), "Saved."); } }, fields.flat(), problem, h("div", { className: "row" }, button, extra)));
  };
  /// A single yes or no, saved at once. It goes back when that fails.
  const choice = (key, label, about) => {
    const problem = rowProblem();
    const box = h("input", { type: "checkbox", checked: rules[key], "data-rule": key, onchange: async () => {
      box.disabled = true;
      problem.hidden = true;
      try { await save({ [key]: box.checked }, `[data-rule=${key}]`); tell("Saved."); } catch (error) { box.checked = !box.checked; problem.textContent = error.message; problem.hidden = false; box.disabled = false; box.focus(); }
    } });
    return h("div", {}, h("label", { className: "check" }, box, h("span", {}, label, about && h("small", {}, about))), problem);
  };
  const presetName = (preset) => presets.find((other) => other.name === preset)?.ages.toLowerCase();

  // Help
  const line = helpChoice(view), lineProblem = rowProblem(), lineSave = h("button", { type: "submit" }, "Save help");
  // Until a parent has answered, the question comes first and alone.
  const help = !rules.help.decided ? h("section", { id: "rule-help", className: "section" }, childSetUp(name, view, (values) => save(values, "#rule-help select")))
    : h("section", { id: "rule-help", className: "section" }, h("h2", {}, "Help and alerts"),
      choice("alerts", `Alert the parents when ${name} seems very sad, scared or in danger`, "The AI guesses this from the question, so it can miss something or be wrong. Nothing is checked outside the hours or during a pause."), alertNote(view.alertNote),
      h("form", { onsubmit: (event) => { event.preventDefault(); run(lineSave, lineProblem, () => save(line.values(), "#rule-help select"), "Saved."); } }, line.fields, lineProblem, h("div", { className: "row" }, lineSave)));

  // Age
  const born = rules.born ?? {}, thisYear = new Date().getFullYear();
  const year = h("input", { type: "number", inputMode: "numeric", min: thisYear - 20, max: thisYear, value: born.year ?? "" });
  const month = h("select", {}, options([["", "Not given"], ...Array.from({ length: 12 }, (_, index) => [String(index + 1), new Date(2023, index, 1).toLocaleDateString(undefined, { month: "long" })])], String(born.month ?? "")));
  const day = h("input", { type: "number", inputMode: "numeric", min: 1, max: 31, value: born.day ?? "" });
  const preset = h("select", {}, h("option", { value: "" }, "Choose an age"), presets.map((other) => h("option", { value: other.name }, other.ages)));
  const presetProblem = rowProblem(), presetSave = h("button", { type: "submit" }, "Use these rules");
  const number = (input) => input.value === "" ? undefined : Number(input.value);
  const suggestion = suggested && (() => {
    const problem = rowProblem(), use = h("button", { type: "button", className: "main", onclick: () => run(use, problem, () => save({ preset: suggested }), "The rules for this age are in place.") }, "Use them");
    const keep = h("button", { type: "button", onclick: () => run(keep, problem, () => save({ keptFrom: suggested }), "Nothing changed.") }, "Keep the rules as they are");
    return h("div", { className: "panel" }, h("p", {}, `${name} is ${age} now. Home has starting rules for ages ${presetName(suggested)}: hours, limits, topics and words. They would replace the ones you have.`), problem, h("div", { className: "row" }, use, keep));
  })();

  // Hours and limits
  const days = rules.hours.days, same = h("input", { type: "checkbox", checked: days.every((span) => JSON.stringify(span) === JSON.stringify(days[0])), onchange: () => fitDays() });
  const spans = days.map((span, index) => {
    const from = h("input", { type: "time", value: span ? asTime(span.from) : "", "aria-label": `${weekdays[index]} from` }), to = h("input", { type: "time", value: span ? asTime(span.to) : "", "aria-label": `${weekdays[index]} to` });
    const label = h("span", {}, weekdays[index]);
    return { from, to, row: h("div", { className: "span", role: "group", "aria-label": weekdays[index] }, label, from, h("span", {}, "to"), to), label, day: weekdays[index] };
  });
  const fitDays = () => spans.forEach(({ row, label, from, to, day }, index) => {
    row.hidden = same.checked && index > 0;
    const title = same.checked && index === 0 ? "Every day" : day;
    label.textContent = title;
    row.setAttribute("aria-label", title);
    from.setAttribute("aria-label", title + " from");
    to.setAttribute("aria-label", title + " to");
  });
  fitDays();
  const readDays = () => {
    const read = spans.map(({ from, to, day }, index) => {
      if (same.checked && index > 0) return null;
      const half = from.validity.badInput || to.validity.badInput;
      if (!from.value && !to.value && !half) return null;
      if (!from.value || !to.value) throw new Error(`Enter both times for ${same.checked ? "every day" : day}, or leave both empty for no time.`);
      const span = { from: asMinutes(from.value), to: asMinutes(to.value) || 1440 };
      if (span.from >= span.to) throw new Error(`The end has to be after the start${same.checked ? "" : " on " + day}. Use 12:00 AM for the end of the day.`);
      return span;
    });
    return same.checked ? Array(7).fill(read[0]) : read;
  };
  const most = (key, max) => h("input", { type: "number", inputMode: "numeric", min: 0, max, value: rules.daily[key] ?? "", placeholder: "No limit" });
  const messages = most("messages", 10000), minutes = most("minutes", 1440);
  const limit = (input, name) => {
    if (!input.checkValidity()) throw new Error(`${name} has to be a whole number from 0 to ${Number(input.max).toLocaleString()}, or empty for no limit.`);
    return number(input);
  };
  const hoursNow = same.checked ? spanWords(days[0]) : "different each day";
  const limitsNow = [rules.daily.messages !== undefined && count(rules.daily.messages, "question"), rules.daily.minutes !== undefined && count(rules.daily.minutes, "minute")].filter(Boolean).join(" and ");

  // Topics
  const topics = Object.keys(topicTitles).map((topic) => [topic, h("select", {}, options(levels, rules.topics[topic]))]);
  const voice = h("select", {}, options(voices, rules.voice));
  const askFirst = topics.filter(([topic]) => rules.topics[topic] === "parent").length;

  // Models
  const chosen = (provider, model) => rules.models.some((other) => other.provider === provider && other.model === model);
  const boxes = providers.flatMap((provider) => provider.models.map((model) => ({ provider, model, box: h("input", { type: "checkbox", checked: chosen(provider.id, model.id) }) })));
  const usable = boxes.filter(({ provider, model, box }) => box.checked && provider.confirmed && (rules.internet || !model.searchesWeb));

  return [help, h("section", { className: "section" }, h("h2", {}, "Rules"), h("p", { className: "quiet" }, "A change counts from the next question. The owner and every admin can change them."), suggestion,
    group("models", "Models", usable.length ? usable.map(({ model }) => friendly(model.id, model.label)).join(", ") : "None. No question can be asked yet",
      [providers.length ? providers.map((provider) => providerForChildren(provider, boxes.filter((entry) => entry.provider === provider), rules.internet, takeProvider)) : h("p", {}, "No provider is set up yet. Add one in Providers and models.")],
      () => ({ models: boxes.filter(({ box }) => box.checked).map(({ provider, model }) => ({ provider: provider.id, model: model.id })) })),
    group("time", "Hours and limits", `${hoursNow}${limitsNow ? " · " + limitsNow + " a day" : " · no daily limit"}`, [
      h("label", { className: "check" }, same, "The same hours every day"), h("div", { className: "spans" }, spans.map(({ row }) => row)),
      h("p", { className: "quiet" }, `Leave both times empty for no time. The clock is ${rules.hours.zone ? "that of " + rules.hours.zone : "the Mac’s"}.`),
      h("label", {}, "Questions a day", messages), h("label", {}, "Minutes a day", minutes), h("p", { className: "quiet" }, "Minutes are an estimate. Each question counts as five, and questions close together share them.")],
    () => ({ hours: { days: readDays(), zone: rules.hours.zone }, daily: { messages: limit(messages, "Questions a day"), minutes: limit(minutes, "Minutes a day") } })),
    group("topics", "Topics and words", `${askFirst ? count(askFirst, "topic") + " for a parent first" : "every topic is answered"}`, [
      h("p", { className: "quiet" }, `Home asks the AI what each question is about, before anything is answered. It can be wrong. ${name} isn’t told these settings.`),
      topics.map(([topic, select]) => h("label", {}, topicTitles[topic], select)), h("label", {}, "How the AI talks", voice)],
    () => ({ topics: Object.fromEntries(topics.filter(([topic, select]) => select.value !== rules.topics[topic]).map(([topic, select]) => [topic, select.value])), voice: voice.value })),
    h("details", { id: "rule-age", className: "rule" }, h("summary", {}, "Age", h("small", {}, age === undefined ? "not given" : count(age, "year"))),
      ageForm(), h("form", { onsubmit: (event) => { event.preventDefault(); run(presetSave, presetProblem, async () => { if (!preset.value) throw new Error("Choose an age first."); await save({ preset: preset.value }, "#rule-age summary"); }, "The rules for this age are in place."); } },
        h("label", {}, "Start again with the rules for an age", preset), h("p", { className: "quiet" }, "This replaces the hours, limits, topics and words. Models, alerts and the rest stay." + (rules.preset ? ` The last ones used were for ages ${presetName(rules.preset)}.` : "")), presetProblem, h("div", { className: "row" }, presetSave))),
    h("details", { id: "rule-more", className: "rule" }, h("summary", {}, "Internet and deleting chats", h("small", {}, [rules.internet ? "internet on" : "internet off", rules.deletesChats ? "can delete chats" : "can’t delete chats"].join(" · "))),
      choice("internet", "Allow AIs that look things up on the internet", "Home gives no AI a search of its own. Some AIs search by themselves, and only their names show it."),
      choice("deletesChats", `${name} can delete chats`, "A deleted chat is gone for you as well.")))];

  function ageForm() {
    const problem = rowProblem(), button = h("button", { type: "submit", className: "main" }, "Save birthday");
    return h("form", { onsubmit: (event) => { event.preventDefault(); run(button, problem, () => save({ born: { year: number(year), month: number(month), day: number(day) } }, "#rule-age summary"), year.value ? "Birthday saved." : "Birthday removed."); } },
      h("div", { className: "birth" }, h("label", {}, "Year of birth", year), h("label", {}, "Month", month), h("label", {}, "Day", day)),
      h("p", { className: "quiet" }, `The year is enough. It stays in this home. ${name} doesn’t see it, and no AI gets it.`), problem, h("div", { className: "row" }, button));
  }
}

/// The note on a provider's terms, a parent's yes to it, and which of its models the child gets.
function providerForChildren(provider, boxes, internet, take) {
  const { terms, confirmed } = provider, problem = rowProblem();
  const yes = h("button", { type: "button", onclick: () => run(yes, problem, async () => { await api("PUT", `/admin/providers/${provider.id}/children`, { fingerprint: provider.fingerprint }); await take(); }, `${provider.name} is allowed for children.`) }, `Allow ${provider.name} for children`);
  return h("fieldset", { className: "provider" }, h("legend", {}, provider.name),
    h("p", { className: terms.advice === "against" ? "bad" : "" }, terms.says),
    h("p", { className: "quiet" }, terms.link && [webLink(terms.link, "Read the terms"), ". "], terms.checked && `Last read on ${new Date(terms.checked + "T12:00").toLocaleDateString(undefined, { dateStyle: "long" })}. `,
      confirmed ? `${confirmed.by} allowed it for all children on ${new Date(confirmed.at).toLocaleDateString(undefined, { dateStyle: "long" })}.` : "No child can use it until a parent allows it. That counts for every child in this home."),
    problem, h("div", { className: "row" }, confirmed ? sureButton("Stop it for children", "Stop it for every child?", problem, async () => { await api("DELETE", `/admin/providers/${provider.id}/children`); await take(); }, `No child can use ${provider.name} now.`) : yes),
    confirmed && (boxes.length ? h("ul", { className: "models" }, boxes.map(({ model, box }) => h("li", {}, h("label", {}, box, h("span", {}, friendly(model.id, model.label),
      model.searchesWeb && h("small", {}, internet ? "Searches the internet by itself" : "Searches the internet by itself, so it needs that turned on"))))))
      : h("p", {}, "None of its models is turned on in this home.")));
}

// Usage

/// Providers count in tokens. A thousand is about 750 English words.
const amount = (tokens) => tokens.toLocaleString(undefined, { notation: tokens >= 10000 ? "compact" : "standard", maximumFractionDigits: 1 }) + " tokens";
const messages = (count) => count.toLocaleString() + (count === 1 ? " message" : " messages");

function meter({ used, limit }) {
  const total = used.input + used.output;
  if (!used.messages && limit === undefined) return [h("p", { className: "quiet" }, "No messages this month.")];
  return [h("p", {}, `${amount(total)} in ${messages(used.messages)}` + (limit === undefined ? "" : `, of ${amount(limit)} allowed`)),
    limit !== undefined && h("progress", { max: Math.max(limit, 1), value: limit ? Math.min(total, limit) : 1, "aria-label": "Share of the monthly limit" })];
}

/// An amount with the currency's three letters, because several currencies share a sign. The server sends decimal text.
function money(currency, text) {
  const number = Number(text);
  const say = (value) => currency + " " + value.toLocaleString(undefined, { minimumFractionDigits: 2, maximumFractionDigits: 4 });
  return number > 0 && number < 0.0001 ? "less than " + say(0.0001) : say(number);
}
/// `atMost` is more when replies were cut off, because the provider may have counted more than arrived.
const estimate = ({ currency, amount, atMost }) => money(currency, amount) + (atMost === amount ? "" : ` to ${money(currency, atMost)}`);

/// What someone's messages cost, as far as prices are known. A missing price is never shown as nothing.
function costLines({ used, costs, unpriced }) {
  if (!used.messages) return [];
  if (!costs.length) return [h("p", { className: "quiet" }, "Estimated cost: unknown, because no price is entered for the models used.")];
  // Different currencies are never added up.
  return [h("p", { className: "cost" }, "Estimated cost: " + costs.map(estimate).join(" and ")),
    unpriced > 0 && h("p", { className: "quiet" }, `Not included, because their price is unknown: ${messages(unpriced)}.`)];
}

const openUsage = () => openPage("usage", "Usage and activity", async () => {
  let [view, events, providers, rates] = await Promise.all([api("GET", "/admin/usage"), api("GET", "/admin/activity"), api("GET", "/admin/providers"), api("GET", "/admin/rates")]);
  const people = h("div", {});
  const draw = () => people.replaceChildren(...view.people.map((person) => usageSection(person, (next) => { view = next; draw(); })));
  const prices = priceSection(providers, rates, () => view, async () => { view = await api("GET", "/admin/usage"); draw(); });
  draw();
  return [h("p", { className: "quiet" }, `Since ${new Date(view.month).toLocaleDateString(undefined, { day: "numeric", month: "long" })}. Providers charge by the token, and 1,000 tokens are about 750 English words. This page shows amounts, never messages.`),
    people, prices, h("section", { className: "section" }, h("h2", {}, "Activity"),
      h("ul", { className: "events" }, events.map((event) => h("li", {}, h("span", {}, sentence(event)),
        h("time", { className: "quiet", dateTime: event.at }, new Date(event.at).toLocaleString(undefined, { dateStyle: "medium", timeStyle: "short" })))))),
    onMac && state.account.role === "owner" && h("section", { className: "section" }, h("h2", {}, "Something not working?"),
      h("p", { className: "quiet" }, "A health report says how this home is doing, without anything private. You read it first, and then you can save it for someone who helps you."),
      h("div", { className: "row" }, h("button", { type: "button", onclick: () => openHealth() }, "Make a health report")))].filter(Boolean);
});

/// How the home is doing, for the owner. The server made the words, and the file gets exactly the ones on the page.
const openHealth = () => openPage("usage", "Health report", async () => {
  const problem = rowProblem(), glance = h("ul", { className: "files" }), words = h("pre", { className: "report", tabIndex: 0, role: "group", "aria-label": "The whole report" }), made = h("p", { className: "quiet", role: "status" });
  const read = async () => {
    const { report, text } = await api("GET", "/diagnostics");
    glance.replaceChildren(...glanceLines(report).map(([name, fine, what]) => h("li", {}, h("strong", {}, name), " ", h("span", { className: "badge " + (fine ? "good" : "bad") }, fine ? "Fine" : "Needs a look"), h("small", {}, what))));
    words.textContent = text;
    made.textContent = `Made ${new Date(report.made).toLocaleString(undefined, { dateStyle: "long", timeStyle: "medium" })}. It doesn’t change by itself.`;
  };
  await read();
  const save = h("button", { type: "button", className: "main", onclick: () => {
    saveFile(new Blob([words.textContent], { type: "text/plain" }), `localGPT Home health ${new Date().toLocaleDateString("sv")}.txt`);
    tell("Saved as a file on this device. Home sent it to nobody.");
  } }, "Save this report");
  const again = h("button", { type: "button", onclick: () => run(again, problem, read, "The report is new.") }, "Make a new one");
  return [h("p", { className: "quiet" }, "It holds numbers, dates and fixed words only. No names, chats, files, addresses or keys. Home sends it nowhere, and making it contacts no provider."),
    h("section", { className: "section" }, h("h2", {}, "At a glance"), glance),
    h("section", { className: "section" }, h("h2", {}, "The whole report"), h("p", { className: "quiet" }, "Read it before you pass it on. The file has exactly these words."), words, made, problem, h("div", { className: "row" }, save, again))];
});

const backupAge = { never: "No backup has been downloaded yet", recent: "Downloaded within the last week", aging: "The last one is more than a week old", old: "The last one is more than a month old" };
const lookState = { working: "Home looks for due digests as it should", notStarted: "Home hasn’t looked for due digests yet", failing: "Home’s last look for due digests failed", stalled: "Home stopped looking for due digests" };
const providerTrouble = { key: "turned its key down", billing: "wants its billing looked at", limit: "is limiting requests", unavailable: "wasn’t available", connection: "couldn’t be reached" };

/// What the owner may want to act on, as a name, whether it's fine, and a sentence. It says less than the report, never more.
function glanceLines({ service, storage, providers, backup, scheduler }) {
  const hours = Math.floor(service.runningMinutes / 60);
  const ill = providers.map(({ problem }, index) => problem && `Provider ${index + 1} ${providerTrouble[problem] ?? "had a problem"} last time`).filter(Boolean);
  const late = [scheduler.failed > 0 && `${count(scheduler.failed, "schedule")} stopped by a problem`, scheduler.overdue > 0 && `${scheduler.overdue} overdue`, scheduler.runsWithProblem > 0 && `${count(scheduler.runsWithProblem, "run")} with a problem in the last week`].filter(Boolean);
  return [["Home", true, `Running for ${hours ? count(hours, "hour") : count(service.runningMinutes, "minute")}`],
    ["Space on the Mac", storage.space === "enough", { enough: "Enough is free", low: "Less than 5 GB is free", unknown: "It couldn’t be read" }[storage.space]],
    ["Providers", providers.length > 0 && !ill.length, ill.length ? ill.join(". ") : providers.length ? `${count(providers.length, "provider")}, no known problem` : "None is added yet"],
    ["Backup", backup.freshness === "recent", backupAge[backup.freshness]],
    ["Digests", ["working", "notStarted"].includes(scheduler.state) && !late.length, [lookState[scheduler.state], ...late].join(". ")]];
}

/// Prices that an admin read somewhere and typed in. Home has none of its own. `changed` brings the estimates up to date.
function priceSection(providers, rates, usage, changed) {
  const problem = h("p", { className: "bad", role: "alert", hidden: true });
  const list = h("ul", { className: "files" });
  let editing = null;
  const key = (provider, model) => provider + " " + model;
  /// Every model that is on, has a price, or was used this month.
  const rows = () => {
    const found = new Map();
    const add = (id, name, model, label) => { if (!found.has(key(id, model))) found.set(key(id, model), { id, provider: name, model, name: friendly(model, label) }); };
    for (const provider of providers) for (const model of provider.models) if (model.enabled) add(provider.id, provider.name, model.id, model.label);
    for (const { provider: id, model } of rates) add(id, providers.find((provider) => provider.id === id)?.name, model);
    for (const { provider: name, model } of usage().people.flatMap((person) => person.models)) {
      // Usage has the provider's name only. If two share it, there is no telling which one this was.
      const same = providers.filter((provider) => provider.name === name);
      if (same.length === 1) add(same[0].id, name, model);
    }
    return [...found.values()].sort((a, b) => a.name.localeCompare(b.name));
  };
  /// The button that was used is gone, so the keyboard goes on from its row.
  const focusRow = (place) => list.querySelector(`[data-row="${CSS.escape(place)}"] button`)?.focus({ preventScroll: true });
  const save = async (row, rate) => {
    rates = await api("PUT", `/admin/providers/${row.id}/rates`, { model: row.model, rate });
    editing = null;
    draw();
    focusRow(key(row.id, row.model));
    await changed();
  };
  const priceRow = (row) => {
    const place = key(row.id, row.model), saved = rates.find((rate) => key(rate.provider, rate.model) === place), rate = saved?.rate;
    const title = `${row.name} · ${row.provider ?? "a removed provider"}`;
    const edit = () => { editing = place; problem.hidden = true; draw(); list.querySelector("form input").focus(); };
    return h("li", { "data-row": place }, h("div", { className: "head" },
      h("div", {}, h("strong", {}, title), rate ? [
        h("small", {}, `Per million tokens: ${rate.currency} ${rate.input} read, ${rate.currency} ${rate.output} written`),
        h("small", {}, `From ${rate.source}, entered ${new Date(saved.entered).toLocaleDateString(undefined, { dateStyle: "medium" })}`)]
        : h("small", {}, "Price unknown")),
      row.provider !== undefined && editing !== place && h("div", { className: "row" },
        h("button", { type: "button", "aria-label": (rate ? "Edit the price of " : "Add a price for ") + title, onclick: edit }, rate ? "Edit" : "Add a price"),
        rate && sureButton("Remove", "Remove this price?", problem, () => save(row), "Price removed."))),
    editing === place && priceForm(row, rate));
  };
  const priceForm = (row, rate) => {
    const wrong = h("p", { className: "bad", role: "alert", hidden: true });
    const go = h("button", { type: "submit", className: "main" }, "Save price");
    const number = (label, name, value) => field(label, { name, inputMode: "decimal", autocomplete: "off", maxLength: 20, value: value ?? "" });
    const form = h("form", { className: "panel", onsubmit: (event) => {
      event.preventDefault();
      run(go, wrong, () => save(row, Object.fromEntries(new FormData(form))), "Price saved.");
    } }, field("Currency, as three letters", { name: "currency", maxLength: 3, autocomplete: "off", autocapitalize: "characters", spellcheck: false, value: rate?.currency ?? rates[0]?.rate.currency ?? "", placeholder: "USD" }),
    number("Price for a million tokens read", "input", rate?.input), number("Price for a million tokens written", "output", rate?.output),
    field("Where this price comes from", { name: "source", maxLength: 300, autocomplete: "off", value: rate?.source ?? "", placeholder: "The provider’s price page, for example" }),
    h("p", { className: "quiet" }, "Use a point, such as 0.15. Enter 0 only if it’s free. The new price also counts for this month’s earlier messages."), wrong,
    h("div", { className: "row" }, go, h("button", { type: "button", onclick: () => { editing = null; draw(); focusRow(key(row.id, row.model)); } }, "Cancel")));
    return form;
  };
  const draw = () => list.replaceChildren(...rows().map(priceRow));
  draw();
  return h("section", { className: "section" }, h("h2", {}, "Prices"),
    h("p", { className: "quiet" }, "Home doesn’t know what providers charge. Enter prices here to see estimates above. The provider’s bill is what counts, and limits still count tokens."),
    problem, list.children.length ? list : h("p", { className: "quiet" }, "Turn on a model first."));
}

function usageSection(person, take) {
  const problem = h("p", { className: "bad", role: "alert", hidden: true });
  const input = h("input", { type: "number", min: 0, step: "any", inputMode: "decimal", value: person.limit === undefined ? "" : person.limit / 1000, placeholder: "No limit" });
  const save = h("button", { type: "submit" }, "Save limit");
  const form = h("form", { className: "limit", onsubmit: (event) => {
    event.preventDefault();
    run(save, problem, async () => take(await api("PUT", `/admin/people/${person.id}/limit`,
      { tokens: input.value === "" ? null : Math.round(Number(input.value) * 1000) })), "Limit saved.");
  } }, h("label", {}, "Monthly limit, in thousands of tokens", input), save);
  return h("section", { className: "section", "data-row": person.id }, h("h2", {}, person.name), meter(person).filter(Boolean), costLines(person),
    person.models.length > 0 && h("details", {}, h("summary", {}, "By model"), h("ul", {}, person.models.map((entry) =>
      h("li", {}, `${friendly(entry.model)} · ${entry.provider}: ${amount(entry.usage.input + entry.usage.output)} in ${messages(entry.usage.messages)}, ${entry.cost ? "about " + estimate(entry.cost) : "price unknown"}`)))),
    problem, person.canLimit && form);
}

const featureNames = { children: "children’s accounts", questions: "scheduled questions", requests: "requests" };
const roleWords = { admin: "an admin", member: "a member", child: "a child" };
const sentences = {
  setUp: () => "set up this home", signedIn: () => "signed in", joined: () => "joined",
  invited: (who, role) => `invited ${who} as ${roleWords[role]}`, linkMade: (who) => `made a new link for ${who}`,
  invitationCancelled: (who) => `cancelled ${who}’s invitation`, passwordReplaced: () => "set a new password with a link", passwordChanged: () => "changed their password",
  accessOff: (who) => `turned off ${who}’s access`, accessOn: (who) => `turned on ${who}’s access`, roleChanged: (who, role) => `made ${who} ${roleWords[role]}`,
  limitChanged: (who, tokens) => tokens === "" ? `removed ${who}’s monthly limit` : `set ${who}’s monthly limit to ${amount(Number(tokens))}`,
  backupCodeShown: (_, detail) => detail ? "made a new backup code" : "looked at the backup code", backupMade: () => "downloaded a backup",
  backupKept: () => "has a new automatic backup", backupPlanChanged: () => "changed the automatic backups", backupPlanEnded: () => "turned off automatic backups",
  restored: () => "restored this home from a backup",
  recoveryCodeMade: () => "made a recovery code", tookOver: () => "became the owner with the recovery code",
  providerAdded: (name) => `added ${name}`, providerRemoved: (name) => `removed ${name}`, providerRenamed: (name, old) => `renamed ${old} to ${name}`,
  keyReplaced: (name) => `replaced the key for ${name}`, modelOn: (model, provider) => `turned on ${friendly(model)} from ${provider}`,
  rateChanged: (model, provider) => `changed the price of ${friendly(model)} from ${provider}`,
  rateRemoved: (model, provider) => `removed the price of ${friendly(model)} from ${provider}`,
  featureOn: (name) => `turned on ${featureNames[name]}`, featureOff: (name) => `turned off ${featureNames[name]}`,
  connectionOn: (name) => `turned on the connection “${name}”`, connectionOff: (name) => `turned off the connection “${name}”`,
  connectionAdded: (name) => `added the connection “${name}”`, connectionRemoved: (name) => `removed the connection “${name}”`,
  devicesOn: (network) => `let other devices in through ${network}`, devicesOff: () => "turned off access from other devices",
  deviceAdded: (device) => `added the device “${device}”`, deviceRemoved: (device) => `removed the device “${device}”`,
  modelTested: (model, provider) => `tested ${friendly(model)} from ${provider}`,
  modelOff: (model, provider) => `turned off ${friendly(model)} from ${provider}`, instructionsChanged: () => "changed the instructions for every chat",
  sharedAdded: (title) => `shared “${title}” with everyone`, sharedChanged: (title) => `corrected the shared fact “${title}”`, sharedRemoved: (title) => `removed “${title}” from the shared files`,
  childProviderOn: (name) => `allowed ${name} for children`, childProviderOff: (name) => `stopped ${name} for children`,
  childTimeGiven: (who, minutes) => `gave ${who} ${minutes} more minutes`,
  childGuideChanged: () => "changed the words and rules for children",
  childRulesChanged: (who) => `changed the rules for ${who}`,
};
const sentence = ({ actor, kind, subject, detail }) => `${actor} ${sentences[kind](subject, detail)}`;

// Backup

const openBackup = () => openPage("backup", "Backup", async () => {
  const [backup, { plan }, move] = await Promise.all([api("GET", "/backup"), api("GET", "/backup/plan"), api("GET", "/migration")]);
  const automatic = automaticBackups(plan, backup.hasCode);
  const problem = h("p", { className: "bad", role: "alert", hidden: true });
  const last = h("p", { className: "quiet", role: "status" });
  const drawLast = (date) => { last.textContent = date ? "Last downloaded " + new Date(date).toLocaleString(undefined, { dateStyle: "long", timeStyle: "short" }) + "." : "No backup has been downloaded yet."; };
  drawLast(backup.last);
  const save = h("button", { type: "button", className: "main", disabled: !backup.hasCode, "data-busy": "Preparing…", onclick: () => run(save, problem, async () => {
    const file = await download("/backup", { method: "POST", headers: { "Content-Type": "application/json" }, body: "{}" });
    saveFile(file, `localGPT Home ${new Date().toLocaleDateString("sv")}.localgpthome`);
    drawLast(new Date());
  }) }, "Download a backup");

  const trouble = h("p", { className: "bad", role: "alert", hidden: true });
  const paper = h("div", {});
  const show = h("button", { type: "submit" }, backup.hasCode ? "Show the code" : "Make a backup code");
  const password = field("Current password", { name: "current", type: "password", autocomplete: "current-password" });
  const ask = async (replace) => {
    const { code } = await api("POST", "/backup/code", { current: password.lastChild.value, replace });
    password.lastChild.value = "";
    save.disabled = false;
    automatic.codeMade();
    paper.replaceChildren(h("div", { className: "panel paper" }, h("h3", {}, "localGPT Home backup code"), h("p", { className: "recovery" }, code),
      h("p", {}, "A backup file opens only with this code. To restore, open localGPT Home on a Mac where it hasn’t been set up, choose Restore a backup, and enter it. Keep this page apart from the backup files."),
      h("div", { className: "row" }, h("button", { type: "button", className: "main", onclick: () => print() }, "Print"))));
  };
  const change = sureButton("Make a new code", "Later backups will need a new page?", trouble, () => ask(true));
  change.hidden = !backup.hasCode;
  const form = h("form", { onsubmit: (event) => { event.preventDefault(); run(show, trouble, () => ask(false)); } }, password, trouble, h("div", { className: "row" }, show, change));
  return [h("section", { className: "section" }, h("h2", {}, "1. Backup code"),
    h("p", { className: "quiet" }, "One code opens your backups, on this Mac or a new one. Print it. Without it, a backup can’t be opened by anyone. A new code doesn’t change earlier backups, which keep the old one."), form, paper),
    h("section", { className: "section" }, h("h2", {}, "2. Backup file"),
      h("p", { className: "quiet" }, "It holds everyone’s accounts, chats and settings, and the providers’ keys, all encrypted. Save it somewhere other than this Mac, such as an external drive."),
      problem, h("div", { className: "row" }, save), last),
    automatic.section,
    move.available && moveSection()].filter(Boolean);
});

const everyWord = { day: "day", week: "week" };
const sizeOf = (bytes) => bytes < 1048576 ? `${Math.max(1, Math.round(bytes / 1024))} KB` : `${(bytes / 1048576).toFixed(1)} MB`;

/// Backups that Home makes by itself. The owner says where, how often and how many to keep, and can stop them.
function automaticBackups(plan, hasCode) {
  const problem = h("p", { className: "bad", role: "alert", hidden: true });
  const body = h("div", {});
  let changing = false;
  const date = (when) => new Date(when).toLocaleString(undefined, { dateStyle: "medium", timeStyle: "short" });
  const take = (next) => { plan = next.plan ?? null; changing = false; draw(); };

  const form = () => {
    const folder = field("Folder on the home Mac", { name: "folder", autocomplete: "off", autocapitalize: "off", spellcheck: false, maxLength: 1000, value: plan?.folder ?? "", placeholder: "/Volumes/Backups" });
    const every = h("select", { name: "every" }, [["day", "Every day"], ["week", "Every week"]].map(([value, label]) => h("option", { value, selected: plan?.every === value }, label)));
    const keep = field("Backups to keep, 1 to 60", { name: "keep", type: "number", min: 1, max: 60, step: 1, inputMode: "numeric", value: plan?.keep ?? 7 });
    const effect = h("p", { role: "status" });
    /// What the numbers mean, before anything is saved.
    const explain = () => {
      const count = Number(keep.lastChild.value), here = plan?.folder === folder.lastChild.value.trim() ? plan.kept.length : 0;
      if (!keep.lastChild.checkValidity()) { effect.textContent = "Choose how many to keep, from 1 to 60."; return; }
      const going = here + 1 - count;
      effect.textContent = `Home keeps the newest ${count === 1 ? "backup" : `${count} backups`}, which reaches back about ${count} ${everyWord[every.value]}${count === 1 ? "" : "s"}. `
        + "Each time a new one has been checked, older ones that Home made in this folder are deleted for good."
        + (going > 1 ? ` The next backup will delete ${going} of the ${here} that are there now.` : "")
        + (plan && here === 0 ? " Backups in the earlier folder stay there, and Home no longer deletes them." : "");
    };
    for (const part of [folder.lastChild, every, keep.lastChild]) part.addEventListener("input", explain);
    explain();
    const save = h("button", { type: "submit", className: "main" }, plan ? "Save changes" : "Turn on automatic backups");
    return h("form", { className: "panel", onsubmit: (event) => {
      event.preventDefault();
      run(save, problem, async () => {
        const wasOn = Boolean(plan);
        take(await api("PUT", "/backup/plan", { folder: folder.lastChild.value.trim(), every: every.value, keep: Number(keep.lastChild.value) }));
        tell(wasOn ? "Automatic backups changed." : "Automatic backups are on.");
      });
    } }, folder, h("p", { className: "quiet" }, "Enter the full path of a folder that’s already there, on another disk if you can. In Finder, hold Option while you right-click the folder, and choose Copy as Pathname."),
    h("label", {}, "How often", every), keep, effect,
    h("div", { className: "row" }, save, plan && h("button", { type: "button", onclick: () => { changing = false; problem.hidden = true; draw(); body.querySelector("[data-change]").focus(); } }, "Cancel")));
  };

  const overview = () => {
    const [newest] = plan.kept;
    const now = h("button", { type: "button", className: "main", "data-busy": "Backing up…", onclick: () => run(now, problem, async () => {
      try {
        take(await api("POST", "/backup/plan/run", {}));
        tell("Backup made and checked.");
      } catch (error) {
        // The server keeps the reason too, so it is shown once, where it stays.
        const latest = await api("GET", "/backup/plan").catch(() => null);
        if (latest) take(latest);
        if (latest?.plan?.problem !== error.message) throw error;
      }
      body.querySelector("[data-now]")?.focus();
    }) }, "Back up now");
    now.dataset.now = "";
    const change = h("button", { type: "button", onclick: () => { changing = true; problem.hidden = true; draw(); body.querySelector("form input").focus(); } }, "Change");
    change.dataset.change = "";
    const off = sureButton("Turn off", "Turn off automatic backups?", problem, async () => {
      await api("DELETE", "/backup/plan");
      take({});
    }, "Automatic backups are off. The files stay where they are.");
    return [h("p", {}, h("span", { className: "badge good" }, "On"), ` Every ${everyWord[plan.every]}, keeping the newest ${plan.keep}.`),
      h("p", { className: "quiet place" }, "Folder: ", h("code", {}, plan.folder)),
      plan.sameDisk && h("p", { className: "bad" }, "This folder is on the same disk as the home. If that disk fails, the home and these backups are lost together. A folder on an external disk is safer."),
      plan.problem && h("p", { className: "bad", role: "alert" }, "The last try failed, and nothing was deleted. " + plan.problem),
      h("p", {}, newest ? `Last backup: ${date(newest.made)}, ${sizeOf(newest.size)}, read back and checked.` : "No backup has been made here yet."),
      h("div", { className: "row" }, now, change, off),
      plan.kept.length > 0 && h("details", { className: "kept" }, h("summary", {}, `Kept now (${plan.kept.length})`),
        h("ul", { className: "files" }, plan.kept.map((file) => h("li", {}, file.name, h("small", {}, `${date(file.made)}, ${sizeOf(file.size)}`)))))].filter(Boolean);
  };

  const draw = () => {
    if (plan && !changing) body.replaceChildren(...overview());
    else if (!hasCode) body.replaceChildren(h("p", {}, "Make a backup code first. Automatic backups open with the same one."));
    else body.replaceChildren(...plan ? [] : [h("p", {}, "Automatic backups are off.")], form());
  };
  draw();
  const mine = opening;
  // A backup that Home made meanwhile shows up. Nothing is redrawn under someone's hands.
  refreshPage = async (turn) => {
    const busy = () => mine !== turn || turn !== opening || changing || !plan || body.querySelector("[data-asking], :disabled, details[open]");
    if (busy()) return;
    const before = plan, next = await api("GET", "/backup/plan");
    if (!busy() && plan === before && JSON.stringify(next.plan) !== JSON.stringify(plan)) take(next);
  };
  return { codeMade: () => { if (!hasCode) { hasCode = true; draw(); } },
    section: h("section", { className: "section" }, h("h2", {}, "3. Automatic backups"),
      h("p", { className: "quiet" }, "Home can save backups by itself while it’s on, also with no page open. Each one is read back and checked before it counts. If a try fails, the earlier ones stay and Home tries again after an hour."),
      problem, body) };
}

const partNames = { chats: "Chats", files: "Files", facts: "Facts", digests: "Digests", schedules: "Schedules", results: "Digest results" };

/// Shows what a move from localGPT.app would do. It only reads, on both sides.
function moveSection() {
  const problem = rowProblem();
  const result = h("div", {});
  let turn = 0;
  const close = () => { turn++; result.replaceChildren(); show.hidden = false; cancel.hidden = true; show.focus(); };
  // The server only reads, so nothing has to be undone.
  const cancel = h("button", { type: "button", hidden: true, onclick: close }, "Cancel");
  const show = h("button", { type: "button", onclick: async () => {
    const mine = ++turn;
    problem.hidden = true;
    show.hidden = true;
    cancel.hidden = false;
    cancel.focus();
    result.replaceChildren(h("p", { className: "quiet", role: "status" }, "Reading localGPT.app’s data…"));
    try {
      const preview = await api("POST", "/migration/preview", {});
      if (mine !== turn || !result.isConnected) return;
      cancel.hidden = true;
      result.replaceChildren(movePreview(preview, close));
      const title = result.querySelector("h3");
      title.focus({ preventScroll: true });
      title.scrollIntoView();
    } catch (error) {
      if (mine !== turn || !result.isConnected) return;
      close();
      problem.textContent = error.message;
      problem.hidden = false;
    }
  } }, "Preview the move");
  return h("section", { className: "section" }, h("h2", {}, "Move from localGPT.app"),
    h("p", { className: "quiet" }, "See what would come to Home from localGPT.app on this Mac. Looking changes nothing here or there, and sends nothing to a provider."),
    problem, h("div", { className: "row" }, show, cancel, h("button", { type: "button", onclick: () => openImport() }, "Choose what to bring over")), result);
}

function movePreview({ parts, unmatched, hasInstructions, problems }, close) {
  const cell = (value) => h("td", { className: "right" }, value.toLocaleString());
  const list = (...items) => h("ul", { className: "lines" }, items.filter(Boolean).map((item) => h("li", {}, item)));
  const { name } = state.account;
  return h("div", { className: "panel" }, h("h3", { tabIndex: -1 }, "Preview. Nothing has been moved"),
    h("div", { className: "table" }, h("table", {},
      h("thead", {}, h("tr", {}, h("th", { scope: "col" }, "What"), ...["Found", "Already here", "To add"].map((title) => h("th", { scope: "col", className: "right" }, title)))),
      h("tbody", {}, parts.map(({ kind, found, duplicates }) => h("tr", {}, h("th", { scope: "row" }, partNames[kind]), cell(found), cell(duplicates), cell(found - duplicates)))))),
    h("p", { className: "quiet" }, "Already here also counts something that is in localGPT.app twice. It would be added once."),
    h("h3", {}, "Where it would go"),
    list(`To your own account, ${name}. No one else would see it.`, "Schedules would start paused, so nothing runs in both apps.",
      hasInstructions && "The shared instructions apply to everyone here, so you would decide about them separately."),
    h("h3", {}, "What can’t move, or needs you"),
    list("Provider keys are never moved. Enter them again in Providers and models.",
      ...unmatched.map(({ service, chats }) => `${count(chats, "chat")} with ${service} could be read, but not continued, because Home has no provider for ${chats === 1 ? "it" : "them"}.`), ...problems),
    h("h3", {}, "Ways to go back"),
    list("localGPT.app keeps all its data, so you could go on using it.",
      "Download a backup on this page before the move. Restored into a new Home, it brings everyone back to that moment.",
      "Or remove single chats, files and digests here. That doesn’t change localGPT.app."),
    h("div", { className: "row" }, h("button", { type: "button", onclick: close }, "Close preview")));
}

/// Copies what the owner chose from localGPT.app. Nothing is copied before the owner has read what it means.
const openImport = () => openPage("backup", "Bring over from localGPT.app", async () => {
  const [contents, backup] = await Promise.all([api("POST", "/migration/contents", {}), api("GET", "/backup")]);
  const kinds = ["chats", "files", "facts", "digests"].filter((kind) => contents[kind].length);
  if (!kinds.length && !contents.instructions) return [h("p", {}, "localGPT.app has nothing to bring over.")];
  const chosen = Object.fromEntries(kinds.map((kind) => [kind, new Set(contents[kind].map(({ id }) => id))]));
  const problem = rowProblem(), question = h("div", {}), page = h("div", {});

  const group = (kind) => {
    const picked = chosen[kind], title = h("summary", {}), all = h("button", { type: "button", onclick: () => {
      const wanted = picked.size < contents[kind].length;
      for (const box of boxes.querySelectorAll("input")) if (box.checked !== wanted) box.click();
    } });
    const draw = () => {
      title.textContent = `${partNames[kind]}: ${picked.size} of ${contents[kind].length} chosen`;
      all.textContent = picked.size < contents[kind].length ? "Choose all" : "Choose none";
    };
    const boxes = h("div", { className: "picks" }, contents[kind].map(({ id, title }) => h("label", { className: "check" },
      h("input", { type: "checkbox", checked: true, onchange: (event) => { if (event.target.checked) picked.add(id); else picked.delete(id); draw(); } }), title || "Without a title")));
    draw();
    return h("details", { className: "group", "data-kind": kind }, title, h("div", { className: "row" }, all), boxes);
  };
  const extra = (label, checked, about) => {
    const box = h("input", { type: "checkbox", checked });
    return { box, node: h("div", { className: "group" }, h("label", { className: "check" }, box, label), h("div", { className: "quiet" }, about)) };
  };
  const schedules = extra("Schedules of the chosen digests, with their results", true, "Schedules arrive paused, so nothing runs in both apps. You can take each one over later, under Digests.");
  const instructions = extra("Shared instructions", false, ["They apply to everyone here and replace the ones this home has now:", h("blockquote", {}, contents.instructions)]);

  const next = h("button", { type: "submit", className: "main" }, "Bring over…");
  const form = h("form", { oninput: () => question.replaceChildren(), onsubmit: (event) => {
    event.preventDefault();
    run(next, problem, async () => {
      const choice = { ...Object.fromEntries(["chats", "files", "facts", "digests"].map((kind) => [kind, [...chosen[kind] ?? []]])),
        schedules: schedules.box.checked, instructions: Boolean(contents.instructions) && instructions.box.checked };
      if (!kinds.some((kind) => chosen[kind].size) && !choice.instructions) throw new Error("Choose something to bring over.");
      question.replaceChildren(ask(choice));
      question.querySelector("h3").focus();
    });
  } }, h("fieldset", { "aria-label": "What to bring over" }, kinds.map(group), kinds.includes("digests") && schedules.node, contents.instructions && instructions.node),
  problem, h("div", { className: "row" }, next));

  const ask = (choice) => {
    const trouble = rowProblem(), some = kinds.filter((kind) => choice[kind].length);
    const cancel = h("button", { type: "button", onclick: () => { question.replaceChildren(); next.focus(); } }, "Cancel");
    const yes = h("button", { type: "button", className: "main", "data-busy": "Bringing it over…", onclick: () => run(yes, trouble, async () => {
      const choices = form.querySelector("fieldset");
      choices.disabled = next.disabled = cancel.disabled = true;
      try {
        const result = await api("POST", "/migration/import", choice);
        const [digests, chats] = await Promise.all([api("GET", "/digests"), api("GET", "/chats")].map((answer) => answer.catch(() => null)));
        if (!state.account) return;
        // The new chats belong in the list, whichever page is open by now.
        state.chats = [...state.chats, ...(chats ?? []).filter((chat) => !state.chats.some(({ id }) => id === chat.id))];
        drawList(openNow());
        if (!page.isConnected) { tell("What you chose from localGPT.app is here now."); return; }
        page.replaceChildren(importResult(result, digests?.schedules.filter((schedule) => schedule.awaitsHandoff).length ?? 0));
        page.querySelector("h2").focus();
      } catch (error) {
        // It’s saved in parts, so some of it can be here after a failure.
        if (!error.status || error.status >= 500) throw new Error(error.message + " Some of it may be here already. Bring it over again to complete it. Nothing is added twice.");
        throw error;
      } finally { choices.disabled = next.disabled = cancel.disabled = false; }
    }) }, "Bring these over");
    const linked = (choice.chats.length || choice.digests.length) && ["files", "facts"].some((kind) => kinds.includes(kind) && choice[kind].length < contents[kind].length);
    return h("div", { className: "panel", role: "group", "aria-label": "Bring these over", onkeydown: (event) => { if (event.key === "Escape" && !cancel.disabled) cancel.click(); } },
      h("h3", { tabIndex: -1 }, "Copy this into your account?"),
      h("p", {}, [...some.map((kind) => count(choice[kind].length, partNames[kind].slice(0, -1).toLowerCase())), choice.instructions && "the shared instructions"].filter(Boolean).join(", ") + "."),
      h("ul", { className: "lines" }, [
        some.length && `They go to your own account, ${state.account.name}. No one else sees them.`,
        linked && "Files and facts that a chosen chat or digest uses come along, even if they aren’t chosen.",
        choice.digests.length && choice.schedules && "The digests bring their schedules, paused, and their results.",
        choice.instructions && "Everyone’s chats use the shared instructions from localGPT.app from then on.",
        "What is here already stays as it is and isn’t added twice. Something you removed here comes back if it’s chosen.",
        "This can’t be undone in one step. " + (backup.last ? `Your last backup is from ${new Date(backup.last).toLocaleString(undefined, { dateStyle: "long", timeStyle: "short" })}.` : "No backup has been downloaded yet."),
      ].filter(Boolean).map((line) => h("li", {}, line))),
      trouble, h("div", { className: "row" }, yes, cancel));
  };

  page.replaceChildren(h("section", { className: "section" }, h("h2", {}, "1. Backup first"),
    h("p", {}, "A backup is the only way to bring everyone back to how it is now. " + (backup.last ? "Last downloaded " + new Date(backup.last).toLocaleString(undefined, { dateStyle: "long", timeStyle: "short" }) + "." : "No backup has been downloaded yet.")),
    h("div", { className: "row" }, h("button", { type: "button", onclick: () => openBackup() }, "Go to Backup"))),
  h("section", { className: "section" }, h("h2", {}, "2. Choose what to bring over"),
    h("p", { className: "quiet" }, "localGPT.app keeps everything. Home only copies, and sends nothing to a provider. Provider keys never come along."), form, question));
  return [page];
});

function importResult({ parts, unmatched, instructions }, waiting) {
  const shown = parts.filter(({ chosen }) => chosen), left = shown.some((part) => part.left);
  const cell = (value) => h("td", { className: "right" }, value.toLocaleString());
  const notes = [
    left && "There was no room for some digests, schedules or results. Home leaves out older ones first. They are still in localGPT.app.",
    unmatched > 0 && `${count(unmatched, "chat")} can be read but not continued, because Home has no provider for ${unmatched === 1 ? "it" : "them"}. After adding OpenAI or NVIDIA in Providers and models, bring the chats over again. Chats with the offline demo stay as they are.`,
    waiting > 0 && `${count(waiting, "schedule")} ${waiting === 1 ? "is" : "are"} paused here, because localGPT.app may still run ${waiting === 1 ? "it" : "them"}. Under Digests you can take ${waiting === 1 ? "it" : "each one"} over.`,
    instructions && "Everyone’s chats use the shared instructions from localGPT.app now.",
    "localGPT.app still has everything.",
  ].filter(Boolean);
  return h("section", { className: "section" }, h("h2", { tabIndex: -1 }, parts.some(({ added }) => added) || instructions ? "Brought over" : "Everything was here already"),
    shown.length > 0 && h("div", { className: "counts" }, h("table", {},
      h("thead", {}, h("tr", {}, h("th", { scope: "col" }, "What"), ["Chosen", "Added", "Here already", left && "No room"].filter(Boolean).map((title) => h("th", { scope: "col", className: "right" }, title)))),
      h("tbody", {}, shown.map((part) => h("tr", {}, h("th", { scope: "row" }, partNames[part.kind]), cell(part.chosen), cell(part.added), cell(part.present), left && cell(part.left)))))),
    h("ul", { className: "lines" }, notes.map((note) => h("li", {}, note))),
    h("div", { className: "row" }, waiting > 0 && h("button", { type: "button", onclick: () => openDigests() }, "Go to Digests"), h("button", { type: "button", onclick: () => openImport() }, "Choose again")));
}

const openYou = () => openPage("you", "Your account", async () => {
  const mine = opening, list = await deviceList(true), devices = list && deviceSection(list);
  refreshPage = async (turn) => { if (mine === turn && turn === opening) await devices?.look(); };
  const problem = h("p", { className: "bad", role: "alert", hidden: true });
  const done = h("span", { className: "quiet", role: "status" });
  const save = h("button", { type: "submit", className: "main" }, "Change password");
  const form = h("form", { className: "panel", onsubmit: (event) => {
    event.preventDefault();
    done.textContent = "";
    run(save, problem, async () => {
      const { current, password, again } = Object.fromEntries(new FormData(form));
      if (password !== again) throw new Error("The two passwords don’t match.");
      await api("POST", "/password", { current, new: password });
      form.reset();
      done.textContent = "Changed. You’re signed out everywhere else.";
    });
  } }, field("Current password", { name: "current", type: "password", autocomplete: "current-password" }), ...passwordPair("New password"),
  problem, h("div", { className: "row" }, save, done));
  const trouble = h("p", { className: "bad", role: "alert", hidden: true });
  const ended = h("span", { className: "quiet", role: "status" });
  const others = h("button", { type: "button", onclick: () => run(others, trouble, async () => {
    await api("DELETE", "/sessions/others");
    ended.textContent = "Done. Only this browser is signed in.";
  }) }, "Sign out other browsers");
  const { version } = await api("GET", "/state");
  return [h("section", { className: "section" }, h("h2", {}, state.account.name), h("p", { className: "quiet" }, roleNames[state.account.role]), form),
    state.account.role === "owner" && accessSection(await accessSettings()),
    h("section", { className: "section" }, h("h2", {}, "This month"), meter(await api("GET", "/usage")).filter(Boolean),
      h("p", { className: "quiet" }, isChild() ? ["Your parents can read your chats, and see how much you use and when you sign in. ", h("button", { type: "button", className: "link", onclick: openRules }, "More about that")]
        : "Admins can see how much you use and when you sign in. They have no page that shows what you write.")),
    devices?.node,
    h("section", { className: "section" }, devices && h("p", { className: "quiet" }, "Signing out other browsers includes your other devices. They stay in the list and can sign in again."),
      trouble, h("div", { className: "row" }, others, ended)),
    // The printed code works only on the Mac.
    onMac && state.account.role === "owner" && recoverySection((await api("GET", "/recovery")).exists),
    onMac && state.account.role === "admin" && takeOverSection(),
    version && h("p", { className: "quiet" }, `${homeName} ${version}`)].filter(Boolean);
});

/// How the owner lets other devices in. Null for someone who isn't the owner any more, and on another device, where it can't be changed.
const accessSettings = async () => !onMac ? null : api("GET", "/admin/access").catch((error) => { if (error.status === 403) return null; throw error; });

const accessSection = (access) => access && h("section", { className: "section" }, h("h2", {}, "Access from other devices"),
  h("p", { className: "quiet" }, access.on ? `On, at ${access.address}.` : "Off. Only this Mac can open this home."),
  h("div", { className: "row" }, h("button", { type: "button", onclick: () => openAccess() }, access.on ? "Change access" : "Set up access")));

const openAccess = () => openPage("you", "Access from other devices", async () => {
  const mine = opening;
  let access = await accessSettings();
  if (!access) throw new Error("Access from other devices can’t be changed here.");
  const now = h("section", { className: "section" }), network = h("section", { className: "section" });
  const take = (next) => {
    access = next;
    draw();
    now.querySelector("h2").focus();
  };
  const draw = () => {
    now.replaceChildren(...accessNow(access, take));
    network.replaceChildren(h("h2", {}, access.on ? "Use another network or address" : "Network"), networkForm(access, take));
  };
  draw();
  refreshPage = async (turn) => {
    // Never under someone's hands.
    const busy = () => mine !== turn || turn !== opening || network.contains(document.activeElement) || main.querySelector(".column :is([data-asking], .panel, :disabled)");
    if (busy()) return;
    const next = await accessSettings();
    if (!busy() && next && JSON.stringify(next) !== JSON.stringify(access)) { access = next; draw(); }
  };
  return [h("p", { className: "quiet" }, "Phones and other computers in a private network of yours can open this home. Home itself still answers only this Mac. The network’s own program on this Mac passes them on, and you set that up there."), now, network];
});

function accessNow({ on, network, address, networks }, take) {
  if (!on) return [h("h2", { tabIndex: -1 }, "Access is off"), h("p", {}, "Only this Mac can open this home.")];
  const problem = rowProblem();
  return [h("h2", { tabIndex: -1 }, "Access is on"),
    h("p", {}, `Home answers devices that come through ${networks.find(({ id }) => id === network)?.name ?? "the network"} at `, h("strong", { className: "address" }, address), "."),
    h("p", { className: "quiet" }, "Home can’t tell whether the network works, or whether it is private. Try the address on another device."),
    h("p", {}, "Turning it off signs out every other device at once and stops the replies they started. They stay in the list and can sign in again when it’s back on. This Mac goes on as before."), problem,
    h("div", { className: "row" }, sureButton("Turn access off", "Sign out every other device?", problem, async () => take(await api("PUT", "/admin/access", { on: false })), "Access is off. Only this Mac can open this home."))];
}

/// The address as the server saves it, or null when it can't be one. The server checks it again.
function homeAddress(text) {
  try {
    const { protocol, origin, username, password, pathname, search, hash } = new URL(text.trim());
    return protocol === "https:" && pathname === "/" && !(username || password || search || hash) ? origin : null;
  } catch { return null; }
}

/// Nothing changes before the owner has read what ends and said yes to that.
function networkForm(access, take) {
  const problem = rowProblem(), question = h("div", {});
  const address = field("Address", { name: "address", inputMode: "url", autocomplete: "off", autocapitalize: "none", spellcheck: false, maxLength: 300, value: access.address, placeholder: "https://home.example.ts.net" });
  const next = h("button", { type: "submit" }, access.on ? "Switch…" : "Turn access on…");
  const form = h("form", { oninput: () => question.replaceChildren(), onsubmit: (event) => {
    event.preventDefault();
    run(next, problem, async () => {
      const chosen = access.networks.find(({ id }) => id === new FormData(form).get("network")), wanted = homeAddress(address.lastChild.value);
      if (!wanted) throw new Error("Enter the full address, such as https://home.example.ts.net, with nothing after it.");
      const moved = chosen.id !== access.network || wanted !== access.address;
      if (access.on && !moved) throw new Error("Home uses this network and address already.");
      const devices = await api("GET", "/devices");
      question.replaceChildren(ask(chosen, wanted, moved && access.address !== "", devices.length));
      question.querySelector("h3").focus();
    });
  } }, h("fieldset", {}, h("legend", {}, "How other devices reach this Mac"), access.networks.map(({ id, name, note }) =>
    h("label", { className: "check network" }, h("input", { type: "radio", name: "network", value: id, checked: id === access.network }), h("span", {}, name, h("small", {}, note))))),
  address, problem, h("div", { className: "row" }, next));

  const ask = (chosen, wanted, moved, devices) => {
    const trouble = rowProblem();
    const yes = h("button", { type: "button", className: "main", onclick: () => run(yes, trouble, async () => take(await api("PUT", "/admin/access", { on: true, network: chosen.id, address: wanted })),
      access.on ? "Home uses the new address now." : "Access is on.") }, access.on ? "Switch now" : "Turn access on");
    const leave = () => { question.replaceChildren(); next.focus(); };
    return h("div", { className: "panel", role: "group", "aria-label": yes.textContent, onkeydown: (event) => { if (event.key === "Escape") leave(); } },
      h("h3", { tabIndex: -1 }, access.on ? "Switch to this address?" : "Let other devices in?"),
      h("p", {}, `${chosen.name}, at `, h("strong", { className: "address" }, wanted)),
      h("ul", {}, h("li", {}, "Any device that reaches this address can see that a home is here. To open it, a new device needs a link from this Mac and the password of the person who uses it."),
        devices > 0 && h("li", {}, `${count(devices, "device")} added before ` + (!moved ? "can sign in again." : devices === 1 ? "is removed and needs a new link." : "are removed and need a new link.")),
        access.on && h("li", {}, "Everyone on another device is signed out at once, and the replies they started stop.")),
      trouble, h("div", { className: "row" }, yes, h("button", { type: "button", onclick: leave }, "Cancel")));
  };
  return h("div", {}, form, question);
}

/// The printed code lets an admin take over when the owner can't be reached.
function recoverySection(exists) {
  const problem = h("p", { className: "bad", role: "alert", hidden: true });
  const save = h("button", { type: "submit" }, exists ? "Make a new code" : "Make a recovery code");
  const page = h("div", {});
  const form = h("form", { onsubmit: (event) => {
    event.preventDefault();
    run(save, problem, async () => {
      const { code } = await api("POST", "/recovery", Object.fromEntries(new FormData(form)));
      form.hidden = true;
      page.replaceChildren(h("div", { className: "panel paper" }, h("h3", {}, "localGPT Home recovery code"), h("p", { className: "recovery" }, code),
        h("p", {}, "If the owner can’t be reached, an admin can sign in, open Your account and enter this code to become the owner. It works once. Keep this page somewhere safe, away from the Mac."),
        h("div", { className: "row" }, h("button", { type: "button", className: "main", onclick: () => print() }, "Print")),
        h("p", { className: "quiet" }, "The code is shown only now. Any earlier code no longer works.")));
    });
  } }, field("Current password", { name: "current", type: "password", autocomplete: "current-password" }), problem, h("div", { className: "row" }, save));
  return h("section", { className: "section" }, h("h2", {}, "Recovery code"),
    h("p", { className: "quiet" }, exists ? "A code has been made. Make a new one if the page is lost, which ends the earlier code."
      : "Print a code that lets an admin take over if you can’t be reached. Without one, no one can."), form, page);
}

function takeOverSection() {
  const problem = h("p", { className: "bad", role: "alert", hidden: true });
  const code = field("Recovery code", { name: "code", autocomplete: "off", autocapitalize: "characters", spellcheck: false });
  const take = sureButton("Become the owner", "Take over as owner?", problem, async () => {
    if (!code.lastChild.value.trim()) throw new Error("Enter the code from the printed page.");
    state.account = await api("POST", "/recovery/use", { code: code.lastChild.value });
    openYou();
  });
  return h("section", { className: "section" }, h("h2", {}, "If the owner can’t be reached"),
    h("p", { className: "quiet" }, "Enter the owner’s printed recovery code to become the owner. The earlier owner becomes an admin and keeps their chats."),
    code, problem, h("div", { className: "row actions" }, take));
}

// Start

setInterval(lookAgain, 10_000);
setInterval(comeBack, 10_000);
addEventListener("focus", lookAgain);
document.addEventListener("visibilitychange", lookAgain);
for (const event of ["online", "focus"]) addEventListener(event, comeBack);
document.addEventListener("visibilitychange", comeBack);
addEventListener("online", lookAgain);
// A browser can bring back a page as it was, also after its session ended.
addEventListener("pageshow", (event) => { if (event.persisted) location.reload(); });

// Another tab signed in or out.
// A link pasted into an open tab changes only the part after "#".
addEventListener("hashchange", () => { if (linkCode() || codeInLink("device")) location.reload(); });
addEventListener("storage", (event) => { if (event.key === "session" || event.key === null) location.reload(); });

let starts = 0;
async function start() {
  away = false;
  // Only the newest try counts. The answer to an earlier one would end what it began.
  const turn = ++starts;
  try {
    const { needsSetup, needsDevice, account } = await api("GET", "/state");
    if (turn !== starts) return;
    if (account) state.account = account; else session.end();
    if (needsDevice) addDevice();
    else if (needsSetup) setUp(codeInLink("setup"));
    else if (linkCode()) await join(linkCode());
    else {
      if (location.hash) history.replaceState(null, "", "/");
      if (account) await openHome(); else signIn();
    }
  } catch (error) {
    if (turn !== starts) return;
    away = true;
    if (error.status === 403 && !onMac) { session.end(); accessClosed(); return; }
    // After another try the page stays, so the keyboard does too.
    if (root.querySelector(".gate .trouble")) tell(`Still can’t open ${homeName}.`);
    else plainPage("Can’t open " + homeName, trouble(error, start));
  }
}

if (localStorage.getItem("signingOut") !== null) await finishLeaving(); else await start();
