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

// The session lives in this page's own storage and is sent by hand. Other servers on this Mac can't read it.
const session = {
  headers: () => { const token = localStorage.getItem("session"); return token ? { Authorization: "Bearer " + token } : {}; },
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
    state.reply?.abort();
    localStorage.removeItem("session");
    kept.clear();
    Object.assign(state, { account: null, unanswered: null, chats: [], models: [], gone: null, chat: null, reply: null, drafts: new Map(), asking: new Set(), helpline: null, children: [], guide: null });
    // The page's title and last notice can name people.
    document.title = "localGPT Home";
    tell("");
  },
};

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

/// Unsent text. A chat that hasn't started is `null`.
function setDraft(chat, text) {
  if (text) state.drafts.set(chat, text); else state.drafts.delete(chat);
  kept.set("draft " + (chat ?? "new"), text);
}

/// Brings back this person's unsent text after a reload. Returns the chat that was open.
function recall() {
  if (kept.get("person") !== state.account.id) kept.clear();
  kept.set("person", state.account.id);
  for (const name of kept.names()) {
    if (name.startsWith("draft ")) state.drafts.set(name === "draft new" ? null : name.slice(6), kept.get(name));
  }
  return kept.get("open");
}

/// The server no longer knows this session: access was turned off, or it was signed out elsewhere.
function signedOut() {
  session.end();
  signIn("You’ve been signed out. Sign in to continue.");
}

/// Reads the account again, because a role or access can change while the page is open.
async function checkAccount() {
  const { account } = await api("GET", "/state");
  if (account) state.account = account; else if (state.account) signedOut();
}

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
    throw new Error("The home server isn’t answering. Check that localGPT Home is open on the Mac.");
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
    .catch(() => { throw new Error("The home server isn’t answering. Check that localGPT Home is open on the Mac."); });
  const file = response.ok ? await response.blob() : null;
  const data = response.ok ? null : await response.json().catch(() => null);
  same();
  if (response.status === 401 && state.account) signedOut();
  if (!response.ok) throw new Error(data?.error ?? "This couldn’t be loaded.");
  return file;
}

const state = { account: null, unanswered: null, chats: [], models: [], gone: null, chat: null, reply: null, drafts: new Map(), asking: new Set(), helpline: null, children: [], guide: null };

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
      h("p", {}, "Open the localGPT Home app on the Mac and choose Open in Browser. That link lets you create the owner account."))));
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
      .catch(() => { throw new Error("The home server stopped answering. Check that localGPT Home is open on the Mac, then try again."); });
    if (!response.ok) throw new Error((await response.json().catch(() => null))?.error ?? "The backup couldn’t be restored.");
    history.replaceState(null, "", "/");
    signIn("The backup is restored. Sign in with the name and password you used before.");
  });
  root.querySelector(".gate > div").append(h("p", { className: "alternative" }, h("button", { type: "button", className: "plain", onclick: () => setUp(code) }, "Start a new home instead")));
}

const linkCode = () => new URLSearchParams(location.hash.slice(1)).get("join");

