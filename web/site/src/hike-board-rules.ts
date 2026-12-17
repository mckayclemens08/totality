// Pure helpers for the public "Fastest up" board, kept apart so tests can build them alone.
// The address carries the OpenStreetMap ID and a readable slug for the heading: /hiking/way-123/mount-sanitas
const route = /^\/hiking\/(way|relation)-([0-9]{1,15})(?:\/([a-z0-9-]{1,80}))?\/?$/;

export function parseBoardPath(path: string): { ref: string; title: string } | null {
  const m = route.exec(path);
  if (!m?.[1] || !m[2]) return null;
  const words = (m[3] ?? "").split("-").filter(Boolean);
  const title = words.length ? words.map((w) => w[0]!.toUpperCase() + w.slice(1)).join(" ") : "Trail board";
  return { ref: `osm:${m[1]}/${m[2]}`, title };
}

/** The current season, as the server names it: a calendar quarter in UTC. */
export function currentSeason(now: Date): string {
  return `${now.getUTCFullYear()}-Q${Math.floor(now.getUTCMonth() / 3) + 1}`;
}

export function clock(seconds: number): string {
  const s = Math.max(0, Math.round(seconds));
  const hours = Math.floor(s / 3600), minutes = Math.floor((s % 3600) / 60), rest = s % 60;
  const two = (n: number) => String(n).padStart(2, "0");
  return hours > 0 ? `${hours}:${two(minutes)}:${two(rest)}` : `${minutes}:${two(rest)}`;
}

