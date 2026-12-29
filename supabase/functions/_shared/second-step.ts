// Whether a sign-in got past the account's second step (docs/two-factor-security.md). Only for a token and
// user that Supabase's /auth/v1/user has just accepted together: that call checks the signature and that the
// session is live, and lists the account's authenticators in its answer.
export interface AuthUser { id: string; factors?: { id: string; status?: string }[] }

/** On every answer from a function that refuses password-only sign-ins, so two-factor-reset can tell the
 *  version that does is the one running. */
export const SECOND_STEP_HEADER = "X-Second-Step";

function claims(authorization: string): Record<string, unknown> {
  try {
    const part = authorization.split(".")[1].replaceAll("-", "+").replaceAll("_", "/");
    const read = JSON.parse(atob(part)) as unknown;
    return typeof read === "object" && read !== null ? read as Record<string, unknown> : {};
  } catch { return {}; }
}

export function passedSecondStep(user: AuthUser, authorization: string): boolean {
  return !user.factors?.some((f) => f?.status === "verified") || claims(authorization).aal === "aal2";
}

export function sessionID(authorization: string): string | null {
  const id = claims(authorization).session_id;
  return typeof id === "string" && /^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/.test(id) ? id : null;
}

/** True when the verified token contains a TOTP authentication entry from the last five minutes. */
export function hasFreshTotp(authorization: string, nowSeconds = Date.now() / 1000): boolean {
  const amr = claims(authorization).amr;
  if (!Array.isArray(amr)) return false;
  return amr.some((entry) => {
    if (typeof entry !== "object" || entry === null) return false;
    const item = entry as { method?: unknown; timestamp?: unknown };
    return item.method === "totp" && typeof item.timestamp === "number" && item.timestamp > nowSeconds - 300;
  });
}
