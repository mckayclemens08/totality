// The website's Ask card (agents mockup screen 26). Ask runs on the iPhone, so the site only links there.

/** The link the iPhone app opens to show this group: `totality://open/groups?item=<room>`. */
export function askCardLink(room: string): string {
  return `totality://open/groups?item=${encodeURIComponent(room)}`;
}
