// The bot check for sign-up, sign-in and public forms (decision B11), with Cloudflare Turnstile.
//
// It lives on this address, not in the app or on the main website, so Cloudflare's script never runs beside
// anyone's keys or password. It hands back a short-lived pass and nothing else.
//
// The site key is public: it's in every page that shows the check. Empty means the check is off, and the
// app and website carry on without one.
const SITE_KEY = ""
const PARENT = "https://app.usetotality.com"

function tell(message) {
  // The iPhone app shows this page in its own web view; the website shows it in a frame.
  const phone = window.webkit?.messageHandlers?.check
  if (phone) phone.postMessage(message)
  else if (window.parent !== window) window.parent.postMessage({ check: message }, PARENT)
}

const failed = () => tell({ state: "failed" })

if (!SITE_KEY) {
  tell({ state: "off" })
} else {
  const asked = new URLSearchParams(location.search).get("for")
  const script = document.createElement("script")
  script.src = "https://challenges.cloudflare.com/turnstile/v0/api.js?render=explicit"
  script.onerror = failed
  script.onload = () => window.turnstile.render("#check", {
    sitekey: SITE_KEY,
    action: asked === "form" ? "form" : "account",
    appearance: "interaction-only",
    callback: (token) => tell({ state: "passed", token }),
    "before-interactive-callback": () => tell({ state: "asking" }),
    "error-callback": () => { failed(); return true },
    "unsupported-callback": failed,
  })
  document.head.append(script)
}
