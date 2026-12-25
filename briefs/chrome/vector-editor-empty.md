---
briefId: chrome.vector-editor-empty
schemaVersion: 1
kind: chrome
title: Vector Editor — empty target
coversPreviews:
  - storyRef: { group: "Task App / Vector Symbols", name: "Empty Glyph", kind: vectorsymbol, index: 3 }
    backends: [web]
captureViewports:
  - { width: 1920, height: 1080, label: "wide" }
  - { width: 1440, height: 900, label: "laptop" }
reviewerSchemaVersion: 1
scoringDimensions:
  - { id: chrome, label: "Editor Chrome", weight: 1.0, scale: { min: 1, max: 10 } }
relatedBriefs: [chrome.vector-editor-with-symbol, chrome.vector-editor-carousel]
---


## What You're Reviewing

The IsoNim Vector Editor mounted with **no usage context** — i.e.
`vm.vectorEditorTarget` is set to `Empty Glyph`, the seeded vector
symbol that no story lists in `usesVectorSymbols`, so it has zero
usages across the workspace. (`Task Check Icon` has six usages and
drives `vector-editor-carousel.md`; `Task Filter Icon` has two and
drives `vector-editor-with-symbol.md`.) In this state the M-EVP-8 usage-context
companion panel is **hidden**; the canvas, tool palette, properties
panel, and layers panel fill the centre column.

This brief catches the visual baseline of the vector editor — the
canvas affordance the user lands on when they open a brand-new
vector symbol that has not yet been placed anywhere.

The screenshot tool drives the editor to this state by:

1. Opening the editor.
2. Expanding the Foundations section.
3. Expanding the `Task App / Vector Symbols` group.
4. Clicking the inline Edit affordance of the `Empty Glyph` row
   (`aria-label="Edit vector symbol Empty Glyph"`), which calls
   `vm.openVectorEditor(story)`.
5. Waiting for `[data-vector-editor="true"]` to be visible. The
   active view is then `evVectorEditor` and
   `vm.vectorEditorUsages.val.len == 0`.

Captured by `editor-screenshot.mjs` view `vector-editor-empty` at
viewports `wide` and `laptop`: files
`screenshots/vector-editor-empty-wide.png` and
`screenshots/vector-editor-empty-laptop.png`.

## Design Goals

- The vector editor's chrome (title + boolean ops + Export
  SVG) lives in its **own top toolbar** (shell chrome bar is hidden
  for `evVectorEditor` by `shell.nim`).
- Tool palette runs vertically on the left; properties panel sits
  vertically on the right; layers panel sits below the canvas.
- 16 × 16 px grid background on the canvas surface; rulers along
  the top + left edges.
- Single accent colour for the active tool / selected layer.
- Spacing on a 4 / 8 px rhythm; nothing cramped.

## Color Expectations

- Canvas surface: `bgBase` (deep gray) with subtle
  `borderFaint`-coloured grid lines every 16 px.
- Tool palette / properties / layers: `bgSidebar` surface, hairline
  borders between sections.
- Active tool button: accent background; inactive: transparent.
- No Save control: edits are written automatically. The toolbar
  carries the write state as `data-vector-source-stage` and
  `data-vector-pending-source-edits`.

## What is Expected on the Screenshot

### Top toolbar

- One `[data-vector-editor-toolbar="true"]` row at the top of the
  vector editor surface.
- A `[data-vector-editor-back="true"]` back button with
  `aria-label="Close vector editor"` on the left.
- A title node reading `Vector Editor`, followed by the open
  symbol's name, `— Empty Glyph`, in a dimmer colour.
- A `Toggle right sidebar` button (`aria-label="Toggle right
  sidebar"`).
- Boolean op buttons in document order, labelled `Union`, `Sub`,
  `Inter`, `Excl`, with `data-vector-action` values
  `boolean-unite`, `boolean-subtract`, `boolean-intersect` and
  `boolean-exclude`.
- On the right, a `100%` zoom readout and an accent `Export SVG`
  button.
- No Save button (saving is automatic); the toolbar carries
  `data-vector-source-stage` / `data-vector-pending-source-edits`.

### Tool palette (left column)

- A vertical column of tool buttons with `aria-label="Select <Tool>
  vector tool"`, in the `vectorTools()` order: Select, Pen,
  Pencil, Rectangle, Ellipse, Polygon, Star, Line, Text,
  Path Edit.
