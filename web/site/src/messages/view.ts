// Messages on the website (mockup: claude.ai/artifact/TQMroVuDCR6uJZ79GvZ6Bu). Everything is built with
// textContent through h(); message text is never parsed as markup. The SDK loads only when this opens.
import { copyText } from "../clipboard";
import { h, svg } from "../dom";
import type { Ctx } from "../reader/view";
import type { Engine, ChatSummary, KeysState } from "./engine";
import { handle as handleOf, ownerOf, type Group, type Doc } from "../groups/rules";
import { databasePanel } from "../groups/database-view";
import { accessLabel, docRoomState, docTitle, listedDoc, ownAccess, ownRequests, sendAccessRequest, readDatabase, readList, readerDoc, VOID_MESSAGE, type Access, type ReadDatabase, type ReadList, type ReaderDoc } from "../groups/docs";
import { blobUrl, revoke, revokeAll, preparePhoto, prepareVideo, prepareGroupPhoto } from "./media";
import { cancelConnecting } from "./session";
import { searchMessages } from "../groups/channel";
import { qrElement } from "../qr";
import { askCardLink } from "../groups/ask";
import {
  DISAPPEARING, GroupLabels, LockedMessage, QUICK_REACTIONS, SHARE_READ_KEY, cleanGroupName, disappearingExplanation, disappearingLabel,
  displayName, dueMessages, parseGroupMembers, visibleMessages, type ChatMessage,
} from "./rules";

type MessagesCtx = Ctx & { ownComputer?: boolean };
let engine: Engine | null = null;
let connecting: Promise<Engine> | null = null;
let run = 0;
let unsubscribe: (() => void) | null = null;
let clock: ReturnType<typeof setInterval> | null = null;
let leaveChat: (() => void) | null = null;

/** Leaves the screen; the connection stays up while this browser is unlocked. */
export function stopMessages(): void {
  run++;
  leaveChat?.(); leaveChat = null;
  unsubscribe?.(); unsubscribe = null;
  if (clock) clearInterval(clock);
  clock = null;
  if (groupTimer) clearInterval(groupTimer);
  groupTimer = null;
  revokeAll();
  thumbs.clear(); groupPhotos.clear();
}
/** Locking or signing out: ends the connection too. Chats leave memory with it. */
export async function endMessages(): Promise<void> {
  stopMessages();
  cancelConnecting();
  const e = engine;
  engine = null; connecting = null;
  await e?.stop();
}

// ---- small pieces ----

const ICONS = {
  shield: ["M12 3 4 6v6c0 4.5 3.4 8.3 8 9 4.6-.7 8-4.5 8-9V6z", "m9 12 2 2 4-4"],
  pen: ["M4 20h4L19 9l-4-4L4 16z"], plus: ["M12 5v14M5 12h14"], send: ["M22 2 11 13M22 2l-7 20-4-9-9-4z"],
  lock: ["M5 11h14v10H5z", "M8 11V7a4 4 0 0 1 8 0v4"], more: ["M5 12h.01M12 12h.01M19 12h.01"], phone: ["M7 2h10v20H7z", "M11 18h2"],
  back: ["M15 18l-6-6 6-6"], check: ["m5 12 5 5 9-10"], play: ["M8 5v14l11-7z"],
  pin: ["M8 3h8l-1 8 4 4H5l4-4zM12 15v7"], thread: ["M3 4h18v13H9l-6 4zM8 9h8M8 13h5"], search: ["M17 10a7 7 0 1 1-14 0 7 7 0 1 1 14 0M15 15l6 6"],
};
const icon = (paths: string[], size = 18) =>
  svg("svg", { width: String(size), height: String(size), viewBox: "0 0 24 24", fill: "none", stroke: "currentColor", "stroke-width": "2.2", "stroke-linecap": "round", "stroke-linejoin": "round", "aria-hidden": "true" }, ...paths.map((d) => svg("path", { d })));
const status = (text: string) => h("p", { class: "status", role: "status", "aria-live": "polite" }, text);
const when = (ms: number | null): string => {
  if (!ms) return "";
  const d = new Date(ms), now = new Date();
  const mins = Math.round((now.getTime() - ms) / 60000);
  if (mins < 1) return "now";
  if (mins < 60) return `${mins} min`;
  if (d.toDateString() === now.toDateString()) return d.toLocaleTimeString(undefined, { hour: "numeric", minute: "2-digit" });
  const y = new Date(now); y.setDate(now.getDate() - 1);
  if (d.toDateString() === y.toDateString()) return "Yest.";
  return d.toLocaleDateString(undefined, { month: "short", day: "numeric" });
};
const errorText = (e: unknown): string => (e instanceof Error && e.message ? e.message : "Something went wrong. Try again.");
const avatar = (name: string, cls = "avatar") => h("span", { class: cls, "aria-hidden": "true" }, (name.replace(/^@/, "")[0] ?? "?").toUpperCase());

function store(key: string, value?: string): string | null {
  try { if (value === undefined) return localStorage.getItem(key); localStorage.setItem(key, value); } catch { /* storage can be blocked */ }
  return null;
}
const shareRead = (): boolean => store(SHARE_READ_KEY) !== "false";
const viewedKey = (room: string) => `totality.messages.viewedUpTo.${room}`;

function dialog(title: string, ...body: (Node | null)[]): HTMLDialogElement {
  const d = h("dialog", { class: "msg-dialog", "aria-label": title });
  d.append(h("h2", {}, title), ...body.filter((n): n is Node => !!n));
  d.addEventListener("close", () => d.remove());
  document.body.append(d);
  d.showModal();
  return d;
}
function confirmDialog(title: string, text: string, action: string, danger = true): Promise<boolean> {
  return new Promise((resolve) => {
    let answered = false;
    const yes = h("button", { type: "button", class: danger ? "danger" : "", onclick: () => { answered = true; resolve(true); d.close(); } }, action);
    const no = h("button", { type: "button", class: "quiet", onclick: () => d.close() }, "Cancel");
    const d = dialog(title, h("p", { class: "lede small" }, text), h("div", { class: "row end" }, no, yes));
    d.addEventListener("close", () => { if (!answered) resolve(false); });
  });
}

// ---- entry ----

export async function showMessages(into: HTMLElement, ctx: MessagesCtx, chatId: string | null): Promise<void> {
  stopMessages();
  const mine = run;
  const head = h("div", { class: "page-head msg-head" }, h("h1", {}, "Messages"));
  const body = h("div", { class: "msg-body" });
  into.replaceChildren(head, body);

  // Shared computers don't get Messages (owner, 2026-11-18): nothing is left signed in after you walk away.
  if (ctx.ownComputer === false) { body.replaceChildren(sharedScreen()); return; }

  const e = await openEngine(body, ctx, "Messages", () => void showMessages(into, ctx, chatId), mine);
  if (!e) return;
  head.append(
    h("a", { class: "chip-link", href: "#/messages", onclick: (ev: Event) => { ev.preventDefault(); verifiedInfo(); } }, icon(ICONS.shield, 16), "This browser is verified"),
    h("button", { type: "button", class: "quiet icon-btn", "aria-label": "More", onclick: () => moreMenu(e) }, icon(ICONS.more)),
    h("button", { type: "button", onclick: () => newChat(e) }, icon(ICONS.pen, 16), "New chat"));
  mainScreen(body, e, chatId, mine);
}

/** Connects (once per unlock) and settles the keys, drawing setup and problems into body. Null if it can't. */
async function openEngine(body: HTMLElement, ctx: MessagesCtx, what: "Messages" | "Groups", retry: () => void, mine: number): Promise<Engine | null> {
  body.replaceChildren(status(`Opening ${what}…`));
  try {
    if (!engine) {
      connecting ??= import("./engine").then(({ Engine: E }) => E.connect(ctx.token, ctx.userId));
      engine = await connecting;
    }
  } catch (e) {
    connecting = null;
    if (mine !== run) return null;
    const kind = (e as { kind?: string }).kind;
    body.replaceChildren(h("section", { class: "panel msg-card setup" }, h("h2", {}, `${what} couldn't open`),
      h("p", { class: "lede small" }, kind === "offline" ? "Couldn't reach Totality. Check your connection." : errorText(e)),
      h("button", { type: "button", onclick: retry }, "Try again")));
    return null;
  }
  if (mine !== run) return null;
  const e = engine;
  if (e.keys.kind !== "ready") {
    const setup = setupScreen();
    body.replaceChildren(setup.node);
    const result = await e.settleKeys((s) => { if (mine === run) setup.update(s); });
    if (mine !== run) return null;
    if (result.kind === "noBackup" || result.kind === "doesntOpen" || result.kind === "failed") {
      body.replaceChildren(problemScreen(result, retry));
      return null;
    }
    if (result.kind === "ready" && result.restoredJustNow) {
      await new Promise<void>((done) => setup.finish(done));
      if (mine !== run) return null;
    }
  }
  return e;
}

// ---- setup and problems ----

