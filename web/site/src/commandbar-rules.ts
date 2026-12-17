// What the command bar shows for a query: titles that start with it first, then ones that contain it,
// then ones whose words each appear. Case and accents don't matter. Pure, so tests can build it alone.
export interface Hit { title: string; detail: string; href: string }

const fold = (s: string): string => s.normalize("NFKD").replace(/\p{M}/gu, "").toLowerCase();

export function rank(hits: readonly Hit[], query: string, most = 20): Hit[] {
  const q = fold(query.trim());
  if (!q) return [];
  const words = q.split(/\s+/);
  const scored: { hit: Hit; score: number }[] = [];
  for (const hit of hits) {
    const t = fold(hit.title);
    const score = t.startsWith(q) ? 0 : t.includes(q) ? 1 : words.every((w) => t.includes(w)) ? 2 : -1;
    if (score >= 0) scored.push({ hit, score });
  }
  scored.sort((a, b) => a.score - b.score || a.hit.title.length - b.hit.title.length || a.hit.title.localeCompare(b.hit.title));
  return scored.slice(0, most).map((s) => s.hit);
}

/** Moves the highlighted row with the arrow keys, wrapping at either end. */
export function step(at: number, count: number, by: 1 | -1): number {
  if (count === 0) return -1;
  return ((at < 0 ? (by === 1 ? -1 : 0) : at) + by + count) % count;
}
