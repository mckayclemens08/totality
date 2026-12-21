// Decision B8: security & downtime alerting helper (push + email).
// Destination is SWITCHED OFF by default (ALERT_DESTINATION_ENABLED !== "true").
// Never logs alert bodies or secrets.

export function shouldSendAlert(env = process.env) {
  return env.ALERT_DESTINATION_ENABLED === "true";
}

export function buildSecurityAlert({ kind, service, summary, at = new Date().toISOString() }) {
  const allowedKinds = new Set(["server_down", "attack_sign", "rate_limit_spike", "auth_anomaly"]);
  if (!allowedKinds.has(kind)) throw new Error(`Unsupported alert kind: ${kind}`);
  if (!service || typeof service !== "string") throw new Error("Missing service name");
  if (!summary || typeof summary !== "string") throw new Error("Missing alert summary");
  return {
    kind,
    service: service.slice(0, 64),
    summary: summary.slice(0, 240),
    at,
    channels: ["push", "email"],
  };
}

export async function dispatchSecurityAlert(alert, { env = process.env, sendPush, sendEmail } = {}) {
  const payload = buildSecurityAlert(alert);
  if (!shouldSendAlert(env)) {
    return { sent: false, reason: "destination_disabled", payload };
  }
  const results = { push: false, email: false };
  const [pushOut, emailOut] = await Promise.allSettled([
    typeof sendPush === "function" ? sendPush(payload) : Promise.reject("skipped"),
    typeof sendEmail === "function" ? sendEmail(payload) : Promise.reject("skipped"),
  ]);
  results.push = pushOut.status === "fulfilled";
  results.email = emailOut.status === "fulfilled";
  return { sent: results.push || results.email, results, payload };
}