function setupScreen(): { node: HTMLElement; update: (s: KeysState) => void; finish: (done: () => void) => void } {
  const step = (title: string, sub: string) => {
    const mark = h("span", { class: "step-mark" });
    const text = h("span", { class: "step-sub" }, sub);
    const li = h("li", { class: "setup-step" }, mark, h("span", { class: "grow" }, h("b", {}, title), text));
    return { li, mark, text };
  };
  const a = step("Signed in to Messages", "On this browser as “Totality web”");
  const b = step("Verifying with your account's keys", "So your iPhone and the people you talk to see it as yours");
  const c = step("Restoring your message history", "Waiting");
  const bar = h("progress", { class: "restore-bar", max: "1", value: "0" });
  c.li.querySelector(".grow")!.append(bar);
  const done = (s: ReturnType<typeof step>) => { s.li.classList.add("done"); s.mark.replaceChildren(icon(ICONS.check, 16)); };
  done(a);
  const open = h("button", { type: "button", disabled: true }, "Open Messages");
  const node = h("section", { class: "panel msg-card setup" },
    h("span", { class: "badge" }, icon(ICONS.shield, 30)),
    h("h2", {}, "Setting up Messages on this browser"),
    h("p", { class: "lede small" }, "This happens once. Your iPhone already trusted this browser when you paired it, so there's nothing to type."),
    h("ol", { class: "setup-steps", "aria-label": "Progress" }, a.li, b.li, c.li),
    h("p", { class: "sub" }, "New messages already work. Older ones open as their keys arrive. You'll find this browser in Devices on your iPhone, where you can remove it."),
    open);
  return {
    node,
    update: (s) => {
      if (s.kind === "restoring" || s.kind === "ready") done(b);
      if (s.kind === "restoring") {
        c.li.classList.add("on");
        c.text.textContent = s.total ? `${s.done.toLocaleString()} of ${s.total.toLocaleString()} chat keys` : "Starting";
        bar.setAttribute("max", String(Math.max(1, s.total))); bar.setAttribute("value", String(s.done));
      }
      if (s.kind === "ready") { done(c); c.text.textContent = "Done"; bar.remove(); }
    },
    finish: (go) => { open.disabled = false; open.onclick = () => go(); open.focus(); },
  };
}

function problemScreen(s: KeysState, retry: () => void): HTMLElement {
  if (s.kind === "noBackup") {
    return h("section", { class: "panel msg-card setup" }, h("span", { class: "badge" }, icon(ICONS.phone, 30)),
      h("h2", {}, "Open Messages on your iPhone once"),
      h("p", { class: "lede small" }, "Your message history isn't backed up with your recovery key yet, so this browser can't verify itself or show your chats. Open Messages on your iPhone and it sets this up on its own."),
      h("p", { class: "sub" }, "This browser never makes new message keys for your account. That would lock your iPhone out of your chats."),
      h("button", { type: "button", onclick: retry }, "Check again"));
  }
  const text = s.kind === "doesntOpen"
    ? "Your history backup didn't open with your recovery key. Messages on this browser needs it, so it stays off here for now. Your iPhone keeps working."
    : s.kind === "failed" ? s.message : "Something went wrong.";
  return h("section", { class: "panel msg-card setup" }, h("h2", {}, "Messages can't start here yet"), h("p", { class: "lede small" }, text),
    h("button", { type: "button", onclick: retry }, "Check again"));
}

function sharedScreen(): HTMLElement {
  return h("section", { class: "panel msg-card setup" }, h("span", { class: "badge" }, icon(ICONS.lock, 30)),
    h("h2", {}, "Messages stays on your own devices"),
    h("p", { class: "lede small" }, "On a shared computer, Messages is off. Signing in to chats here would leave this computer listed as one of your devices after you walk away."),
    h("p", { class: "lede small" }, "Reader, Mail, Calendar, Tasks and Photos still work here."),
    h("a", { class: "button-link quiet", href: "#/home" }, "Back to Home"),
    h("p", { class: "sub" }, "If this is your computer, sign out and pair again as “My computer”."));
}

function verifiedInfo(): void {
  const d = dialog("This browser is verified",
    h("p", { class: "lede small" }, "It's signed with your account's own keys, the same way your iPhone is, so your contacts see it as yours. Messages are end-to-end encrypted here too."),
    h("p", { class: "sub" }, "To remove it, open Devices on your iPhone, or sign out here. Signing out deletes this browser's message keys."));
  d.append(h("div", { class: "row end" }, h("button", { type: "button", onclick: () => d.close() }, "Done")));
}

// ---- the list and the chat ----

const thumbs = new Map<string, string>(); // message id → blob URL, "" while loading, FAILED when it can't load
const FAILED = "failed";
const groupPhotos = new Map<string, string>(); // mxc → blob URL

function mainScreen(body: HTMLElement, e: Engine, startChat: string | null, mine: number): void {
  const list = h("section", { class: "panel msg-list", "aria-label": "Chats" });
  const chatPane = h("section", { class: "panel msg-chat" });
  const offline = h("p", { class: "status msg-offline", role: "status" });
  body.replaceChildren(offline, h("div", { class: "msg-split" }, list, chatPane));
  let current: string | null = startChat && e.room(startChat) ? startChat : null;
  let chat: ReturnType<typeof chatView> | null = null;

  const open = (id: string | null) => {
    leaveChat?.(); leaveChat = null; chat = null;
    current = id;
    history.replaceState(null, "", id ? `#/messages/${encodeURIComponent(id)}` : "#/messages");
    body.classList.toggle("in-chat", !!id);
    if (!id) { chatPane.replaceChildren(h("p", { class: "status" }, e.chats().some((c) => !c.isRequest) ? "Pick a chat." : "No chats yet. Start one with New chat.")); }
    else { chat = chatView(chatPane, e, id, () => open(null)); leaveChat = chat.leave; }
    draw();
  };

  const row = (c: ChatSummary) => {
    const photo = c.photo ? groupPhotos.get(c.photo) : undefined;
    if (c.photo && photo === undefined) {
      groupPhotos.set(c.photo, "");
      void e.groupPhoto(c.photo).then((b) => { if (mine === run && c.photo) { groupPhotos.set(c.photo, blobUrl(b, "image/jpeg")); draw(); } }).catch(() => {});
    }
    const pic = photo ? h("img", { class: "avatar", src: photo, alt: "" }) : avatar(c.title);
    const sub = c.lastMessage ?? (c.isGroup ? "New group" : "New chat");
    return h("button", { type: "button", class: "chat-row" + (c.id === current ? " on" : "") + (c.unread ? " unread" : ""), onclick: () => open(c.id), ...(c.id === current ? { "aria-current": "true" } : {}) },
      pic, h("span", { class: "grow" }, h("span", { class: "chat-title" }, c.title), h("span", { class: "chat-sub" }, c.unread ? `${c.unread} new message${c.unread === 1 ? "" : "s"}` : sub)),
      h("span", { class: "chat-time" }, when(c.lastActivity)));
  };
  const request = (c: ChatSummary) => {
    const busy = (b: HTMLButtonElement, work: () => Promise<void>, after?: () => void) => async () => {
      b.disabled = true;
      try { await work(); after?.(); } catch (err) { b.disabled = false; note.textContent = errorText(err); }
    };
    const note = h("span", { class: "chat-sub", role: "status" }, c.isGroup ? "Invited you to a group" : "Wants to chat");
    const accept = h("button", { type: "button", class: "small-btn" }, "Accept");
    const decline = h("button", { type: "button", class: "quiet small-btn" }, "Decline");
    const block = h("button", { type: "button", class: "quiet small-btn" }, "Block");
    accept.onclick = busy(accept, () => e.accept(c.id), () => open(c.id));
    decline.onclick = busy(decline, () => e.decline(c.id));
    block.onclick = async () => { if (await confirmDialog(`Block ${c.from ? displayName(c.from) : "them"}?`, "They won't be able to message you, and this request goes away. You can unblock people later.", "Block")) await busy(block, () => e.blockRequest(c.id))(); };
    return h("div", { class: "request" }, h("div", { class: "chat-row static" }, avatar(c.title), h("span", { class: "grow" }, h("span", { class: "chat-title" }, c.title), note)),
      h("div", { class: "row" }, accept, decline, block));
  };

  const draw = () => {
    if (mine !== run) return;
    offline.textContent = e.online ? "" : "You're offline. Messages will send when you're back.";
    if (e.keys.kind === "failed") { body.replaceChildren(problemScreen(e.keys, () => location.reload())); return; }
    const all = e.chats();
    const requests = all.filter((c) => c.isRequest), chats = all.filter((c) => !c.isRequest);
    list.replaceChildren(
      ...(requests.length ? [h("div", { class: "panel-title" }, "Requests"), ...requests.map(request), h("div", { class: "panel-title" }, "Chats")] : []),
      ...(chats.length ? chats.map(row) : [h("p", { class: "status" }, "No chats yet.")]));
    if (current && !e.room(current)) { open(null); return; }
    chat?.draw();
  };
  unsubscribe = e.subscribe(draw);
  clock = setInterval(draw, 30_000);
  open(current);
}

