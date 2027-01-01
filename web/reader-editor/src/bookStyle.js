// The stylesheet laid over a book's own pages: Totality's size, page shape and colours.

/// `options.colours` holds the app's `bg`, `text`, `highlight` and `highlightStrong`. In light mode a book
/// keeps any colours of its own. In dark mode its words take the app's, because most books either say
/// nothing about colour or ask for black, and black on a near-black page can't be read.
export function bookStyle(options) {
  const pad = Number(options.pad) || 24;
  const scale = Math.max(0.5, Math.min(3, Number(options.scale) || 1));
  const colours = options.colours || {};
  const text = colours.text || "#111111";
  const dark = options.dark
    ? `
    body, body *:not(svg, svg *) { color: ${text} !important; background-color: transparent !important; }`
    : "";
  const marks = ["yellow", "blue", "pink", "green", "red", "purple"]
    .filter((name) => colours[`mark-${name}`])
    .map((name) => `::highlight(tl-mark-${name}) { background-color: ${colours[`mark-${name}`]}; color: ${colours.markText || "#111111"}; }`)
    .join("\n    ");
  return `
    ${marks}
    html { font-size: ${scale * 100}% !important; background: ${colours.bg || "#fff"}; color: ${text}; }${dark}
    html.tl-paged { height: 100vh; overflow: hidden; }
    html.tl-paged body { box-sizing: border-box; height: 100vh; margin: 0; padding: ${pad}px ${pad}px;
      column-width: calc(100vw - ${pad * 2}px); column-gap: ${pad * 2}px; column-fill: auto; }
    html.tl-scroll body { box-sizing: border-box; max-width: 42em; margin: 0 auto; padding: ${pad}px; }
    img, svg, video { max-width: 100%; height: auto; }
    html.tl-paged img, html.tl-paged svg { max-height: calc(100vh - ${pad * 2}px); object-fit: contain; break-inside: avoid; }
    ::highlight(tl-sentence) { background-color: ${colours.highlight || "#e8eefc"}; }
    ::highlight(tl-word) { background-color: ${colours.highlightStrong || "#c9d8fa"}; }
  `;
}
