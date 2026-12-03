# Totality — Design Tokens (PROVISIONAL)

**Status:** placeholders, not brand decisions. The owner's Figma file is the visual source of truth and
overrides everything here when it arrives (Brief §16, §17). Until then these exist so that no module is
ever written against hard-coded values.

These ship as `Sources/TotalityUI/Tokens.swift`, and `Tests/TotalityUITests/TokenTests.swift` checks the contrast rules on every surface in both modes.

## Principle

Mono glass (owner, 2026-12-02, replacing the neumorphic look; canvas
https://claude.ai/artifact/5J4jfuzhCraxnzM8feQc7E). Black, white and greys only. The background is
`Backdrop`: a soft mono diagonal from top left to bottom right with two wide, blurred bands of light at an
angle, like the first glass mockup but much lighter, so the glass has something to sit in front of
(owner: "monocolor with the diagonal gradient like the original glass mockup"). It's pinned to the screen,
so every view that shows the background shows the same gradient. Glass surfaces are `surface` at
`Glass.fill` (80%) in light and `Glass.darkFill` (55%) in dark, so it shows faintly through. Dark glass is thinner, with a fainter edge and a much softer shadow, so tiles sit on the backdrop instead of popping off it (owner, 2026-12-02). Cards and tiles are glass: a
slightly lighter fill, a soft sheen from the top-left, a one-pixel light edge, and one soft shadow below.
Content contrast comes from type and the single accent, which is the text colour itself.

Guardrail: **body text meets WCAG AA (4.5:1), large text 3:1** in both modes. Every ratio below was
computed. The look never wins over legibility.

## Colour

Two modes, Light and Dark. A person picks Light, Dark or Match iPhone in Settings → Appearance
(`ThemePickerView`). New installs start on Match iPhone. `ThemeStore` keeps the choice under
`app.theme`; an old Blush, Sky, Sage or Lilac choice opens as Light and Graphite as Dark.
`Theme.current` returns the palette in use, so every view that reads it redraws when it changes.

| Token | Light | Dark | Use |
|---|---|---|---|
| `bg` | `#ECECED` | `#0E0E0F` | the middle of the backdrop gradient |
| `backdropGlow` | `#FBFBFC` | `#2A2A2E` | the light end of the gradient and its bands |
| `backdropShade` | `#E2E2E5` | `#070708` | the deep end of the gradient |
| `surface` | `#FAFAFA` | `#1B1B1D` | glass cards, tiles, controls |
| `surfaceSunken` | `#E2E2E4` | `#161618` | a flat fill, never inset: progress tracks, placeholders, wells |
| `shadowLight` | `#FFFFFF` @ 95% | `#FFFFFF` @ 8% | the glass edge and sheen |
| `shadowDark` | `#000000` @ 8% | `#000000` @ 18% | the one soft shadow below |
| `textPrimary` | `#111111` (18.1:1) | `#F5F5F5` (15.8:1) | body, titles |
| `textSecondary` | `#55555A` (7.1:1) | `#B3B3B8` (8.2:1) | captions, metadata |
| `textTertiary` | `#6B6B70` (5.1:1) | `#8E8E93` (5.3:1) | placeholders, hints; bright enough to read |
| `accent` | `#111111` | `#F5F5F5` | the primary button fill, selection, links |
| `accentOn` | `#FFFFFF` | `#111111` | text on an accent fill (18.9:1) |
| `highlight` | `#DCDCDF` | `#2C2C30` | the sentence Listen is reading, the selection wash |
| `highlightStrong` | `#C6C6CB` | `#3E3E44` | the word Listen is reading |
| `danger` | `#B3261E` (6.3:1) | `#FF8A80` (7.5:1) | destructive, key-loss warnings |
| `success` | `#1E6F4C` (5.9:1) | `#7FD1A6` (9.5:1) | verified contact, synced |

Ratios are against `surface`. `TokenTests` checks every rule in both modes.

**Content tones** (`CoverTone`, `ContentTone`): the cover colours for books with no cover, and the red,
green and purple story backgrounds. They're content, like a photo, not UI, so the mono rule doesn't
cover them.

## Glass

`neumorphic(_:)` keeps its name and now draws glass (`NeumorphicSurface`):

- fill `surface`
- a sheen from `shadowLight` at `Glass.sheen` (35%) in the top-left fading to clear by the centre
- a `hairline` edge in `shadowLight`
- one shadow in `shadowDark`, straight down, soft; none for `.flat`

### No sunken look, anywhere

Still true (owner, 2026-11-15, issue 132). Nothing is inset, inner-shadowed or pressed in. Selected gets
the accent or `selectionWash`; a press gets a little scale or opacity (`TilePress`); text boxes use
`raisedField()`. `NoSunkenLookTests` fails the build on `neumorphic(.pressed`, `elevationPressed` or an
inner shadow in any source file.

## Radius

| Token | Value | Use |
|---|---|---|
| `radiusSm` | 10 | chips, badges, inline controls |
| `radiusMd` | 18 | cards, fields, sheets |
| `radiusLg` | 28 | large cards, feed cover cards |
| `radiusField` | 24 | text boxes and the composer: a capsule at one line, rounded as text grows |
| `radiusFull` | ∞ | module bubbles, avatars |

Generous radii are part of the glass read. Nothing in the app is square-cornered.

## Control sizes

`Metric` in `Tokens.swift`. Fixed sizes of the shared controls from the 2026-11-17 redesign.

| Token | Value | Use |
|---|---|---|
| `headerButton` | 44 | the raised round header button (`HeaderButton`) |
| `addButton` | 56 | the accent round + at the bottom right (`AddButton`) |
| `removeButton` | 26 | the minus on a tile while Home is edited |
| `ringStroke` | 7 | a `ProgressRing`'s track (`highlight`) and its accent arc |
| `selectionOutline` | 2 | the accent outline around the chosen tile while Home is edited |
| `tileGap` | 14 | the gap between Home's tiles, and a tile's inner padding |
| `tileBleed` | 6 | the inset of a full-bleed tile's pictures (Photos) |

## Spacing — 4pt base

`space1` 4 · `space2` 8 · `space3` 12 · `space4` 16 · `space5` 24 · `space6` 32 · `space7` 48 · `space8` 64 · `hairline` 1

`hairline` is for rules on a timeline, which sit in the surface in `surfaceSunken`. It isn't a border.

Default screen gutter is `space4` (16). Default stack gap is `space3` (12).

## Type

Geist for everything, with Geist Serif for large headings only (owner, 2026-12-02). Both are bundled
under `Sources/TotalityUI/Resources/Fonts` (SIL Open Font License, `OFL.txt` beside them) and registered
by `BundledFonts.register()` at launch. Every style scales with Dynamic Type through
`Font.custom(_:size:relativeTo:)`.

| Token | Face / size / weight | Use |
|---|---|---|
| `display` | Geist Serif 34 | the home greeting, module titles |
| `title` | Geist Serif 24 | screen titles, the reading screen's title |
| `headline` | Geist 17 / medium | card titles, section heads |
| `body` | Geist 17 | body text |
| `callout` | Geist 16 / medium | emphasised body, buttons |
| `caption` | Geist 13 | metadata, timestamps |
| `micro` | Geist 11 / medium | badges, counts |
| `number` | Geist 34 / light | big figures on tiles: times, temperatures, counts |
| `tileLabel` | Geist 12 / semibold | a tile's module label |
| `tileDetail` | Geist 12 | a tile's detail line |
| `tileRow` | Geist 15 | rows inside a tile |
| `code` | system monospaced | code |

Geist Serif has one weight, so it's never used below `title` or for bold text. Fixed-size text is a
review failure.

### Writing type

`WritingType` sets the Reader's writing page, and a doc exported as a PDF in the Doc layout uses the
same numbers, so the printout matches the page. The editor's stylesheet gets them as `--tl-*` variables.

| Token | Value | Use |
|---|---|---|
| `bodyScale` | 1.0625 × body | the page's body text |
| `lineHeight` | 1.6 | body lines |
| `headingLineHeight` | 1.3 | heading lines |
| `headingScales` | 1.75, 1.4, 1.2, 1.05, 1, 1 | headings 1 to 6, as multiples of body text |
| `headingSpace` | s4, s3, s2, 0, 0, 0 | space above headings 1 to 6 |
| `printSize` | 11 pt | body text on paper |

The essay, manuscript and thesis layouts follow their style guides instead: 12 point Times, double
spaced, with headings at the body's size.

## Motion

| Token | Duration | Curve | Use |
|---|---|---|---|
| `motionInstant` | 120 ms | easeOut | press feedback, toggles |
| `motionQuick` | 220 ms | spring(response 0.3, damping 0.8) | sheets, chips, list inserts |
| `motionStandard` | 320 ms | spring(response 0.4, damping 0.82) | navigation, bubble open |

One motion vocabulary. `matchedGeometryEffect` for bubble → module transitions. Honour
`accessibilityReduceMotion`.

## Icons

SF Symbols for system chrome; Lucide for the module bubbles — **pending the owner's decision**
(architecture proposal §11-E). One stroke weight either way. No emoji as icons, ever.

## Text boxes and toolbar icons

The owner chose one look for both on 2026-11-10 ("Yes, every module"): option A, the raised capsule.

- **Text boxes** use `raisedField()` from TotalityUI: `elevationRaised` on `surface`, `radiusField`
  corners, `space4` across and `space3` down, at least `space7` tall, no line around it. Paragraph
  boxes (a signature, a mail body, event notes) use `raisedField(.block)`, which has `radiusMd` corners.
  In a Form it clears the row's own background. Put it on the row when a field shares it with icons.
- **The chat composer** is one raised capsule (`radiusField`): a single + attach button on
  `surfaceSunken`, the message, and send, which fills with `accent` once there's text.
- **Toolbar icons** use `ToolbarIcon` (a button) or `ToolbarGlyph` (a menu's label): a filled SF Symbol
  in `textSecondary`, `callout` size, on a raised disc (`elevationSubtle`) `space6 + space1` across.
  Disabled ones are `textTertiary` on a flat disc. Text buttons such as Close and Done stay text.
- Search above a list is `SearchBox`, a raised field with a magnifying glass and a clear button, in
  place of the system search bar.
- System alerts keep the system's text field, which can't take this style.

## Rules for every module

1. Never hard-code a colour, radius, spacing value, duration, or font size. If a token is missing,
   propose adding one — do not inline a value.
2. All UI composes from `TotalityUI` components. Bespoke one-off styling is a review failure.
3. Empty, loading, and error states are designed, not left to default. They are checked before commit.
4. Every screen is checked on both platforms before a module is called done.
