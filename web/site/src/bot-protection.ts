// Decision B11: Cloudflare Turnstile and rate-limit helpers for sign-up, sign-in, and public forms.
// The Turnstile switch and site key live in the Cloudflare dashboard (owner-controlled).
// When no site key is configured, these helpers cleanly no-op without blocking users.

export type ProtectedAction = "sign_up" | "sign_in" | "public_form";

export function turnstileSiteKey(): string | null {
  const key = (globalThis as { __TOTALITY_TURNSTILE_SITE_KEY__?: unknown }).__TOTALITY_TURNSTILE_SITE_KEY__;
  return typeof key === "string" && key.trim().length > 0 ? key.trim() : null;
}

export function isBotProtectionEnabled(): boolean {
  return turnstileSiteKey() !== null;
}

export function attachTurnstileHeader(headers: Record<string, string>, token: string | null | undefined): Record<string, string> {
  if (!isBotProtectionEnabled() || !token || !token.trim()) return headers;
  return { ...headers, "CF-Turnstile-Response": token.trim() };
}

export function isRateLimitedStatus(status: number): boolean {
  return status === 429;
}

export function rateLimitMessage(action: ProtectedAction): string {
  switch (action) {
    case "sign_up": return "Too many sign-up tries. Wait a moment and try again.";
    case "sign_in": return "Too many sign-in tries. Wait a moment and try again.";
    case "public_form": return "Too many answers sent right now. Wait a moment and try again.";
  }
}