interface ChatOptions { title: string; backLabel: string }
function chatView(pane: HTMLElement, e: Engine, roomId: string, back: () => void, channel?: ChatOptions): { draw: () => void; leave: () => void } {
  let replyingTo: ChatMessage | null = null;
  let selected: string | null = null;
  let lastCount = 0;
  let typingSent = 0;
  const removing = new Set<string>();
  const viewed = Number(store(viewedKey(roomId)) ?? "") || null;
  let newest = 0;

  const title = h("div", { class: "chat-head-title" });
  const pinsLabel = h("span", {}, "Pins");
  let pins: { id: string; by: string }[] | null = null;
  let pinsFailed = false;
  let pinTimer: ReturnType<typeof setInterval> | null = null;
  let pinLoad = 0;
  let left = false;
  const sub = h("div", { class: "chat-head-sub" });
  const head = h("div", { class: "chat-head" },
    h("button", { type: "button", class: "quiet icon-btn back-btn", "aria-label": channel?.backLabel ?? "Back to chats", onclick: back }, icon(ICONS.back)),
    h("span", { class: "grow" }, title, sub),
    ...(channel ? [
      h("button", { type: "button", class: "quiet small-btn", onclick: () => browse("pins") }, icon(ICONS.pin, 14), pinsLabel),
      h("button", { type: "button", class: "quiet small-btn", onclick: () => browse("threads") }, icon(ICONS.thread, 14), "Threads"),
      h("button", { type: "button", class: "quiet icon-btn", "aria-label": "Search this channel", onclick: () => search() }, icon(ICONS.search)),
    ] : [h("button", { type: "button", class: "quiet icon-btn", "aria-label": "Chat settings", onclick: () => settings(e, roomId) }, icon(ICONS.more))]));
  const pinBanner = h("div", { class: "pin-banner" });
  const earlier = h("button", { type: "button", class: "quiet small-btn earlier" }, "Load earlier messages");
  earlier.onclick = async () => { earlier.disabled = true; await e.loadEarlier(roomId); earlier.disabled = false; };
  const stream = h("div", { class: "msg-stream", role: "log", "aria-live": "polite" });
  const scroller = h("div", { class: "msg-scroll" }, earlier, stream);
  const typing = h("p", { class: "typing", "aria-live": "polite" });
  const notice = h("p", { class: "status", role: "status" });
  const replyBar = h("div", { class: "reply-bar" });
  const field = h("input", { type: "text", class: "composer-field", autocomplete: "off", "aria-label": "Message", ...(channel ? { placeholder: `Message ${channel.title}` } : {}) });
  const picker = h("input", { type: "file", accept: "image/jpeg,image/png,image/gif,image/webp,image/heic,video/mp4", class: "hidden-file", tabindex: "-1", "aria-hidden": "true" });
  const attach = h("button", { type: "button", class: "quiet icon-btn", "aria-label": "Add a photo or video", onclick: () => picker.click() }, icon(ICONS.plus));
  const sendBtn = h("button", { type: "submit", class: "icon-btn", "aria-label": "Send" }, icon(ICONS.send));
  const form = h("form", { class: "composer" }, attach, field, sendBtn, picker);
  pane.replaceChildren(head, pinBanner, notice, scroller, typing, replyBar, form);

  const share = shareRead();
  const markRead = () => { if (document.visibilityState === "visible") void e.markRead(roomId, share); };

  field.addEventListener("input", () => {
    if (!share) return;
    const now = Date.now();
    if (field.value && now - typingSent > 3000) { typingSent = now; void e.setTyping(roomId, true); }
    if (!field.value && typingSent) { typingSent = 0; void e.setTyping(roomId, false); }
  });
  form.addEventListener("submit", async (ev) => {
    ev.preventDefault();
    const text = field.value.trim();
    if (!text) return;
    const reply = replyingTo?.id ?? null;
    field.value = ""; replyingTo = null; drawReply();
    if (typingSent) { typingSent = 0; void e.setTyping(roomId, false); }
    try { notice.textContent = ""; await e.send(roomId, text, reply); } catch (err) { notice.textContent = errorText(err); field.value = text; }
  });
  picker.addEventListener("change", async () => {
    const file = picker.files?.[0];
    picker.value = "";
    if (!file) return;
    // Only a file the person picked, shown first, and sent when they say so (review M12).
    const isVideo = file.type === "video/mp4";
    try {
      notice.textContent = isVideo ? "Preparing the video…" : "Preparing the photo…";
      const video = isVideo ? await prepareVideo(file) : null;
      const photo = video ? null : await preparePhoto(file);
      const prepared = (video ?? photo)!;
      notice.textContent = "";
      const preview = h("img", { class: "send-preview", src: blobUrl(prepared.thumb.data, "image/jpeg"), alt: isVideo ? "Video to send" : "Photo to send" });
      const go = h("button", { type: "button" }, "Send");
      const d = dialog(isVideo ? "Send this video?" : "Send this photo?", preview,
        h("p", { class: "sub" }, isVideo ? "It's encrypted in this browser before it's uploaded." : "Sent as a smaller copy without location or camera details, encrypted in this browser before it's uploaded."),
        h("div", { class: "row end" }, h("button", { type: "button", class: "quiet", onclick: () => d.close() }, "Cancel"), go));
      go.onclick = async () => {
        go.disabled = true; go.textContent = "Sending…";
        const reply = replyingTo?.id ?? null;
        try {
          if (video) await e.sendVideo(roomId, video, reply); else if (photo) await e.sendPhoto(roomId, photo, reply);
          replyingTo = null; drawReply(); d.close();
        } catch (err) { go.disabled = false; go.textContent = "Try again"; d.querySelector(".sub")!.textContent = errorText(err); }
      };
    } catch (err) { notice.textContent = errorText(err); }
  });

  const drawReply = () => {
    replyBar.replaceChildren(...(replyingTo ? [h("span", { class: "grow" }, `Replying to ${replyingTo.isOwn ? "yourself" : displayName(replyingTo.sender)}: ${replyingTo.body}`),
      h("button", { type: "button", class: "quiet small-btn", onclick: () => { replyingTo = null; drawReply(); } }, "Cancel")] : []));
    if (replyingTo) field.focus();
  };

  const media = (m: ChatMessage) => {
    const box = h("button", { type: "button", class: "msg-media", "aria-label": m.kind.type === "video" ? "Play video" : "Open photo" });
    const url = thumbs.get(m.id);
    if (url && url !== FAILED) box.append(h("img", { src: url, alt: m.kind.type === "video" ? "Video" : "Photo" }));
    else if (url === FAILED) box.append(h("span", { class: "media-none" }, m.kind.type === "video" ? "Video" : "Photo · tap to open"));
    else if (url === undefined && m.state === "sent") {
      thumbs.set(m.id, "");
      // Tried once per visit: a thumbnail that's missing, too big or tampered with isn't fetched again (review M1).
      void e.media(roomId, m.id, "thumbnail").then(({ bytes, type }) => { thumbs.set(m.id, blobUrl(bytes, type)); draw(); }).catch(() => { thumbs.set(m.id, FAILED); draw(); });
    }
    if (m.kind.type === "video") box.append(h("span", { class: "play" }, icon(ICONS.play, 22)));
    box.onclick = () => openMedia(e, roomId, m);
    return box;
  };

  const bubble = (m: ChatMessage, group: boolean, lastOwn: boolean) => {
    if (m.kind.type === "notice") return h("p", { class: "status", "data-id": m.id }, m.body);
    const isSel = selected === m.id;
    const wrap = h("div", { class: "msg" + (m.isOwn ? " own" : "") + (isSel ? " sel" : ""), "data-id": m.id });
    if (group && !m.isOwn) wrap.append(h("span", { class: "msg-who" }, displayName(m.sender)));
    const content: (Node | string)[] = [];
    if (m.replyTo) content.push(h("span", { class: "msg-quote" }, `${m.replyTo.sender ? (m.replyTo.sender === e.me ? "You" : displayName(m.replyTo.sender)) + ": " : ""}${m.replyTo.text}`));
    if (m.kind.type === "photo" || m.kind.type === "video") content.push(media(m));
    else content.push(h("span", { class: "msg-text" + (m.kind.type === "deleted" || !m.decrypted ? " faded" : "") }, m.body));
    const b = h("button", { type: "button", class: "bubble", "aria-expanded": isSel ? "true" : "false", onclick: () => { selected = isSel ? null : m.id; draw(); } }, ...content);
    if (m.kind.type === "photo" || m.kind.type === "video") b.classList.add("media");
    wrap.append(b);
    if (!m.decrypted) wrap.append(h("span", { class: "msg-meta" }, LockedMessage.note(m.isOwn)));
    if (m.edited) wrap.append(h("span", { class: "msg-meta" }, "Edited"));
    if (channel && m.replies) wrap.append(h("button", { type: "button", class: "quiet small-btn thread-pill", onclick: () => openThread(m.id) }, icon(ICONS.thread, 14), `${m.replies} ${m.replies === 1 ? "reply" : "replies"}`));
    if (m.reactions.length) wrap.append(h("div", { class: "reactions" }, ...m.reactions.map((r) =>
      h("button", { type: "button", class: "reaction" + (r.mine ? " mine" : ""), "aria-label": `${r.key} ${r.count}${r.mine ? ", including you" : ""}`, onclick: () => void act(() => e.toggleReaction(roomId, r.key, m.id)) }, `${r.key} ${r.count}`))));
    if (m.state === "failed") wrap.append(h("div", { class: "row" }, h("span", { class: "msg-meta danger-text" }, "Not sent"),
      h("button", { type: "button", class: "quiet small-btn", onclick: () => void act(() => e.retry(roomId, m.id)) }, "Try again"),
      h("button", { type: "button", class: "quiet small-btn", onclick: () => void act(() => e.delete(roomId, m.id)) }, "Remove")));
    else if (m.state === "sending") wrap.append(h("span", { class: "msg-meta" }, "Sending…"));
    else if (lastOwn) wrap.append(h("span", { class: "msg-meta" }, m.seen ? "Read" : "Delivered"));
    if (isSel && m.kind.type !== "deleted") {
      const acts = h("div", { class: "msg-actions" });
      if (m.decrypted && m.state === "sent") for (const q of QUICK_REACTIONS) acts.append(h("button", { type: "button", class: "quiet small-btn", "aria-label": `React ${q}`, onclick: () => void act(() => e.toggleReaction(roomId, q, m.id)) }, q));
      if (m.canReply) acts.append(h("button", { type: "button", class: "quiet small-btn", onclick: () => { replyingTo = m; selected = null; drawReply(); draw(); } }, "Reply"));
      if (channel && m.canReply && !m.thread) acts.append(h("button", { type: "button", class: "quiet small-btn", onclick: () => { selected = null; draw(); openThread(m.id); } }, "Reply in thread"));
      if (channel && canPin && m.decrypted && m.state === "sent" && m.id.startsWith("$")) {
        const isPinned = !!pins?.some((p) => p.id === m.id);
        acts.append(h("button", { type: "button", class: "quiet small-btn", onclick: () => { selected = null; void act(async () => { try { await e.setPin(roomId, m.id, !isPinned); } catch { throw new Error(isPinned ? "Couldn't unpin this message." : "Couldn't pin this message."); } await loadPins(); }); } }, isPinned ? "Unpin" : "Pin message"));
      }
      if (channel && m.canEdit) acts.append(h("button", { type: "button", class: "quiet small-btn", onclick: () => { selected = null; draw(); editMessage(m); } }, "Edit"));
      if (m.kind.type === "text" && m.decrypted) acts.append(h("button", { type: "button", class: "quiet small-btn", onclick: async () => {
        const copied = await copyText(m.body);
        if (!notice.isConnected) return;
        notice.textContent = copied ? "Copied" : "Couldn’t copy. Check clipboard access and try again.";
        if (copied && selected === m.id) { selected = null; draw(); }
      } }, "Copy"));
      if (m.isOwn && m.state === "sent") acts.append(h("button", { type: "button", class: "quiet small-btn danger-text", onclick: async () => {
        const ok = channel
          ? await confirmDialog("Delete message?", `Remove “${m.body.length > 80 ? m.body.slice(0, 79) + "…" : m.body}” from ${channel.title} for everyone?`, "Delete message")
          : await confirmDialog("Delete this message?", "It's removed for everyone in this chat.", "Delete");
        if (ok) await act(() => e.delete(roomId, m.id));
      } }, "Delete"));
      wrap.append(acts);
    }
    return wrap;
  };

  const act = async (work: () => Promise<void>) => {
    try { notice.textContent = ""; await work(); } catch (err) { notice.textContent = errorText(err); }
  };

  const draw = () => {
    if (left) return;
    if (channel) canPin = e.canManagePins(roomId);
    const info = e.chatInfo(roomId);
    if (!info) { pane.replaceChildren(h("p", { class: "status" }, "This chat isn't here any more.")); return; }
    title.textContent = channel?.title ?? info.title;
    const dis = e.disappearing(roomId);
    sub.replaceChildren(icon(ICONS.lock, 12), info.isGroup ? `End-to-end encrypted · ${info.people} people` : "End-to-end encrypted",
      dis.setting !== "off" ? ` · Disappearing: ${disappearingLabel[dis.setting]}` : "");
    const all = e.messages(roomId);
    const now = Date.now();
    // Your own messages a disappearing setting says are due leave the server, once each.
    for (const m of dueMessages(all, dis, now)) if (!removing.has(m.id)) { removing.add(m.id); void e.delete(roomId, m.id).catch(() => {}); }
    const shown = visibleMessages(channel ? all.filter((m) => !m.thread) : all, dis, now, viewed);
    if (channel) drawPins(all);
    const nearBottom = scroller.scrollHeight - scroller.scrollTop - scroller.clientHeight < 80;
    const lastOwnId = [...shown].reverse().find((m) => m.isOwn && m.state === "sent")?.id;
    const extra = info.extraPeople.length ? h("p", { class: "fineprint" }, `Also in this chat: ${info.extraPeople.map(displayName).join(", ")}. Anything you send reaches them too.`) : null;
    stream.replaceChildren(...(extra ? [extra] : []), ...(shown.length ? shown.map((m) => bubble(m, info.isGroup, m.id === lastOwnId)) : [h("p", { class: "status" }, channel ? "No messages yet" : "No messages yet. Say hello.")]));
    newest = Math.max(newest, ...all.filter((m) => !m.isOwn).map((m) => m.time), 0);
    if (all.length !== lastCount) { if (all.length > lastCount) markRead(); lastCount = all.length; if (nearBottom) scroller.scrollTop = scroller.scrollHeight; }
    const who = e.typing(roomId);
    typing.textContent = who.length ? `${who.join(", ")} ${who.length === 1 ? "is" : "are"} typing…` : "";
  };

  // ---- channel tools (Batch 17): pins, threads, edits and search ----
  let canPin = channel ? e.canManagePins(roomId) : false;
  /** What the stream would show: the disappearing setting hides the same messages everywhere. */
  const visible = (): ChatMessage[] => visibleMessages(e.messages(roomId), e.disappearing(roomId), Date.now(), viewed);
  const preview = (t: string) => (t.length > 90 ? t.slice(0, 89) + "…" : t);
  const jump = (id: string) => {
    if (!stream.querySelector(`[data-id="${CSS.escape(id)}"]`)) return false;
    selected = id; draw();
    stream.querySelector(`[data-id="${CSS.escape(id)}"]`)?.scrollIntoView({ block: "center" });
    return true;
  };
  const loadPins = async () => {
    const number = ++pinLoad;
    try { const read = await e.pins(roomId); if (left || number !== pinLoad) return; pins = read; pinsFailed = false; }
    catch { if (left || number !== pinLoad) return; pinsFailed = true; }
    draw();
  };
  const drawPins = (all: ChatMessage[]) => {
    pinsLabel.textContent = pins?.length ? `Pins · ${pins.length}` : "Pins";
    const top = pins?.[0];
    const m = top ? visibleMessages(all, e.disappearing(roomId), Date.now(), viewed).find((x) => x.id === top.id) : undefined;
    pinBanner.replaceChildren(...(top && m && m.decrypted && m.kind.type !== "deleted" ? [h("button", { type: "button", class: "card pin-card", onclick: () => jump(top.id) },
      icon(ICONS.pin, 16), h("span", { class: "grow" }, h("span", { class: "chat-title" }, preview(m.body)), h("span", { class: "chat-sub" }, `Pinned by ${displayName(top.by)}`)))] : []));
  };
  const browse = (tab: "pins" | "threads") => {
    const list = h("div", { class: "stack" });
    const seg = h("div", { class: "seg", role: "tablist" });
    const d = dialog(channel!.title, seg, list, h("div", { class: "row end" }, h("button", { type: "button", class: "quiet", onclick: () => d.close() }, "Close")));
    const show = async (which: "pins" | "threads") => {
      seg.replaceChildren(...(["pins", "threads"] as const).map((t) => h("button", { type: "button", role: "tab", class: "quiet small-btn" + (t === which ? " on" : ""), "aria-selected": t === which ? "true" : "false", onclick: () => void show(t) }, t === "pins" ? "All pins" : "All threads")));
      if (which === "threads") {
        const roots = visible().filter((m) => !m.thread && m.replies).sort((a, b) => b.time - a.time);
        list.replaceChildren(...(roots.length ? roots.map((m) => h("button", { type: "button", class: "chat-row", onclick: () => { d.close(); openThread(m.id); } },
          icon(ICONS.thread, 16), h("span", { class: "grow" }, h("span", { class: "chat-title" }, preview(m.body)), h("span", { class: "chat-sub" }, `${m.replies} ${m.replies === 1 ? "reply" : "replies"} · ${m.isOwn ? "You" : displayName(m.sender)} · ${when(m.time)}`))))
          : [h("p", { class: "status" }, "No threads yet")]));
        return;
      }
      list.replaceChildren(status("Finding pins…"));
      await loadPins();
      if (pinsFailed) { list.replaceChildren(h("p", { class: "status" }, "Couldn't load pins."), h("button", { type: "button", class: "quiet", onclick: () => void show("pins") }, "Try again")); return; }
      if (!pins?.length) { list.replaceChildren(h("p", { class: "status" }, "No pins yet")); return; }
      const rows = await Promise.all(pins.map(async (p) => ({ p, m: await e.pinnedMessage(roomId, p.id) })));
      list.replaceChildren(...rows.filter((r) => r.m).map(({ p, m }) => h("button", { type: "button", class: "chat-row", onclick: () => { d.close(); if (!jump(p.id)) notice.textContent = "That message is further back. Load earlier messages to see it."; } },
        icon(ICONS.pin, 16), h("span", { class: "grow" }, h("span", { class: "chat-title" }, preview(m!.text)), h("span", { class: "chat-sub" }, `${displayName(m!.sender)} · ${when(m!.time)}`)))));
      if (!list.childElementCount) list.replaceChildren(h("p", { class: "status" }, "No pins yet"));
    };
    void show(tab);
  };
  const openThread = (root: string) => {
    const items = h("div", { class: "msg-stream thread-stream" });
    const input = h("input", { type: "text", class: "composer-field", autocomplete: "off", "aria-label": "Reply in thread", placeholder: "Reply in thread" });
    const say = h("p", { class: "status", role: "status" });
    const send = h("button", { type: "submit", class: "icon-btn", "aria-label": "Send" }, icon(ICONS.send));
    const f = h("form", { class: "composer" }, input, send);
    const fill = () => {
      const all = visible();
      const r = all.find((m) => m.id === root);
      const replies = all.filter((m) => m.thread === root);
      items.replaceChildren(...[r, ...replies].filter((m): m is ChatMessage => !!m).map((m) => h("div", { class: "msg" + (m.isOwn ? " own" : "") },
        h("span", { class: "msg-who" }, m.isOwn ? "You" : displayName(m.sender)),
        h("span", { class: "bubble static" }, h("span", { class: "msg-text" + (m.decrypted ? "" : " faded") }, m.body)),
        m.edited ? h("span", { class: "msg-meta" }, "Edited") : null)));
    };
    const d = dialog("Thread", items, say, f, h("div", { class: "row end" }, h("button", { type: "button", class: "quiet", onclick: () => d.close() }, "Close")));
    const off = e.subscribe(fill);
    d.addEventListener("close", off);
    f.addEventListener("submit", async (ev) => {
      ev.preventDefault();
      const text = input.value.trim();
      if (!text) return;
      input.value = ""; send.disabled = true;
      try { say.textContent = ""; await e.send(roomId, text, null, root); } catch (err) { say.textContent = errorText(err); input.value = text; }
      send.disabled = false;
    });
    fill();
    input.focus();
  };
  const editMessage = (m: ChatMessage) => {
    const input = h("textarea", { class: "composer-field edit-field", rows: "3", "aria-label": "Edit message" });
    input.value = m.body;
    const say = h("p", { class: "status", role: "status" });
    const save = h("button", { type: "button" }, "Save changes");
    const d = dialog("Edit message", input, say, h("div", { class: "row end" }, h("button", { type: "button", class: "quiet", onclick: () => d.close() }, "Cancel"), save));
    save.onclick = async () => {
      const text = input.value.trim();
      if (!text || text === m.body) { d.close(); return; }
      save.disabled = true; say.textContent = "Saving changes…";
      try { await e.edit(roomId, m.id, text); d.close(); } catch (err) { save.disabled = false; say.textContent = errorText(err); }
    };
    input.focus();
  };
  const search = () => {
    const input = h("input", { type: "search", class: "composer-field", autocomplete: "off", "aria-label": "Search this channel", placeholder: "Search this channel" });
    const results = h("div", { class: "stack" });
    const d = dialog("Search", input, results, h("p", { class: "fineprint" }, "Search runs in this browser over messages it has loaded."),
      h("div", { class: "row end" }, h("button", { type: "button", class: "quiet", onclick: () => d.close() }, "Close")));
    input.addEventListener("input", () => {
      const q = input.value;
      if (!q.trim()) { results.replaceChildren(); return; }
      const found = searchMessages(visible().filter((m) => m.decrypted && m.kind.type === "text"), q).slice(0, 50);
      results.replaceChildren(...(found.length ? found.map((m) => h("button", { type: "button", class: "chat-row", onclick: () => { d.close(); if (m.thread) openThread(m.thread); else jump(m.id); } },
        h("span", { class: "grow" }, h("span", { class: "chat-title" }, preview(m.body)), h("span", { class: "chat-sub" }, `${m.isOwn ? "You" : displayName(m.sender)} · ${when(m.time)}${m.thread ? " · in a thread" : ""}`))))
        : [h("p", { class: "status" }, "No results")]));
    });
    input.focus();
  };
  if (channel) { void loadPins(); pinTimer = setInterval(() => void loadPins(), 120_000); }

  draw();
  scroller.scrollTop = scroller.scrollHeight;
  if (e.messages(roomId).length < 20) void e.loadEarlier(roomId);
  markRead();
  return {
    draw,
    leave: () => {
      left = true;
      if (pinTimer) clearInterval(pinTimer);
      pinTimer = null;
      if (typingSent) void e.setTyping(roomId, false);
      if (newest) store(viewedKey(roomId), String(newest));
      // Thumbnails belong to the chat that showed them.
      for (const u of thumbs.values()) if (u && u !== FAILED) revoke(u);
      thumbs.clear();
    },
  };
}

