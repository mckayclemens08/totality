import { h } from "./dom";

// The bot check for signing in and answering public forms (decision B11). It's a page on another address
// in a small frame, so Cloudflare's script never runs where this site keeps keys. See web/invite/site/check.js.
const ORIGIN = "https://invite.usetotality.com";
/** How long the check may take to say anything before the person carries on without a pass. */
const PATIENCE = 8_000;

export type Purpose = "account" | "form";
export type CheckAnswer = { state: "off" | "failed" | "asking" } | { state: "passed"; token: string };

/** The check page's message, or nothing if it's from anywhere else or makes no sense. */
export function checkAnswer(origin: string, data: unknown): CheckAnswer | undefined {
  if (origin !== ORIGIN || typeof data !== "object" || data === null) return undefined;
  const said = (data as { check?: unknown }).check as { state?: unknown; token?: unknown } | undefined;
  if (said?.state === "passed" && typeof said.token === "string" && said.token.length > 0 && said.token.length <= 2_048) {
    return { state: "passed", token: said.token };
  }
  return said?.state === "off" || said?.state === "failed" || said?.state === "asking" ? { state: said.state } : undefined;
}

/** Runs the check under `place` and gives back a single-use pass, or nothing when the check is off or
 *  couldn't run. The server decides whether a pass is needed. */
export function botCheck(place: HTMLElement, purpose: Purpose): Promise<string | undefined> {
  return new Promise((resolve) => {
    const frame = h("iframe", { src: `${ORIGIN}/check?for=${purpose}`, title: "Checking you’re a person", class: "bot-check", referrerpolicy: "no-referrer" }) as HTMLIFrameElement;
    const finish = (pass?: string): void => {
      clearTimeout(timer);
      removeEventListener("message", hear);
      frame.remove();
      resolve(pass);
    };
    const hear = (event: MessageEvent): void => {
      if (event.source !== frame.contentWindow) return;
      const answer = checkAnswer(event.origin, event.data);
      if (!answer) return;
      if (answer.state === "asking") { clearTimeout(timer); frame.classList.add("asking"); return; }
      finish(answer.state === "passed" ? answer.token : undefined);
    };
    const timer = setTimeout(() => finish(), PATIENCE);
    addEventListener("message", hear);
    place.append(frame);
  });
}