/// Opens an invitation or a link for a new password. The code stays in the address until it is used, so a reload keeps it.
async function join(code) {
  const page = (title, ...content) => root.replaceChildren(h("div", { className: "gate", role: "main" }, h("div", {}, h("h1", {}, title), ...content)));
  let holder;
  try {
    holder = await api("POST", "/join/check", { code });
  } catch (error) {
    page("This link can’t be opened", h("p", { role: "alert" }, error.message),
      h("button", { type: "button", className: "main", onclick: () => location.assign("/") }, "Go to localGPT Home"));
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
let frame, list, main;

/// Shows the pages this person's role has a use for.
function offerPages() {
  drawWaiting();
  for (const id of ["manage", "admin", "people", "usage"]) document.querySelector("#" + id).hidden = !managesHome();
  for (const id of ["files", "digests"]) document.querySelector("#" + id).hidden = isChild();
  document.querySelector("#rules").hidden = !isChild();
  document.querySelector("#backup").hidden = state.account.role !== "owner";
}

// Listens on the document, because Safari gives a clicked button no focus and keys then go to the page itself.
document.addEventListener("keydown", (event) => {
  if (!frame?.isConnected || document.querySelector("dialog[open]")) return;
  // Browsers keep Command N for a new window. The key's place is used, because Option changes the letter it types.
  if (event.altKey && !event.metaKey && !event.ctrlKey && !event.shiftKey && event.code === "KeyN") { event.preventDefault(); openMenu(false); openChat(null); }
  if (event.key === "Escape" && frame.classList.contains("open")) { openMenu(false); main.querySelector(".menu")?.focus(); }
});

async function openHome() {
  Object.assign(state, { chats: [], models: [], gone: null, chat: null, reply: null, drafts: new Map(), asking: new Set(), helpline: null, children: [], guide: null });
  // Before anything can be opened or typed.
  const last = recall();
  list = h("div", { className: "list", role: "group", "aria-label": "Chats" });
  main = h("main");
  const go = (action) => () => { openMenu(false); action(); };
  frame = h("div", { className: "frame",
    // While the menu is open the page behind it takes no clicks, so they arrive here.
    onclick: (event) => { if (event.target === frame) openMenu(false); } },
    h("button", { type: "button", className: "skip", onclick: () => (main.querySelector("textarea") ?? main.querySelector("h1"))?.focus() }, "Skip to the page"),
    h("nav", { "aria-label": "Main" },
      h("strong", {}, "localGPT Home"),
      h("button", { type: "button", id: "new", title: "Option N", onclick: go(() => openChat(null)) }, "New chat"),
      chatSearch(),
      list,
      h("div", { className: "foot" },
        h("button", { type: "button", id: "files", className: "plain", onclick: go(openFiles) }, "Files and facts"),
        h("button", { type: "button", id: "digests", className: "plain", onclick: go(openDigests) }, "Digests"),
        h("p", { id: "manage", className: "quiet" }, "Manage this home"),
        h("button", { type: "button", id: "admin", className: "plain", onclick: go(openAdmin) }, "Providers and models"),
        h("button", { type: "button", id: "people", className: "plain", onclick: go(openPeople) }, "People"),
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
  let chats, models;
  try {
    [chats, models] = await Promise.all([api("GET", "/chats"), api("GET", "/models")]);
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
    drawList(openNow());
    return;
  }
  state.chats = chats;
  takeModels(models);
  if (!state.models.length && managesHome() && !state.chats.length) await openAdmin();
  else await openChat(chats.some((chat) => chat.id === last) ? last : null);
}

/// On a narrow window the menu covers the page, which can't be reached until the menu closes.
function openMenu(open) {
  if (!frame) return;
  frame.classList.toggle("open", open);
  main.inert = open;
  main.querySelector(".menu")?.setAttribute("aria-expanded", String(open));
  if (open) frame.querySelector("nav button").focus();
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
    await api("DELETE", "/session", undefined, { Authorization: "Bearer " + localStorage.getItem("signingOut") });
  } catch (error) {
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
const openNow = () => frame.querySelector(".foot [aria-current=page]")?.id ?? state.chat?.id;

function drawList(current) {
  const row = (chat) => h("button", {
    type: "button", title: chat.title, "aria-current": chat.id === current ? "page" : null,
    onclick: () => { openMenu(false); openChat(chat.id); },
  }, chat.title);
  const group = (title, chats) => chats.length ? [h("h3", {}, title), ...chats.map(row)] : [];
  const active = state.chats.filter((chat) => !chat.archived), archived = state.chats.filter((chat) => chat.archived);
  const pinned = active.filter((chat) => chat.pinned), others = active.filter((chat) => !chat.pinned);
  const open = list.querySelector("details")?.open || archived.some((chat) => chat.id === current);
  const place = list.scrollTop;
  list.replaceChildren(...group("Pinned", pinned), ...pinned.length ? group("Chats", others) : others.map(row),
    ...archived.length ? [h("details", { open }, h("summary", {}, `Archived (${archived.length})`), archived.map(row))] : [],
    ...state.chats.length ? [] : [h("p", { className: "quiet" }, "Your chats will appear here.")]);
  list.scrollTop = place;
  document.title = "localGPT Home";
  for (const page of ["new", "files", "digests", "admin", "people", "usage", "backup", "rules", "you"]) {
    const button = document.getElementById(page);
    if ((current ?? "new") === page) {
      button.setAttribute("aria-current", "page");
      if (current) document.title = button.firstChild.textContent + " · localGPT Home";
    } else button.removeAttribute("aria-current");
  }
  offerPages();
}

/// Finds chats by their name or what was said in them. While there are words in the box, results replace the list.
function chatSearch() {
  const found = h("div", { className: "list found", hidden: true });
  let turn = 0, timer;
  const look = async () => {
    const mine = ++turn, text = input.value.trim();
    found.hidden = !text;
    list.hidden = Boolean(text);
    if (!text) { found.replaceChildren(); return; }
    let content;
    try {
      const matches = await api("POST", "/chats/search", { text });
      content = matches.length ? [h("p", { className: "quiet", role: "status" }, count(matches.length, "chat")), ...matches.map((match) => h("button", { type: "button", title: match.title,
        onclick: () => { openMenu(false); openChat(match.chat, match.message); } },
      h("span", {}, match.title), h("small", {}, [match.archived && "Archived", match.excerpt].filter(Boolean).join(" · "))))]
        : [h("p", { className: "quiet", role: "status" }, "No chats have these words.")];
    } catch (error) { content = [h("p", { className: "bad" }, error.message)]; }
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
  return [input, found];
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
    lookAfterChildren();
    if (turn !== opening) return;
    if (state.account.role === role) {
      // On every page of a child, because the helpline can change on any of them.
      const own = isChild() ? await ownRules() : null;
      if (turn === opening) await refreshPage?.(turn, own);
      return;
    }
    offerPages();
    const page = frame.querySelector(".foot [aria-current=page]")?.id;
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

/// Chat titles stay inside the page. A tab title would reach browser history and synced tabs.
function show(title, detail, actions, ...content) {
  main.replaceChildren(...[heading(title, detail, actions), helpline(), ...content].filter(Boolean));
}

function heading(title, detail, actions) {
  return h("header", {},
    h("button", { type: "button", className: "menu", "aria-expanded": "false", onclick: () => openMenu(true) }, "Menu"),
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

/// `message` is a search result to bring into view.
async function openChat(id, message) {
  let turn = ++opening;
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
    } catch (error) {
      if (turn === opening && state.account) show("Chat unavailable", null, null, h("div", { className: "scroll" }, trouble(error, () => openChat(id),
        h("button", { type: "button", onclick: () => openChat(null) }, "New chat"))));
      return;
    } finally { arrived(); }
  } else {
    // A failed reply may have changed what is known about a model.
    starting = turn;
    const models = await api("GET", "/models").catch(() => null);
    if (starting === turn) starting = 0;
    // A page that stays in view keeps the models its picker was made from.
    if (models && (turn === opening || !state.models.length)) takeModels(models);
  }
  const own = await rules;
  if (turn !== opening || !state.account) return;
  state.chat = saved?.chat ?? null;
  // The answer to this question was lost, but the server has it, as the chat shows. Asking it again is a new message.
  const unsure = saved && state.unanswered && JSON.parse(state.unanswered.content);
  if (unsure?.chat === id && unsure.text === saved.messages.findLast((message) => message.role === "user")?.text) state.unanswered = null;
  kept.set("open", id);
  drawList(id);

  const column = h("div", { className: "column" });
  const scroll = h("div", { className: "scroll" }, column);
  const problem = h("p", { className: "bad", role: "alert", hidden: true });
  const input = h("textarea", {
    rows: 1, "aria-label": "Message", placeholder: "Message", maxLength: 200000, value: state.drafts.get(id) ?? "",
    oninput: () => { setDraft(id, input.value); fit(); update(); },
    onkeydown: (event) => {
      if (event.key === "Enter" && !event.shiftKey && !event.isComposing) { event.preventDefault(); send(); }
    },
  });
  const fit = () => { input.style.height = "auto"; input.style.height = input.scrollHeight + 2 + "px"; };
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
  const ready = () => input.value.trim() && (state.chat || picker.value !== "");
  const update = () => {
    button.textContent = state.reply ? "Stop" : "Send";
    button.disabled = !state.reply && !ready();
  };

  const model = () => state.chat && h("span", { title: "Model ID: " + state.chat.model }, chatModelName(state.chat) + " · " + state.chat.providerName);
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
    return h("details", { className: "more" }, h("summary", { "aria-label": "Chat options", title: "Chat options" }, "•••"), h("div", { className: "options" },
      h("button", { type: "button", onclick: rename }, "Rename"),
      !archived && h("button", { type: "button", onclick: act({ pinned: !pinned }, pinned ? "Chat unpinned." : "Chat pinned.") }, pinned ? "Unpin" : "Pin"),
      h("button", { type: "button", onclick: act({ archived: !archived }, archived ? "Chat restored." : "Chat archived. Find it under Archived in the menu.") }, archived ? "Restore" : "Archive"),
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

  // The files are chosen before the first question and stay with the chat, like its model.
  const about = state.chat || isChild() ? null : filePicker(turn);
  const lost = saved && saved.files.length < saved.chat.files.length;
  const closed = (...content) => h("div", { className: "compose" }, h("div", { className: "column" }, problem, h("p", { className: "quiet" }, ...content)));
  let compose, limits = null;
  if (saved?.chat.archived) {
    compose = closed("This chat is archived. ", h("button", { type: "button", onclick: (event) => run(event.currentTarget, problem, () => change({ archived: false })) }, "Restore to continue"));
  } else if (lost) {
    compose = closed("A file or fact this chat asks about was removed, so it can’t be continued. Start a new chat to go on.");
  } else if (saved && !saved.available) {
    compose = closed("This chat’s model is no longer available. Start a new chat to continue.");
  } else if (!saved && !state.models.length) {
    compose = null;
    // A parent may be choosing one right now.
    if (isChild()) refreshPage = async (now) => {
      if (now !== turn || now !== opening || !(await api("GET", "/models")).length) return;
      if (now === opening) openChat(null);
    };
  } else {
    const box = h("div", { className: "column box" }, !isChild() && problem, !state.chat && swapped, input,
      about?.panel,
      h("div", { className: "row" }, state.chat ? h("span") : h("div", { className: "row choices" }, picker, about?.button), button));
    // The box goes away while a child can't ask, so what went wrong stays outside it.
    if (isChild()) limits = childLimits(id, own, box, problem, (item) => send(item.question, item.id));
    compose = h("div", { className: "compose" }, limits && h("div", { className: "column limits" }, limits.panel, problem), box);
    if (limits) refreshPage = (now, rules) => { if (now === turn) limits.take(rules); };
  }

  const atEnd = () => scroll.scrollHeight - scroll.scrollTop - scroll.clientHeight < 80;
  const toEnd = () => { scroll.scrollTop = scroll.scrollHeight; };

  /// Sends what is in the message box, or an earlier question that someone chose to send again. `allowed` is a parent's yes to it.
  const send = async (earlier, allowed) => {
    const text = earlier ?? input.value.trim();
    if (state.reply || !(earlier || ready())) return;
    problem.hidden = true;
    // A question asked here while another new chat is opening keeps this one in view.
    if (!id && starting && starting === opening) turn = ++opening;
    const waiting = new AbortController();
    state.reply = waiting;
    button.disabled = true;
    input.readOnly = !earlier; // So nothing typed meanwhile is lost with the sent text.
    const model = state.models[picker.value];
    const question = {
      chat: state.chat?.id, provider: model?.providerID, model: model?.model, text, allowed,
      timeZone: Intl.DateTimeFormat().resolvedOptions().timeZone, files: about?.chosen(),
    };
    // Another page opened meanwhile doesn't offer the question again, unless sending it fails. The tab keeps it until
    // the server has it, so a reload in between doesn't lose it.
    const drafts = state.drafts;
    if (!earlier) drafts.delete(id);
    try {
      const chat = await sendOnce(question);
      if (!earlier) {
        // Something typed meanwhile stays.
        if (input.value.trim() === text) input.value = "";
        if (!drafts.has(id)) setDraft(id, "");
      }
      if (about && String([...state.asking]) === String(question.files ?? [])) state.asking = new Set();
      state.chats = [chat, ...state.chats.filter((other) => other.id !== chat.id)];
      if (turn !== opening) { drawList(openNow()); return; }
      if (!state.chat) { openChat(chat.id); return; }
      drawList(chat.id);
      fit();
      clearRetry();
      column.append(bubble({ role: "user", text }));
      follow(chat.id, waiting);
    } catch (error) {
      if (drafts !== state.drafts) return;
      const back = !earlier && !drafts.get(id);
      if (back) setDraft(id, text);
      if (turn !== opening) {
        // The same chat was opened again without the question, so it's drawn once more with it.
        if (back && !starting && (openNow() ?? null) === (id ?? null)) openChat(id);
        return;
      }
      state.reply = null;
      fail(error);
      update();
      limits?.look();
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
      showRetry(latest?.messages.at(-2)?.text, latest?.notFound);
    }
    if (stay) toEnd();
    state.reply = null;
    update();
    limits?.look();
  };

  const next = (...content) => column.append(h("div", { className: "next", "data-retry": "" }, ...content));
  /// The reply may still finish on the home Mac, so sending again isn't offered yet.
  const showReload = () => next(h("button", { type: "button", onclick: () => openChat(id) }, "Check for the reply"));

  /// What someone can do about a question without a full answer. Nothing is sent until they choose to.
  const showRetry = (question, notFound) => {
    if (!question || saved.chat.archived) return;
    const place = (chat, text) => { // Never replaces other unsent text.
      const draft = state.drafts.get(chat)?.trim();
      if (draft && draft !== text) throw new Error(chat ? "Send or clear what you’ve written first." : "Your new chat already has unsent text. Send or clear it first.");
      setDraft(chat, text);
    };
    const attempt = (action) => () => { problem.hidden = true; try { action(); } catch (error) { fail(error); } };
    const open = saved.available && !lost;
    next(h("div", { className: "row" },
      open && !notFound && h("button", { type: "button", onclick: () => send(question) }, "Send again"),
      open && h("button", { type: "button", onclick: attempt(() => {
        place(id, question);
        input.value = question;
        fit();
        update();
        input.focus();
      }) }, "Edit question"),
      h("button", { type: "button", onclick: attempt(() => {
        place(null, question);
        state.asking = new Set(lost ? [] : saved.chat.files);
        openChat(null);
      }) }, notFound ? "New chat with another model" : "Ask in a new chat")),
    open && !notFound && h("p", { className: "quiet" }, isChild() ? "Sending again can count as another question." : "Sending again is a new message to the provider, and may be charged."));
  };
  const clearRetry = () => column.querySelectorAll("[data-retry]").forEach((node) => node.remove());

  if (saved) {
    const pending = saved.messages.at(-1)?.state === "pending";
    column.append(...(pending ? saved.messages.slice(0, -1) : saved.messages).map((message) => bubble(message)));
    if (saved.files.length) column.prepend(h("p", { className: "quiet about" }, "Answers in this chat come from ", saved.files.flatMap(({ entry }, index) =>
      [index > 0 && ", ", h("button", { type: "button", className: "link", onclick: () => openReader(entry.id) }, entry.title)]), "."));
    if (["failed", "stopped"].includes(saved.messages.at(-1)?.state)) showRetry(saved.messages.at(-2)?.text, saved.notFound && saved.messages.at(-1).state === "failed");
    show(state.chat.title, model(), options(), scroll, compose);
    const match = message && column.querySelector(`[data-id="${Number(message)}"]`);
    if (match) { match.scrollIntoView({ block: "center" }); match.classList.add("match"); } else toEnd();
    if (pending) follow(id, new AbortController());
  } else {
    if (state.models.length && state.gone) problem.textContent = `${modelName(state.gone)}, the model you chose, is no longer available. Choose another one.`;
    else if (state.models.length && best === undefined) problem.replaceChildren("None of the models that are turned on worked when last used. "
      + (managesHome() ? "Turn on another one in Providers and models, or choose one to try again." : `Ask ${isChild() ? "a parent" : "an admin"} to turn on another one, or choose one to try again.`));
    problem.hidden = !problem.textContent;
    column.append(h("div", {}, h("h2", {}, state.models.length ? "What would you like to ask?" : "No models yet"),
      isChild() ? childNote() : h("p", { className: "quiet" }, state.models.length ? "Your chats are saved on the home Mac. Messages go to the provider of the model you choose."
        : managesHome() ? "Add a provider and turn on a model to start chatting." : "Ask an admin to turn on a model."),
      !state.models.length && managesHome() && h("button", { type: "button", className: "main", onclick: openAdmin }, "Add a provider"),
      state.models.length > 0 && best === undefined && !state.gone && managesHome() && h("button", { type: "button", onclick: openAdmin }, "Providers and models")));
    column.classList.add("empty");
    show("New chat", null, null, scroll, compose);
  }
  fit();
  update();
  if (matchMedia("(hover: hover)").matches) input.focus();
}

function bubble(message) {
  if (message.role === "user") return h("div", { className: "message user", "data-id": message.id }, message.text);
  const note = message.note && h("div", { className: "note" + (message.state === "failed" ? " bad" : "") }, message.note);
  const waiting = message.state === "pending" && h("span", { className: "waiting", role: "status" }, "Thinking…");
  const fromHome = message.state === "held" && h("div", { className: "note" }, "Home wrote this, not the AI.");
  const holder = h("div", { className: "message", "data-id": message.id }, message.text ? markdown(message.text) : [], waiting);
  if (message.citations && message.text) holder.append(...cite(holder, message));
  if (note) holder.append(note);
  if (fromHome) holder.append(fromHome);
  if (message.usage) holder.append(h("div", { className: "note used", title: "Tokens are the pieces of words that providers count and charge for." },
    `${message.usage.input.toLocaleString()} tokens read · ${message.usage.output.toLocaleString()} written`));
  if (message.text && !waiting) holder.append(copyButton("Copy reply", message.text));
  return holder;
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

/// Lets a new chat ask about chosen files and facts.
function filePicker(turn) {
  const panel = h("div", { className: "picker", hidden: true });
  const label = () => { button.textContent = "Ask files" + (state.asking.size ? ` (${state.asking.size})` : ""); };
  const button = h("button", { type: "button", className: "plain", "aria-expanded": "false", onclick: async () => {
    panel.hidden = !panel.hidden;
    button.setAttribute("aria-expanded", String(!panel.hidden));
    if (panel.hidden) return;
    if (!panel.childNodes.length) panel.append(h("p", { className: "quiet", role: "status" }, "Opening your files…"));
    try {
      const { files } = await api("GET", "/files");
      if (turn !== opening) return;
      state.asking = new Set([...state.asking].filter((id) => files.some(({ entry }) => entry.id === id)));
      label();
      panel.replaceChildren(files.length
        ? h("ul", { className: "models" }, files.map(({ entry, shared }) => h("li", {}, h("label", {},
          h("input", { type: "checkbox", checked: state.asking.has(entry.id), onchange: (event) => {
            if (event.target.checked) state.asking.add(entry.id); else state.asking.delete(entry.id);
            label();
          } }), h("span", {}, entry.title, h("small", {}, describe(entry) + (shared ? " · Shared" : "")))))))
        : h("p", { className: "quiet" }, "No files or facts yet."),
      h("div", { className: "row" }, h("p", { className: "quiet" }, "Matching passages go to the model’s provider with each question."),
        h("button", { type: "button", onclick: openFiles }, "Files and facts")));
    } catch (error) { panel.replaceChildren(h("p", { className: "bad", role: "alert" }, error.message)); }
  } });
  label();
  return { panel, button, chosen: () => state.asking.size ? [...state.asking] : undefined };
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
      const link = h("a", { href: URL.createObjectURL(await download(`/files/${id}/original`)), download: entry.kind === "fact" ? entry.title + ".txt" : entry.title });
      link.click();
      setTimeout(() => URL.revokeObjectURL(link.href), 60000);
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
const moment = (date, timeZone) => new Date(date).toLocaleString(undefined, { weekday: "short", day: "numeric", month: "short", hour: "numeric", minute: "2-digit", timeZone, timeZoneName: timeZone && timeZone !== zone() ? "short" : undefined });
// 1 January 2023 was a Sunday, which is day 1.
const weekdays = Array.from({ length: 7 }, (_, index) => new Date(2023, 0, 1 + index).toLocaleDateString(undefined, { weekday: "long" }));
const clockTime = ({ hour, minute }) => new Date(2023, 0, 1, hour, minute).toLocaleTimeString(undefined, { hour: "numeric", minute: "2-digit" });

function rhythm(timing) {
  const when = timing.frequency === "once" ? `Once, ${moment(timing.at, timing.zone)}` : timing.frequency === "daily" ? `Every day at ${clockTime(timing)}` : `Every ${weekdays[timing.weekday - 1]} at ${clockTime(timing)}`;
  return timing.zone === zone() ? when : `${when} (${timing.zone})`;
}

const openDigests = () => openPage("digests", "Digests", async () => {
  const turn = opening;
  let view = await api("GET", "/digests");
  const results = h("div", {}), schedules = h("div", {}), digests = h("div", {}), adding = h("div", {});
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
  const draw = () => {
    redraw(results, view.runs, () => [list(view.runs.map((run) => runRow(run, take)), "No results yet. They appear here after a digest runs.")]);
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
    if (asking || document.hidden || digests.querySelector("form") || main.contains(document.activeElement) && document.activeElement.classList.contains("danger")) return;
    asking = true;
    const before = changes, next = await api("GET", "/digests").catch(() => null);
    asking = false;
    if (next && before === changes && turn === opening && !digests.querySelector("form")) { view = next; draw(); }
  }, 5000);
  const part = (title, ...content) => h("section", { className: "section" }, h("h2", {}, title), ...content);
  return [h("p", { className: "quiet" }, "A digest picks out the open checklist items in your texts, or their first lines. It’s made on the home Mac and sends nothing to a provider. Only you see yours."),
    part("Results", results), part("Schedules", h("p", { className: "quiet" }, "Your browser can be closed. Home must be on. If the Mac was asleep, a run up to an hour late still happens, once."), schedules),
    part("Your digests", digests), part("New digest", adding)];
});

function rowProblem() { return h("p", { className: "bad", role: "alert", hidden: true }); }

function runRow(run, take) {
  const problem = rowProblem();
  const late = new Date(run.finished) - new Date(run.due) > 120000;
  return h("li", {}, h("div", { className: "head" },
    h("div", {}, h("strong", {}, run.name), h("small", {}, (run.scheduled ? "Scheduled for " : "Run by hand, ") + moment(run.due) + (late ? `, ran ${moment(run.finished)}` : ""))),
    sureButton("Remove", "Remove this result?", problem, async () => take(await api("DELETE", "/runs/" + run.id)), "Result removed.")), problem,
  run.problem ? h("p", { className: "bad" }, run.problem) : !run.lines.length ? h("p", { className: "quiet" }, "Nothing open. Every checklist item is done.")
    : h("ul", { className: "lines" }, run.lines.map((line) => h("li", {}, line.text === undefined ? h("span", { className: "quiet" }, "This text was removed or changed.")
      : [h("span", {}, line.text.trim()), " ", h("button", { type: "button", className: "link", onclick: () => openReader(line.source, line.ordinal ?? 0) }, `${line.title}, line ${line.line}`)]))));
}

const stateName = { active: "", paused: "Paused after moving to this Mac", stopped: "Stopped", done: "Done", missed: "The time passed while Home was off", failed: "Stopped, because a file was removed" };

function scheduleRow(schedule, take) {
  const problem = rowProblem();
  const set = (active) => (event) => run(event.currentTarget, problem, async () => take(await api("PATCH", "/schedules/" + schedule.id, { active })), active ? "Schedule started." : "Schedule stopped.");
  const again = ["paused", "stopped"].includes(schedule.state) || (schedule.state === "failed" && schedule.timing.frequency !== "once");
  return h("li", {}, h("div", { className: "head" },
    h("div", {}, h("strong", {}, schedule.name), h("small", {}, rhythm(schedule.timing) + ". " + (schedule.next ? "Next: " + moment(schedule.next, schedule.timing.zone) : stateName[schedule.state]))),
    h("div", { className: "row" }, schedule.state === "active" && h("button", { type: "button", onclick: set(false) }, "Stop"), again && h("button", { type: "button", onclick: set(true) }, "Start again"),
      sureButton("Remove", "Remove this schedule?", problem, async () => take(await api("DELETE", "/schedules/" + schedule.id)), "Schedule removed."))), problem);
}

function digestRow(digest, files, take) {
  const problem = rowProblem();
  const row = h("li", {}, h("div", { className: "head" },
    h("div", {}, h("strong", {}, digest.name), h("small", {}, [...digest.files.map(({ entry }) => entry.title), digest.missing > 0 && `${digest.missing} removed`].filter(Boolean).join(", "))),
    h("div", { className: "row" },
      ...digest.missing > 0 ? [] : [h("button", { type: "button", onclick: (event) => run(event.currentTarget, problem, async () => take(await api("POST", `/digests/${digest.id}/run`, {})), "Done. The result is at the top.") }, "Run now"),
        h("button", { type: "button", onclick: () => { if (!row.querySelector("form")) row.append(scheduleForm(digest, take)); } }, "Schedule"),
        h("button", { type: "button", onclick: () => { state.asking = new Set(digest.files.map(({ entry }) => entry.id)); openChat(null); } }, "Ask")],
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
  return [h("p", { className: "quiet" }, "Ask about these in a new chat with “Ask files”. Your own files are for you alone. Everyone here can read and ask about shared ones"
      + (view.canShare ? ", which admins look after." : ". Admins look after them.")),
    search.form, uploadSection(view.canShare, take),
    h("section", { className: "section" }, h("h2", {}, "Yours"), own), h("section", { className: "section" }, h("h2", {}, "Shared with everyone"), shared),
    factSection(view.canShare, take)];
});

function fileRow({ entry }, canChange, take) {
  const problem = h("p", { className: "bad", role: "alert", hidden: true });
  const row = h("li", {}, h("div", { className: "head" },
    h("div", {}, h("button", { type: "button", className: "link", onclick: () => openReader(entry.id) }, entry.title),
      h("small", {}, describe(entry) + (entry.unreadPages ? ` · ${count(entry.unreadPages, "page")} without readable text` : ""))),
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

const shareChoice = (canShare) => canShare && h("label", { className: "check" }, h("input", { type: "checkbox", name: "shared" }), "Share with everyone here");

function factSection(canShare, take) {
  return h("section", { className: "section" }, h("h2", {}, "Add a fact"),
    h("p", { className: "quiet" }, "Something short that you’ve checked, such as an appliance’s model number. A correction is used from the next question on."),
    factForm({ title: "", text: "" }, "Save fact", (form) => api("POST", "/facts", form), take, shareChoice(canShare)));
}

function uploadSection(canShare, take) {
  const results = h("ul", { className: "results" });
  const share = shareChoice(canShare);
  const input = h("input", { type: "file", multiple: true, accept: ".pdf,.txt,.md,.markdown,.csv,.tsv,.json,.jsonl,.xml,.yaml,.yml,.toml,.log,text/*,application/pdf", onchange: async () => {
    const files = [...input.files], shared = Boolean(share && share.querySelector("input").checked);
    input.disabled = true;
    results.replaceChildren();
    const same = session.same();
    // One at a time, so a bad file never holds up the others.
    for (const file of files) {
      const line = h("li", {}, `Adding ${file.name}…`);
      results.append(line);
      try {
        same(); // The files that are left must not go to whoever signs in next.
        if (file.size > 50 * 1048576) throw new Error("This file is over the 50 MB limit.");
        const response = await fetch("/api/files" + (shared ? "?shared=true" : ""), { method: "POST", body: file,
          headers: { ...session.headers(), "Content-Type": "application/octet-stream", "X-File-Name": encodeURIComponent(file.name) } })
          .catch(() => { throw new Error("The home server isn’t answering."); });
        const next = await response.json().catch(() => null);
        same();
        if (!response.ok) throw new Error(next?.error ?? "This file couldn’t be added.");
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

function searchSection() {
  const problem = h("p", { className: "bad", role: "alert", hidden: true });
  const results = h("div", { role: "status" });
  const button = h("button", { type: "submit", "data-busy": "Searching…" }, "Search");
  const input = h("input", { type: "search", name: "text", required: true, maxLength: 500, "aria-label": "Search files and facts", placeholder: "Search files and facts" });
  const chosen = new Set();
  const summary = h("summary", {}), choices = h("ul", { className: "models" });
  const ask = h("button", { type: "button", onclick: () => { state.asking = new Set(chosen); openChat(null); } }, "Ask about these");
  const label = () => {
    summary.textContent = chosen.size ? `Only in ${count(chosen.size, "chosen file")}` : "Choose which to search or ask about";
    ask.hidden = !chosen.size;
  };
  const scope = h("details", {}, summary, choices, ask);
  const offer = (files) => {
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
      const found = await api("POST", "/files/search", { text: input.value, files: chosen.size ? [...chosen] : undefined });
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
  const label = button.textContent;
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
  }
  button.textContent = label;
  button.disabled = false;
  // A disabled button loses the keyboard's place. It returns there, or to the top if the button is gone.
  if (document.activeElement === document.body) (button.isConnected && !button.closest("[hidden]") ? button : main?.querySelector("h1"))?.focus({ preventScroll: true });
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
  const more = h("button", { type: "button", className: "plain", onclick: () => { all = true; draw(); } });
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
  const keyForm = h("form", { className: "panel", hidden: true, onsubmit: (event) => {
    event.preventDefault();
    run(saveKey, problem, async () => {
      const next = await api("PATCH", path, { key: keyInput.lastChild.value });
      results.clear();
      await take(next);
      keyForm.reset();
      keyForm.hidden = true;
      drawKey();
    }, "Key replaced. Models need testing again.");
  } }, keyInput, h("p", { className: "quiet" }, "What was known about each model is cleared, because another key may not have the same access."),
  h("div", { className: "row" }, saveKey, h("button", { type: "button", onclick: () => { keyForm.reset(); keyForm.hidden = true; } }, "Cancel")));
  const remove = sureButton("Remove", "Remove it and its key?", problem, async () => { await api("DELETE", path); await changed(null); }, "Provider removed.");
  draw();
  drawKey();
  return h("section", { className: "section" },
    h("div", { className: "head" }, h("h2", {}, provider.name), h("div", { className: "row" }, refresh,
      h("button", { type: "button", onclick: () => { keyForm.hidden = false; keyInput.lastChild.focus(); } }, "Replace key"), remove)),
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
  h("p", { className: "quiet" }, "Sent to the provider with each message, along with the date and time. Don’t put anything private here."),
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
  } catch (error) { content = trouble(error, reopen); }
  arrived();
  if (turn !== opening || !state.account) return;
  drawList(id);
  show(title, null, null, h("div", { className: "scroll" }, h("div", { className: "column" }, content)));
  // Says which page this is, and lets the keyboard go on from its top.
  main.querySelector("h1").focus();
}

const roleNames = { owner: "Owner", admin: "Admin", member: "Member", child: "Child" };

const openPeople = () => openPage("people", "People", async () => {
  const mine = opening;
  let view;
  [view] = await Promise.all([api("GET", "/admin/people"), lookAfterChildren()]);
  const list = h("div", {});
  let news, fresh = null;
  const draw = () => { news = state.children; list.replaceChildren(...view.people.map((entry) => personSection(entry, view, take, fresh))); };
  /// `rules` are those of a child who was just invited.
  const take = (next, rules = null) => { view = next; fresh = rules; draw(); };
  draw();
  refreshPage = async (turn) => {
    // Never under someone's hands: a new link is shown only once, and a question may be waiting for its answer.
    const busy = () => mine !== turn || turn !== opening || view.linkFor || list.querySelector("[data-asking], :disabled");
    if (busy()) return;
    const before = view, next = await api("GET", "/admin/people");
    if (!busy() && view === before && JSON.stringify([next, state.children]) !== JSON.stringify([view, news])) take(next);
  };
  return [h("p", { className: "quiet" }, "Members can chat. Admins can also manage providers, models and members. The owner manages everyone. "
    + (view.canInviteChildren ? "The owner and admins are the parents of a child’s account and set its rules." : "No page here shows another person’s chats.")),
    list, inviteSection(view, take),
    view.canInviteChildren && h("section", { className: "section" }, h("h2", {}, "How Home talks with children"),
      h("p", {}, "Home’s replies to a child, the notes to you, the topics and the rules for each age are one text, for every child in this home."),
      h("div", { className: "row" }, h("button", { type: "button", onclick: openGuide }, "Read or change the text")))];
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
  return h("section", { className: "section" },
    h("div", { className: "head" }, h("h2", {}, person.name + (isYou ? " (you)" : "")), h("span", { className: "quiet" }, roleNames[person.role])),
    status && h("p", { className: "quiet" }, status), problem,
    view.linkFor === person.id && linkPanel(view.link, person),
    fresh?.id === person.id && childSetUp(person.name, fresh, async (values) => { await api("PATCH", path + "/rules", values); take(view); }),
    person.role === "child" && canManage && childNewsLines(person.id).map((line) => h("p", {}, line)),
    canManage && h("div", { className: "row" },
      person.role === "child" && h("button", { type: "button", className: "main", onclick: () => openChild(person) }, "Rules and questions"),
      person.status === "off" && button("Turn on access", change("PATCH", "", { access: true }), `${person.name} can sign in again.`),
      person.status === "invited" && button("New invitation link", change("POST", "/link", {})),
      person.status === "active" && button("Link for a new password", change("POST", "/link", {})),
      canChangeRole && person.role === "child" && person.status !== "off" && sureButton("Make member", "End all rules?", problem, change("PATCH", "", { role: "member" }), `${person.name} is now a member, without a child’s rules.`),
      canChangeRole && person.role === "member" && view.canInviteChildren && person.status !== "off" && sureButton("Make child account", "Close files, projects and schedules?", problem, change("PATCH", "", { role: "child" }), `${person.name} now has a child’s account. Choose a model in its rules.`),
      canChangeRole && person.role !== "child" && person.status !== "off" && button(other === "admin" ? "Make admin" : "Make member", change("PATCH", "", { role: other }), `${person.name} is now ${other === "admin" ? "an admin" : "a member"}.`),
      person.status === "active" && sureButton("Turn off access", "Sign out and turn off?", problem, change("PATCH", "", { access: false }), `${person.name} is signed out and can’t sign in.`),
      person.status === "invited" && sureButton("Cancel invitation", "Cancel it for good?", problem, change("DELETE", ""), "Invitation cancelled.")));
}

function linkPanel(code, person) {
  const link = h("input", { readOnly: true, value: `${location.origin}/#join=${code}`, onfocus: () => link.select() });
  const copy = h("button", { type: "button", className: "main", onclick: async () => {
    try { await navigator.clipboard.writeText(link.value); copy.textContent = "Copied"; } catch { link.focus(); copy.textContent = "Press ⌘C to copy"; }
  } }, "Copy link");
  const here = ["127.0.0.1", "localhost"].includes(location.hostname);
  return h("div", { className: "panel" }, h("label", {}, (person.status === "invited" ? "Invitation for " : "New password link for ") + person.name, link),
    h("div", { className: "row" }, copy),
    h("p", { className: "quiet" }, `It works once, for 3 days, and is shown only now. Anyone who has it can sign in as ${person.name}, so share it privately.`
      + (here ? " Other devices can’t connect yet, so open it in a browser on this Mac." : "")));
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
  if (!managesHome()) return;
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
    if (busy()) return;
    const before = [view, questions], next = await Promise.all([api("GET", path + "/rules"), api("GET", path + "/questions")]);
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

/// Draws what is at `path`, and again when it has changed, unless the keyboard is in it.
async function followPage(path, draw, place) {
  const mine = opening;
  let shown = await api("GET", path);
  draw(shown);
  refreshPage = async (turn) => {
    const next = await api("GET", path);
    if (mine !== turn || turn !== opening || place.contains(document.activeElement) || JSON.stringify(next) === JSON.stringify(shown)) return;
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

const openUsage = () => openPage("usage", "Usage and activity", async () => {
  let [view, events] = await Promise.all([api("GET", "/admin/usage"), api("GET", "/admin/activity")]);
  const people = h("div", {});
  const draw = () => people.replaceChildren(...view.people.map((person) => usageSection(person, (next) => { view = next; draw(); })));
  draw();
  return [h("p", { className: "quiet" }, `Since ${new Date(view.month).toLocaleDateString(undefined, { day: "numeric", month: "long" })}. Providers charge by the token, and 1,000 tokens are about 750 English words. This page shows amounts, never messages.`),
    people, h("section", { className: "section" }, h("h2", {}, "Activity"),
      h("ul", { className: "events" }, events.map((event) => h("li", {}, h("span", {}, sentence(event)),
        h("time", { className: "quiet", dateTime: event.at }, new Date(event.at).toLocaleString(undefined, { dateStyle: "medium", timeStyle: "short" }))))))];
});

function usageSection(person, take) {
  const problem = h("p", { className: "bad", role: "alert", hidden: true });
  const input = h("input", { type: "number", min: 0, step: "any", inputMode: "decimal", value: person.limit === undefined ? "" : person.limit / 1000, placeholder: "No limit" });
  const save = h("button", { type: "submit" }, "Save limit");
  const form = h("form", { className: "limit", onsubmit: (event) => {
    event.preventDefault();
    run(save, problem, async () => take(await api("PUT", `/admin/people/${person.id}/limit`,
      { tokens: input.value === "" ? null : Math.round(Number(input.value) * 1000) })), "Limit saved.");
  } }, h("label", {}, "Monthly limit, in thousands of tokens", input), save);
  return h("section", { className: "section" }, h("h2", {}, person.name), meter(person).filter(Boolean),
    person.models.length > 0 && h("details", {}, h("summary", {}, "By model"), h("ul", {}, person.models.map((entry) =>
      h("li", {}, `${friendly(entry.model)} · ${entry.provider}: ${amount(entry.usage.input + entry.usage.output)} in ${messages(entry.usage.messages)}`)))),
    problem, person.canLimit && form);
}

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
  const backup = await api("GET", "/backup");
  const problem = h("p", { className: "bad", role: "alert", hidden: true });
  const last = h("p", { className: "quiet", role: "status" });
  const drawLast = (date) => { last.textContent = date ? "Last downloaded " + new Date(date).toLocaleString(undefined, { dateStyle: "long", timeStyle: "short" }) + "." : "No backup has been downloaded yet."; };
  drawLast(backup.last);
  const save = h("button", { type: "button", className: "main", disabled: !backup.hasCode, "data-busy": "Preparing…", onclick: () => run(save, problem, async () => {
    const file = await download("/backup", { method: "POST", headers: { "Content-Type": "application/json" }, body: "{}" });
    const link = h("a", { href: URL.createObjectURL(file), download: `localGPT Home ${new Date().toLocaleDateString("sv")}.localgpthome` });
    link.click();
    setTimeout(() => URL.revokeObjectURL(link.href), 60000);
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
      problem, h("div", { className: "row" }, save), last)];
});

const openYou = () => openPage("you", "Your account", async () => {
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
  return [h("section", { className: "section" }, h("h2", {}, state.account.name), h("p", { className: "quiet" }, roleNames[state.account.role]), form),
    h("section", { className: "section" }, h("h2", {}, "This month"), meter(await api("GET", "/usage")).filter(Boolean),
      h("p", { className: "quiet" }, isChild() ? ["Your parents can read your chats, and see how much you use and when you sign in. ", h("button", { type: "button", className: "link", onclick: openRules }, "More about that")]
        : "Admins can see how much you use and when you sign in. They have no page that shows what you write.")),
    h("section", { className: "section" }, trouble, h("div", { className: "row" }, others, ended)),
    state.account.role === "owner" && recoverySection((await api("GET", "/recovery")).exists),
    state.account.role === "admin" && takeOverSection()].filter(Boolean);
});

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
addEventListener("focus", lookAgain);
document.addEventListener("visibilitychange", lookAgain);

// Another tab signed in or out.
// A link pasted into an open tab changes only the part after "#".
addEventListener("hashchange", () => { if (linkCode()) location.reload(); });
addEventListener("storage", (event) => { if (event.key === "session" || event.key === null) location.reload(); });

if (localStorage.getItem("signingOut") !== null) await finishLeaving();
else try {
  const { needsSetup, account } = await api("GET", "/state");
  if (account) state.account = account; else session.end();
  if (needsSetup) setUp(new URLSearchParams(location.hash.slice(1)).get("setup"));
  else if (linkCode()) await join(linkCode());
  else {
    if (location.hash) history.replaceState(null, "", "/");
    if (account) await openHome(); else signIn();
  }
} catch (error) {
  root.replaceChildren(h("div", { className: "gate", role: "main" }, h("div", {}, h("h1", {}, "Can’t open localGPT Home"), trouble(error, () => location.reload()))));
}