async function openMedia(e: Engine, roomId: string, m: ChatMessage): Promise<void> {
  const isVideo = m.kind.type === "video";
  const holder = h("div", { class: "media-view" }, status("Opening…"));
  const d = dialog(isVideo ? "Video" : "Photo", holder);
  d.classList.add("wide");
  d.append(h("div", { class: "row end" }, h("button", { type: "button", onclick: () => d.close() }, "Close")));
  try {
    const { bytes, type } = await e.media(roomId, m.id, "full");
    const url = blobUrl(bytes, type);
    if (!d.open) { revoke(url); return; }
    d.addEventListener("close", () => revoke(url));
    holder.replaceChildren(isVideo ? h("video", { src: url, controls: true, autoplay: true, playsinline: true }) : h("img", { src: url, alt: "Photo" }));
  } catch (err) { holder.replaceChildren(status(errorText(err))); }
}

// ---- dialogs ----

function newChat(e: Engine): void {
  const name = h("input", { type: "text", autocomplete: "off", autocapitalize: "none", spellcheck: "false", placeholder: "@username" });
  const msg = status("");
  const go = h("button", { type: "submit" }, "Start chat");
  const form = h("form", { class: "stack" }, h("label", {}, "Their Totality username", name), msg,
    h("div", { class: "row end" }, h("button", { type: "button", class: "quiet", onclick: () => d.close() }, "Cancel"), go));
  const d = dialog("New chat", form, h("button", { type: "button", class: "quiet link-btn", onclick: () => { d.close(); newGroup(e); } }, "Start a group instead"));
  form.addEventListener("submit", async (ev) => {
    ev.preventDefault(); go.disabled = true; msg.textContent = "Starting…";
    try { const id = await e.startChat(name.value); d.close(); location.hash = `#/messages/${encodeURIComponent(id)}`; }
    catch (err) { msg.textContent = errorText(err); go.disabled = false; }
  });
  name.focus();
}