- The Select tool is active by default — its button carries the
  accent background.
- Below the tools: a "Toggle vector grid" toggle (`aria-label=
  "Toggle vector grid"`) and a "Toggle vector snap" toggle
  (`aria-label="Toggle vector snap"`).

### Canvas (centre)

- A scrollable canvas area with the 16 × 16 px grid background.
- A `[data-vector-adapter="fabric"]` host element of size
  720 × 420 px centred on the grid.
- Rulers along the top (20 px) and left (20 px).
- An artboard caption above the canvas reading
  `Artboard · 64 × 64 px · SVG Symbol`.
- A `[data-vector-action-row="true"]` row of 20 named action
  buttons above the canvas, in five clusters
  (`data-vector-action-cluster` 0–4) divided by hairlines:
  View `{ import-sample, zoom-in, zoom-out, pan-right }`,
  Fill+Stroke `{ set-fill, set-stroke }`,
  Object `{ duplicate, delete, group, ungroup, transform-selection }`,
  Path `{ move-segment, path-insert, path-delete-node,
  path-convert-smooth, path-handle-drag, path-nudge-right }`,
  History+Export `{ path-undo, path-redo, export }`. The clusters
  wrap within the column, so every action stays on screen.
- The artboard itself is empty: the symbol has no shapes, so
  nothing is drawn on it.

### Layers panel (below canvas)

- A `Layers` header (uppercase 10 px).
- No layer rows: the panel lists one row per shape the symbol draws,
  and `Empty Glyph` draws none. No element carries
  `aria-label="Select vector layer <Name>"`, and nothing is
  selected.
- In place of the rows, a muted note
  (`[data-vector-layers-empty="true"]`) reading `No layers. This
  symbol draws no shapes; draw one with a shape tool to add a
  layer.`

### Properties panel (right column)

- A 220 px-wide column with sections in this order:
  - **Transform** — five rows (X / Y / W / H / R) with monospaced
    values `0` / `0` / `64` / `64` / `0°`.
  - **Fill** — transparent swatch + muted label `No fill`, because
    the symbol has no shapes to fill. (A shape that states no fill
    would instead read `#000000 (default)`, SVG's initial fill.)
  - **Stroke** — transparent swatch + muted label `No stroke`. With
    no shape drawn with a stroke, the stroke is SVG's initial paint,
    `none` (https://www.w3.org/TR/SVG2/painting.html#StrokeProperty),
    not the accent colour.
  - Under Stroke, the **Width / Cap / Join** rows. A stroke that is
    not drawn has no width, cap or join, so each row shows a dimmed
    dash (`—`) in place of a value and carries
    `aria-disabled="true"`, with the title `No stroke is drawn, so
    it has no width, cap or join.`
  - **Accessibility** — Title + Description fields. They show the
    open symbol's name; the demo workspace supplies no content for
    `Empty Glyph`, so they read `Vector Symbol` and
    `Vector Symbol brand mark`.

### Usage-context panel (right of canvas)

- The `[data-vector-editor-usage-split="true"]` panel is **hidden**
  (`display: none`) because `vm.vectorEditorUsages.val.len == 0`.
- Neither `[data-vector-usage-layout="split"]` nor
  `[data-vector-usage-layout="carousel"]` should be visible.

## What to Evaluate

1. **Three-column balance** — tool palette (left) + canvas + props
   (right) + layers (bottom) feel proportioned. Canvas dominates.
2. **Active-tool affordance** — the active tool's accent background
   is clearly distinct from inactive peers.
3. **Grid + rulers** — visible without overwhelming the canvas
   content area.
4. **Boolean op row + action row** — the two rows of buttons above
   the canvas should not look like one wall of buttons; group them
   visually (or separate them with whitespace / a divider).
5. **Spacing** — 4 / 8 px rhythm across the palette, properties
   sections, and layers panel.
6. **No usage panel** — the right-side usage column must NOT show;
   if any usage-context UI is visible, that's a regression of the
   empty-state behaviour.

## How to Report

- Keep under 250 words.
- **First line:** `Expected elements: present` OR
  `Expected elements: missing-<X>` / `replaced-by-<Y>`.
- Lead with one-sentence aesthetic impression.
- List specific issues with selectors / data-vector-action names.
- End with **1–2 highest-priority fixes**.
- Rate 1–10.
- Call out specifically whether the **action-row + boolean-op row**
  feel like one wall or two grouped clusters.