function newGroup(e: Engine): void {
  const people = h("input", { type: "text", autocomplete: "off", autocapitalize: "none", spellcheck: "false", placeholder: "jonah.hikes, sam_r" });
  const name = h("input", { type: "text", maxlength: "60", autocomplete: "off" });
  const photo = h("input", { type: "file", accept: "image/*" });
  const msg = status("");
  const go = h("button", { type: "submit" }, "Start group");
  const form = h("form", { class: "stack" }, h("label", {}, "Usernames, separated by commas", people), h("label", {}, "Group name (optional)", name),
    h("label", {}, "Group photo (optional)", photo), h("p", { class: "sub" }, GroupLabels.notEncrypted), msg,
    h("div", { class: "row end" }, h("button", { type: "button", class: "quiet", onclick: () => d.close() }, "Cancel"), go));
  const d = dialog("New group", form);
  form.addEventListener("submit", async (ev) => {
    ev.preventDefault(); go.disabled = true; msg.textContent = "Starting…";
    try {
      const own = displayName(e.me);
      const usernames = parseGroupMembers(people.value, own);
      const file = photo.files?.[0];
      const pic = file ? await prepareGroupPhoto(file) : null;
      const id = await e.startGroup(usernames, cleanGroupName(name.value), pic);
      d.close(); location.hash = `#/messages/${encodeURIComponent(id)}`;
    } catch (err) { msg.textContent = errorText(err); go.disabled = false; }
  });
  people.focus();
}

function moreMenu(e: Engine): void {
  const toggle = h("input", { type: "checkbox", class: "switch", ...(shareRead() ? { checked: true } : {}) });
  toggle.addEventListener("change", () => store(SHARE_READ_KEY, toggle.checked ? "true" : "false"));
  const d = dialog("Messages settings",
    h("label", { class: "choice" }, toggle, h("span", { class: "choice-text" }, h("b", {}, "Send read receipts and typing"), h("span", { class: "sub" }, "When this is off, people don't see when you've read their messages or are typing. Applies to this browser."))),
    h("button", { type: "button", class: "quiet", onclick: () => { d.close(); newGroup(e); } }, "New group"),
    h("button", { type: "button", class: "quiet", onclick: () => { d.close(); blockedPeople(e); } }, "Blocked people"),
    h("div", { class: "row end" }, h("button", { type: "button", onclick: () => d.close() }, "Done")));
}

function blockedPeople(e: Engine): void {
  const list = h("div", { class: "stack" });
  const draw = () => {
    const people = e.blocked();
    list.replaceChildren(...(people.length ? people.map((p) => h("div", { class: "row" }, h("span", { class: "grow" }, displayName(p)),
      h("button", { type: "button", class: "quiet small-btn", onclick: async () => { try { await e.unblock(p); } catch { /* shown by the list staying */ } draw(); } }, "Unblock"))) : [h("p", { class: "sub" }, "You haven't blocked anyone.")]));
  };
  draw();
  const d = dialog("Blocked people", list, h("div", { class: "row end" }, h("button", { type: "button", onclick: () => d.close() }, "Done")));
}

function settings(e: Engine, roomId: string): void {
  const info = e.chatInfo(roomId);
  if (!info) return;
  const dis = e.disappearing(roomId);
  const msg = status("");
  const explain = h("p", { class: "sub" }, disappearingExplanation(dis.setting));
  const choices = DISAPPEARING.map((value) => {
    const r = h("input", { type: "radio", name: "disappearing", value, class: "switch", ...(dis.setting === value ? { checked: true } : {}) });
    r.addEventListener("change", async () => {
      explain.textContent = disappearingExplanation(value);
      try { msg.textContent = ""; await e.setDisappearing(roomId, value); } catch (err) { msg.textContent = errorText(err); }
    });
    return h("label", { class: "choice" }, r, h("span", { class: "choice-text" }, h("b", {}, disappearingLabel[value])));
  });
  const parts: Node[] = [h("h3", {}, "Disappearing messages"), ...choices, explain];
  if (dis.changedBy) parts.push(h("p", { class: "sub" }, `Chosen by ${displayName(dis.changedBy)}.`));
  if (info.isGroup) {
    const name = h("input", { type: "text", maxlength: "60", value: info.title });
    const photo = h("input", { type: "file", accept: "image/*" });
    parts.push(h("h3", {}, "Group"), h("label", {}, "Name", name),
      h("button", { type: "button", class: "quiet", onclick: async () => { try { await e.rename(roomId, cleanGroupName(name.value)); msg.textContent = "Saved."; } catch (err) { msg.textContent = errorText(err); } } }, "Save name"),
      h("label", {}, "Photo", photo),
      h("button", { type: "button", class: "quiet", onclick: async () => { try { await e.setGroupPhoto(roomId, null); msg.textContent = "Photo removed."; } catch (err) { msg.textContent = errorText(err); } } }, "Remove photo"),
      h("p", { class: "sub" }, `${GroupLabels.notEncrypted} ${GroupLabels.photoOnServer}`));
    photo.addEventListener("change", async () => {
      const f = photo.files?.[0];
      if (!f) return;
      try { msg.textContent = "Uploading…"; await e.setGroupPhoto(roomId, await prepareGroupPhoto(f)); msg.textContent = "Photo changed."; } catch (err) { msg.textContent = errorText(err); }
    });
  }
  const leave = h("button", { type: "button", class: "quiet danger-text" }, info.isGroup ? "Leave group" : "Leave chat");
  leave.onclick = async () => {
    if (!(await confirmDialog(info.isGroup ? "Leave this group?" : "Leave this chat?", "You won't get new messages from it. Someone would have to invite you back.", "Leave"))) return;
    try { await e.leave(roomId); d.close(); location.hash = "#/messages"; } catch (err) { msg.textContent = errorText(err); }
  };
  parts.push(h("h3", {}, "Privacy"), leave);
  if (info.otherPerson) {
    const other = info.otherPerson;
    parts.push(h("button", { type: "button", class: "quiet danger-text", onclick: async () => {
      if (!(await confirmDialog(`Block ${displayName(other)}?`, "They won't be able to message you, and you'll leave this chat. You can unblock them later.", "Block"))) return;
      try { await e.blockPerson(other, roomId); d.close(); location.hash = "#/messages"; } catch (err) { msg.textContent = errorText(err); }
    } }, `Block ${displayName(other)}`));
  }
  const d = dialog(info.title, ...parts, msg, h("div", { class: "row end" }, h("button", { type: "button", onclick: () => d.close() }, "Done")));
}

// ---- Groups (Batch 16; mockup "Group rail and channel pane", step6 groups-rest) ----
// A rail of your groups, the group's text channels beside it, and the channel's conversation in the chat pane.
// It shares Messages' connection, so the keys settle once per unlock. Only channels the group lists, that you've
// joined, and whose own history names the group show (the iPhone's rule).

const GROUP_ICONS = { doc: ["M5 2h9l5 5v15H5z", "M14 2v6h5M9 12h6M9 16h5"], list: ["M9 6h12M9 12h12M9 18h12M3 6l1 1 2-2M3 12l1 1 2-2M3 18l1 1 2-2"], table: ["M3 4h18v16H3z", "M3 10h18M3 15h18M9 4v16"], hash: ["M5 9h15M4 15h15M10 4 7 20M17 4l-3 16"], people: ["M15 7a4 4 0 1 1-8 0 4 4 0 1 1 8 0", "M3 21v-2a6 5 0 0 1 6-5h4a6 5 0 0 1 6 5v2"] };
const initials = (name: string): string => {
  const words = name.trim().split(/\s+/u).filter(Boolean);
  const letters = words.length > 1 ? words.slice(0, 2).map((w) => [...w][0] ?? "") : [...(words[0] ?? "?")].slice(0, 2);
  return letters.join("").toUpperCase();
};
let groupTimer: ReturnType<typeof setInterval> | null = null;

export async function showGroups(into: HTMLElement, ctx: MessagesCtx, groupId: string | null, channelId: string | null, docId: string | null = null): Promise<void> {
  stopMessages();
  const mine = run;
  const head = h("div", { class: "page-head msg-head" }, h("h1", {}, "Groups"));
  const body = h("div", { class: "msg-body grp-body" });
  into.replaceChildren(head, body);
  if (ctx.ownComputer === false) { body.replaceChildren(sharedScreen()); return; }
  const e = await openEngine(body, ctx, "Groups", () => void showGroups(into, ctx, groupId, channelId, docId), mine);
  if (!e || mine !== run) return;
  groupsScreen(body, e, groupId, channelId, mine, docId);
}

type Loaded<T> = { kind: "loading" } | { kind: "failed" } | { kind: "ready"; value: T; trouble: boolean };

interface DocRow {
  doc: Doc; kind: "reader" | "list" | "database"; status: "open" | "noAccess" | "pending" | "voided"; title: string; access: Access;
  reader?: ReaderDoc; list?: ReadList; database?: ReadDatabase; comments: { author: string; text: string }[];
}

/** An attachment block in a group doc: its name and size, from the fenced block the iPhone writes. */
function attachmentOf(text: string): { name: string; size: number | null } | null {
  const t = text.replace(/\r\n/gu, "\n").trim();
  const pre = "```totality-attachment\n", post = "\n```";
  if (!t.startsWith(pre) || !t.endsWith(post)) return null;
  try {
    const bytes = Uint8Array.from(atob(t.slice(pre.length, -post.length).trim()), (c) => c.charCodeAt(0));
    const j = JSON.parse(new TextDecoder().decode(bytes));
    return typeof j?.filename === "string" ? { name: j.filename, size: typeof j.size === "number" ? j.size : typeof j.byteCount === "number" ? j.byteCount : null } : null;
  } catch { return null; }
}

const sizeText = (n: number): string => (n < 1024 ? `${n} bytes` : n < 1_048_576 ? `${Math.round(n / 1024)} KB` : `${(n / 1_048_576).toFixed(1)} MB`);

function groupsScreen(body: HTMLElement, e: Engine, startGroup: string | null, startChannel: string | null, mine: number, startDoc: string | null = null): void {
  const rail = h("nav", { class: "grp-rail", "aria-label": "Groups" });
  const pane = h("section", { class: "panel grp-pane", "aria-label": "Channels" });
  const chatPane = h("section", { class: "panel msg-chat" });
  const offline = h("p", { class: "status msg-offline", role: "status" });
  body.replaceChildren(offline, h("div", { class: "grp-split" }, rail, pane, chatPane));

  let groups: Loaded<Group[]> = { kind: "loading" };
  let channels: Loaded<Group["channels"]> = { kind: "loading" };
  let current: string | null = startGroup;
  let channel: string | null = startChannel;
  let chat: ReturnType<typeof chatView> | null = null;
  let loadNumber = 0;
  let groupsNumber = 0;
  let loadingGroups = false;
  let autoOpen = true;
  // startDoc "" opens the Docs tab with nothing chosen yet.
  let mode: "chat" | "docs" | "ask" = startDoc !== null ? "docs" : "chat";
  let docs: Loaded<DocRow[]> = { kind: "loading" };
  let openDoc: string | null = startDoc || null;
  let docsNumber = 0;
  let docAutoOpen = true;
  let shownDocKey = "";
  const asking = new Map<string, "sending" | "failed">();

  const place = () => history.replaceState(null, "", !current ? "#/groups"
    : mode === "docs" ? `#/groups/${encodeURIComponent(current)}/doc${openDoc ? `/${encodeURIComponent(openDoc)}` : ""}`
    : mode === "ask" ? `#/groups/${encodeURIComponent(current)}`
    : `#/groups/${encodeURIComponent(current)}${channel ? `/${encodeURIComponent(channel)}` : ""}`);
  const group = (): Group | null => (groups.kind === "ready" ? groups.value.find((g) => g.room === current) ?? null : null);

  const openChannel = (id: string | null) => {
    // In Docs or Ask no chat opens; the channel is kept for when Chat comes back.
    if (mode === "docs" || mode === "ask") { channel = id; return; }
    leaveChat?.(); leaveChat = null; chat = null;
    channel = id;
    place();
    body.classList.toggle("in-chat", !!id);
    const c = channels.kind === "ready" ? channels.value.find((x) => x.room === id) : undefined;
    if (!id || !c) {
      channel = null; place(); body.classList.remove("in-chat");
      chatPane.replaceChildren(h("p", { class: "status" }, channels.kind === "ready" && channels.value.length ? "Pick a channel." : ""));
    } else {
      chat = chatView(chatPane, e, id, () => openChannel(null), { title: `#${c.name}`, backLabel: "Back to channels" });
      leaveChat = chat.leave;
    }
    draw();
  };

  const loadChannels = async () => {
    const g = group();
    const number = ++loadNumber;
    if (!g) { channels = { kind: "ready", value: [], trouble: false }; openChannel(null); return; }
    if (channels.kind !== "ready") { channels = { kind: "loading" }; draw(); }
    try {
      const read = await e.textChannels(g);
      if (mine !== run || number !== loadNumber) return;
      channels = { kind: "ready", value: read.channels, trouble: read.trouble };
    } catch {
      if (mine !== run || number !== loadNumber) return;
      channels = { kind: "failed" };
    }
    const keep = channel && channels.kind === "ready" && channels.value.some((c) => c.room === channel) ? channel : null;
    const first = channels.kind === "ready" ? channels.value[0]?.room ?? null : null;
    // The first channel opens by itself only on arriving or switching groups, never after Back.
    const pick = keep ?? (autoOpen ? first : null);
    autoOpen = false;
    if (pick !== channel || (pick && !chat)) openChannel(pick); else draw();
  };

  const loadGroups = async () => {
    if (loadingGroups) return;
    loadingGroups = true;
    const number = ++groupsNumber;
    try {
      const read = await e.groups();
      if (mine !== run || number !== groupsNumber) return;
      // Nothing read and something failed: that's a load failure, not "no groups".
      if (!read.groups.length && read.trouble) { if (groups.kind !== "ready" || !groups.value.length) groups = { kind: "failed" }; }
      else groups = { kind: "ready", value: read.groups, trouble: read.trouble };
    } catch {
      if (mine !== run || number !== groupsNumber) return;
      if (groups.kind !== "ready") groups = { kind: "failed" };
    } finally { loadingGroups = false; }
    if (groups.kind === "ready" && !groups.value.some((g) => g.room === current)) { current = groups.value[0]?.room ?? null; channel = null; channels = { kind: "loading" }; autoOpen = true; }
    draw();
    if (mode === "docs") void loadDocs();
    await loadChannels();
  };

  const pick = (id: string) => {
    if (id === current) return;
    current = id; channel = null; channels = { kind: "loading" }; autoOpen = true;
    docs = { kind: "loading" }; openDoc = null; docAutoOpen = true;
    if (mode === "docs") { place(); showDoc(); draw(); void loadDocs(); }
    else if (mode === "ask") { place(); draw(); }
    else openChannel(null);
    void loadChannels();
  };

  // ---- Docs (Batch 18): read and ask for access; changing access stays on the iPhone ----
  const me = handleOf(e.me) ?? "";
  const loadDocs = async () => {
    const g = group();
    const number = ++docsNumber;
    if (!g) { docs = { kind: "ready", value: [], trouble: false }; draw(); showDoc(); return; }
    if (docs.kind !== "ready") { docs = { kind: "loading" }; draw(); showDoc(); }
    const owner = ownerOf(g);
    const gh = e.groupHistories.get(g.room);
    const people = new Set((gh?.members ?? []).filter((m) => !m.invited).map((m) => m.username.toLowerCase()));
    const privatePosts = e.chats().filter(c => !c.isRequest && !c.isGroup && c.otherPerson && handleOf(c.otherPerson) === owner)
      .flatMap(c => e.messages(c.id)).filter(m => m.decrypted && m.state === "sent" && m.privatePost?.group === g.room)
      .sort((a, b) => a.time - b.time)
      .map(m => ({ type: "post" as const, sender: handleOf(m.sender) ?? "", body: m.privatePost!.post }));
    const requests = gh ? ownRequests({ ...gh, events: [...gh.events, ...privatePosts] }, me, people) : { pending: new Set<string>(), approved: new Set<string>() };
    const rows: DocRow[] = [];
    let trouble = false;
    try {
      for (const d of g.docs) {
        if (!d.docKind || d.docKind === "other") continue;
        let joinedNow = false;
        if (e.membership(d.room) === "invite") {
          // Taken up only when one of this group's admins sent it and the room says it's a group doc.
          const by = e.invitedBy(d.room)?.toLowerCase();
          const manager = g.members.some((m) => m.username.toLowerCase() === by && (m.role === "admin" || m.role === "owner"));
          if (manager && e.isDocInvite(d.room)) { try { await e.joinRoom(d.room); joinedNow = true; } catch { trouble = true; } }
        }
        if (joinedNow) await e.settled(d.room);
        if (!e.room(d.room)) {
          if (joinedNow) { trouble = true; continue; }
          // Only a restricted doc can be asked for; others come to everyone in the group.
          const waiting = requests.pending.has(d.room) || requests.approved.has(d.room) || e.membership(d.room) === "invite";
          if (d.restricted && d.room === openDoc) rows.push({ doc: d, kind: d.docKind, status: waiting ? "pending" : "noAccess", title: "", access: "noAccess", comments: [] });
          continue;
        }
        let st, whole = true;
        // A doc joined just now that can't be confirmed as this group's is left again.
        try { const h = await e.groupHistory(d.room, true); whole = h.reachedStart; st = docRoomState(h, g, d, owner); } catch { trouble = true; if (joinedNow) void e.leave(d.room).catch(() => {}); continue; }
        if (st.binding !== "bound") { if (st.binding === "unknown") trouble = true; if (joinedNow) void e.leave(d.room).catch(() => {}); continue; }
        const comments = st.replay.comments.map((c) => ({ author: c.author, text: c.text }));
        if (st.replay.voided) { rows.push({ doc: d, kind: d.docKind, status: "voided", title: "", access: "noAccess", comments: [] }); continue; }
        const access = ownAccess(st, e.ownLevel(d.room));
        if (access === "noAccess") continue;
        if (d.docKind === "reader") { const r = readerDoc(st.replay.events); if (!r.emptied) rows.push({ doc: d, kind: "reader", status: "open", title: docTitle(r), access, reader: r, comments }); }
        else if (d.docKind === "database") { const b = readDatabase(st.replay.events, whole); rows.push({ doc: d, kind: "database", status: "open", title: b.title || "Database", access, database: b, comments }); }
        else { const l = readList(st.replay.events); rows.push({ doc: d, kind: "list", status: "open", title: l.name, access, list: l, comments }); }
        if (st.replay.unreadable) trouble = true;
      }
    } catch {
      if (mine !== run || number !== docsNumber) return;
      if (docs.kind !== "ready") docs = { kind: "failed" };
      draw(); showDoc(); return;
    }
    if (mine !== run || number !== docsNumber) return;
    docs = { kind: "ready", value: rows, trouble };
    if (openDoc && !rows.some((r) => r.doc.room === openDoc)) openDoc = null;
    // The first doc opens by itself only on arriving or switching groups, never after Back.
    if (docAutoOpen) openDoc ??= rows.find((r) => r.status === "open")?.doc.room ?? null;
    docAutoOpen = false;
    place(); draw(); showDoc();
  };

  const askAccess = async (row: DocRow) => {
    const g = group();
    const room = row.doc.room;
    if (!g || row.status !== "noAccess" || asking.get(room) === "sending") return;
    asking.set(room, "sending");
    showDoc();
    try {
      await sendAccessRequest(e, g, room, me, () => mine === run ? group() : undefined);
      row.status = "pending";
      asking.delete(room);
    } catch {
      asking.set(room, "failed");
    }
    if (mine === run) { draw(); showDoc(); }
  };

  const showDoc = (force = false) => {
    if (mode !== "docs" || mine !== run) return;
    // A refresh that changed nothing leaves the open doc (and where it's scrolled to) alone.
    const shownRow = docs.kind === "ready" ? docs.value.find((r) => r.doc.room === openDoc) : undefined;
    const key = JSON.stringify([docs.kind, openDoc, asking.get(openDoc ?? ""), shownRow ? [shownRow.status, shownRow.title, shownRow.access, shownRow.reader, shownRow.list, shownRow.database, shownRow.comments] : null]);
    if (!force && key === shownDocKey) return;
    shownDocKey = key;
    body.classList.toggle("in-chat", !!openDoc);
    const back = h("button", { type: "button", class: "quiet icon-btn back-btn", "aria-label": "Back to documents", onclick: () => { openDoc = null; place(); showDoc(); draw(); } }, icon(ICONS.back));
    if (docs.kind === "loading") { chatPane.replaceChildren(status("Opening documents…")); return; }
    if (docs.kind === "failed") { chatPane.replaceChildren(); return; }
    const row = docs.value.find((r) => r.doc.room === openDoc);
    if (!row) { chatPane.replaceChildren(h("p", { class: "status" }, docs.value.some(listedDoc) ? "Pick a document." : "")); return; }
    if (row.status === "voided") { chatPane.replaceChildren(h("div", { class: "chat-head" }, back), h("div", { class: "card empty" }, h("h2", {}, "Couldn't open document"), h("p", { class: "status" }, VOID_MESSAGE))); return; }
    if (row.status !== "open") {
      const card = row.status === "pending"
        ? h("div", { class: "card empty" }, icon(ICONS.check, 22), h("h2", {}, "Request sent"))
        : h("div", { class: "card empty" }, icon(ICONS.lock, 22), h("h2", {}, "You don't have access"),
          h("button", { type: "button", disabled: asking.get(row.doc.room) === "sending", onclick: () => void askAccess(row) },
            asking.get(row.doc.room) === "failed" ? "Try again" : asking.get(row.doc.room) === "sending" ? "Sending…" : "Request access"));
      chatPane.replaceChildren(h("div", { class: "chat-head" }, back, h("span", { class: "grow" }, h("div", { class: "chat-head-title" }, "Shared document"), h("div", { class: "chat-head-sub" }, "Private link"))), card);
      return;
    }
    const head = h("div", { class: "chat-head" }, back, h("span", { class: "grow" }, h("div", { class: "chat-head-title" }, row.title),
      h("div", { class: "chat-head-sub" }, icon(ICONS.lock, 12), `End-to-end encrypted · ${accessLabel(row.access)}`)));
    const content = h("div", { class: "doc-read" });
    if (row.reader) {
      if (!row.reader.complete) content.append(h("p", { class: "status" }, "Waiting for a copy"));
      for (const b of row.reader.blocks) {
        const file = attachmentOf(b.text);
        content.append(file ? h("div", { class: "chat-row static" }, icon(GROUP_ICONS.doc, 16), h("span", { class: "grow" }, h("span", { class: "chat-title" }, file.name), file.size !== null ? h("span", { class: "chat-sub" }, sizeText(file.size)) : null))
          : h("p", { class: "doc-block" }, b.text));
      }
      if (row.reader.complete && !row.reader.blocks.length) content.append(h("p", { class: "status" }, "Empty document"));
    } else if (row.list) {
      if (!row.list.complete) content.append(h("p", { class: "status" }, "Waiting for a copy"));
      else if (!row.list.tasks.length) content.append(h("p", { class: "status" }, "No tasks yet"));
      for (const t of row.list.tasks) content.append(h("div", { class: "chat-row static" + (t.done ? " done" : "") },
        h("span", { class: "task-box" + (t.done ? " on" : ""), "aria-label": t.done ? "Done" : "Not done" }, t.done ? icon(ICONS.check, 14) : null),
        h("span", { class: "grow" }, h("span", { class: "chat-title" }, t.title), t.assignee ? h("span", { class: "chat-sub" }, `@${t.assignee}`) : null)));
    }
    else if (row.database) {
      const b = row.database;
      if (!b.complete) content.append(h("p", { class: "status" }, "Waiting for a copy"));
      else content.append(databasePanel(b, {
        room: row.doc.room, canEdit: row.access === "edit", post: (text) => e.postDoc(row.doc.room, text), changed: () => void loadDocs(),
      }));
    }
    if (row.comments.length) content.append(h("div", { class: "panel-title" }, "Comments"), ...row.comments.map((c) => h("div", { class: "msg" }, h("span", { class: "msg-who" }, c.author === me ? "You" : `@${c.author}`), h("span", { class: "bubble static" }, c.text))));
    chatPane.replaceChildren(head, content);
  };

  const setMode = (next: "chat" | "docs" | "ask") => {
    if (mode === next) return;
    if (next === "ask") {
      leaveChat?.(); leaveChat = null; chat = null;
      mode = "ask"; place(); chatPane.replaceChildren(); body.classList.remove("in-chat"); draw();
    } else if (next === "docs") {
      leaveChat?.(); leaveChat = null; chat = null;
      mode = "docs"; place(); showDoc(); draw(); void loadDocs();
    } else {
      mode = "chat"; const keep = channel; channel = null; openChannel(keep ?? (channels.kind === "ready" ? channels.value[0]?.room ?? null : null));
    }
  };

  const retry = (label: string, work: () => void) => h("div", { class: "card grp-problem" }, h("p", { class: "status" }, label), h("button", { type: "button", class: "quiet", onclick: work }, "Try again"));

  const draw = () => {
    if (mine !== run) return;
    offline.textContent = e.online ? "" : "You're offline. Messages will send when you're back.";
    if (e.keys.kind === "failed") { body.replaceChildren(problemScreen(e.keys, () => location.reload())); return; }
    if (groups.kind === "loading") { rail.replaceChildren(); pane.replaceChildren(status("Opening groups…")); chatPane.replaceChildren(); return; }
    if (groups.kind === "failed") { rail.replaceChildren(); pane.replaceChildren(retry("Couldn't load groups.", () => { groups = { kind: "loading" }; draw(); void loadGroups(); })); chatPane.replaceChildren(); return; }
    const list = groups.value;
    rail.replaceChildren(...list.map((g) => h("button", {
      type: "button", class: "grp-mark" + (g.room === current ? " on" : ""), "aria-label": g.name, title: g.name,
      ...(g.room === current ? { "aria-current": "true" } : {}), onclick: () => pick(g.room),
    }, initials(g.name))));
    const g = group();
    if (!g) { pane.replaceChildren(h("div", { class: "card empty" }, icon(GROUP_ICONS.people, 22), h("p", { class: "status" }, "No groups yet"))); chatPane.replaceChildren(); return; }
    const top = [h("h2", { class: "grp-name" }, g.name), h("p", { class: "chat-head-sub" }, icon(ICONS.lock, 12), "Encrypted · opened on this browser")];
    const behind = groups.trouble || (channels.kind === "ready" && channels.trouble) || g.hasUnreadable
      ? h("p", { class: "status small" }, "Some of this group couldn't be read yet.") : null;
    const seg = h("div", { class: "seg grp-seg", role: "tablist" }, ...(["chat", "docs", "ask"] as const).map((m) =>
      h("button", { type: "button", role: "tab", class: "quiet small-btn" + (mode === m ? " on" : ""), "aria-selected": mode === m ? "true" : "false", onclick: () => setMode(m) }, m === "chat" ? "Chat" : m === "docs" ? "Docs" : "Ask")));
    let rows: Node[];
    if (mode === "ask") {
      // Ask runs on the iPhone's own model, so the website only points there (agents mockup screen 26).
      const link = askCardLink(g.room);
      rows = [
        h("p", { class: "status small" }, "Private answers and approvals stay on your phone."),
        h("div", { class: "card grp-ask" },
          h("h3", {}, "Open Ask on your iPhone"),
          h("p", { class: "status" }, "Choose sources and ask your question there. Ask runs on your iPhone’s own model."),
          h("div", { class: "qr-wrap" }, qrElement(link, "Scan with your iPhone to open this group in Totality")),
          h("a", { class: "button-link", href: link }, "Open on iPhone")),
        h("div", { class: "card" },
          h("h3", {}, "Ask with sources"),
          h("p", { class: "status" }, `On your iPhone, open ${g.name}, then choose Agents and Ask with sources.`)),
        h("div", { class: "card" },
          h("h3", {}, "Group agents"),
          h("p", { class: "status" }, "Open Agents in your group to manage jobs. Review sharing permissions and approvals in Ask on your phone.")),
      ];
      pane.replaceChildren(...top, ...(behind ? [behind] : []), seg, ...rows);
      return;
    }
    if (mode === "docs") {
      const listed = docs.kind === "ready" ? docs.value.filter(listedDoc) : [];
      if (docs.kind === "loading") rows = [status("Opening documents…")];
      else if (docs.kind === "failed") rows = [retry("Couldn't load documents.", () => { docs = { kind: "loading" }; draw(); void loadDocs(); })];
      else if (!listed.length) rows = [h("div", { class: "card empty" }, icon(GROUP_ICONS.doc, 22), h("p", { class: "status" }, "No documents yet"))];
      else rows = [h("div", { class: "panel-title" }, "Documents"), ...listed.map((r) =>
        h("button", { type: "button", class: "chat-row grp-channel" + (r.doc.room === openDoc ? " on" : ""), ...(r.doc.room === openDoc ? { "aria-current": "true" } : {}), onclick: () => { openDoc = r.doc.room; place(); showDoc(); draw(); } },
          icon(r.status === "open" ? (r.kind === "list" ? GROUP_ICONS.list : r.kind === "database" ? GROUP_ICONS.table : GROUP_ICONS.doc) : ICONS.lock, 16),
          h("span", { class: "grow chat-title" }, r.status === "open" ? r.title : "Document")))];
      if (docs.kind === "ready" && docs.trouble) rows.unshift(h("p", { class: "status small" }, "Some documents couldn't be read yet."));
      pane.replaceChildren(...top, ...(behind ? [behind] : []), seg, ...rows);
      return;
    }
    if (channels.kind === "loading") rows = [status("Opening channels…")];
    else if (channels.kind === "failed") rows = [retry("Couldn't load channels.", () => { channels = { kind: "loading" }; void loadChannels(); })];
    else if (!channels.value.length) rows = [h("div", { class: "card empty" }, icon(GROUP_ICONS.hash, 22), h("p", { class: "status" }, "No channels yet"))];
    else rows = [h("div", { class: "panel-title" }, "Text"), ...channels.value.map((c) => {
      const unread = e.unread(c.room);
      return h("button", { type: "button", class: "chat-row grp-channel" + (c.room === channel ? " on" : "") + (unread ? " unread" : ""), onclick: () => openChannel(c.room), ...(c.room === channel ? { "aria-current": "true" } : {}) },
        icon(GROUP_ICONS.hash, 16), h("span", { class: "grow chat-title" }, c.name), unread ? h("span", { class: "grp-count", "aria-label": `${unread} unread` }, String(unread)) : null);
    })];
    pane.replaceChildren(...top, ...(behind ? [behind] : []), seg, ...rows);
    if (channel && !e.room(channel)) { openChannel(null); return; }
    chat?.draw();
  };

  unsubscribe = e.subscribe(draw);
  clock = setInterval(draw, 30_000);
  groupTimer = setInterval(() => { if (mine === run) void loadGroups(); }, 120_000);
  draw();
  void loadGroups();
}
