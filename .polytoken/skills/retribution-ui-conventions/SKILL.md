---
name: retribution-ui-conventions
description: "Rules for writing or changing any UI in DCS Retribution — Qt app windows, dialogs and widgets (PySide6 + QSS), or the React map client — so it stays consistent with the existing app and any explicitly approved Figma frames: sources of truth, tokens, themes, buttons, mission labels, copy, and proportionate verification. Use for every UI change, new window, restyle, or bug fix in this repo."
---

# DCS Retribution UI conventions

The Qt stylesheet and the existing client code describe how the app looks today. When you touch UI, **follow them; do not redesign**. Reuse the existing QSS variants, tokens and components, and make only the changes the task needs.

**Figma approval.** Only frames the operator has explicitly approved are authoritative, and only for the approved scope. Reproduce those faithfully. Every other frame or library page is a draft, not an implementation instruction; if you do not know that a frame is approved, treat it as a draft. Without an approved frame, use the nearest existing pattern, make the smallest change, and say in your final message what you chose and why.

Figma files: [design system library](https://www.figma.com/design/Yruj2glb2SyuZBKOnMlCeu?node-id=11-2), [Figma-to-code mapping](https://www.figma.com/design/Yruj2glb2SyuZBKOnMlCeu?node-id=11-35), [desktop app screens](https://www.figma.com/design/zV64Ytr6jAnwHe5MPnNqef), [map client screens](https://www.figma.com/design/5Pi6mfrcKLpH2H6GWj0KTI).

For new or structurally changed screens, also load `ui-design-principles` for broad design guidance. This repo-specific skill applies to every UI change and takes precedence where it is more specific.

## Sources of truth
1. **Qt look**: `resources/stylesheets/style-dcs.css` (theme "DCS World", the default). Colors are raw hex values inside QSS rules; Qt QSS has **no CSS variables**. The [token map](references/token-map.md) maps Figma tokens to QSS selectors — the selector is the source; the `var(--dcs-*)` names are handoff aliases only and do not work at runtime.
2. **Theme registry**: `qt_ui/liberation_theme.py`. Index 0 = Vanilla (`windows-style.css`, native OS widgets, essentially unstyled), 1 = DCS World (default). QSS changes only affect DCS World. Never restyle Vanilla, and never assume the app always looks themed.
3. **React map client**: `client/src/` uses plain CSS imported by each component (for example `LiberationMap.css`); there is no UI component library. Map layers (lines, circles, polygons) get their colors from react-leaflet props (`color`, `pathOptions`) in the `.tsx` files, not from CSS. Follow the neighbouring component and reuse its colors.
4. `resources/stylesheets/style.css` is legacy and is **not** loaded — `qt_ui/main.py` loads only the registry file. Do not treat it as the active stylesheet.

## Before you change any UI
1. **Look for an approved Figma frame** for the affected area and, if there is one, follow its structure, spacing and wording.
2. **Reuse an existing variant or component**: a `QPushButton[style="..."]` variant, a `QLabel[style="..."]` size, a group box, a table header. Never build a second version of one that exists.
3. **If no approved frame covers your case**, use the nearest existing pattern, make the smallest change, and say in your final message what you chose and why.
4. **Do not "improve" untouched UI.** No restyling, renaming, reordering or tidying outside the task. A diff that changes visuals nobody asked about is a bug.
5. Use the exact hex values and sizes already in `style-dcs.css` (Qt) or the neighbouring client code (map). **Never introduce a new color, font size or radius.**

## The rules

### 1. One styling mechanism per surface
- Qt app: looks live in `style-dcs.css`, using the existing selector patterns — `QPushButton[style="btn-..."]` for button variants (set with `widget.setProperty("style", ...)`), `QLabel[style="..."]` for text sizes and labels, plain widget selectors (`QTabBar::tab`, `QHeaderView::section`, …) for widgets. Do not paint a widget's look from Python code when the stylesheet already owns that widget's appearance. A few widgets set status colors from Python (for example the orange/red frequency warnings); keep those as they are.
- Map client: plain CSS in the component's own stylesheet file. No new component library, and no inline styles for anything that belongs in CSS (values computed at runtime and Leaflet layer props are fine).

### 2. Buttons: reuse the existing set
The stylesheet defines the existing button looks. Reuse them; do not add a new button color or shape.
- Default / `btn-primary`: grey gradient (#A4B3B9 → #85989D), 1px #97A9A9 border, hover #6C7B7F; the primary variant is bold + uppercase.
- `btn-success`, `start-button`, `btn-buy`, `btn-accept`: green #82A466, hover #5C863F.
- `btn-sell`, `btn-danger`: red #9E3232, hover #D84545. Money-losing or destructive actions use these.
- `btn-info`: teal #329E9E, hover #45D8D8, lowercase.

One primary action per view or dialog. Related actions share one row; do not scatter a single action.

### 3. Mission labels and unit chips are fixed
Mission-category pills have exact colors, a 1px black border and 2px/6px padding: BARCAP/TARCAP/CAP #445299, INTERCEPTION #7752BC, CAS/BAI/ANTISHIP/STRIKE #AB2244, DEAD #CC8844, SEAD #AA7744. Unit chips: maximum width `icon-plane` 84px, `icon-armor` 64px; background #48719D. Do not invent a category color; a genuinely new mission type is a design decision to raise with the user, not a hex to pick.

### 4. Typography
Only the existing size scale, which mirrors the `QLabel[style=...]` names: 8 (text-xs/small), 9 (weather), 10 (text-sm), 12 (text-md, top panel), 14 (text-xl), 16 (budget-label), 24 (base-title). The font is the Qt system default — never set `font-family` in QSS. The Figma files use Inter as a documented substitute for Segoe UI; that substitution exists only in Figma.

### 5. Disabled states
Follow the existing disabled styling: flat light-grey #D6D6D6 button background, #888888 label and checkbox text, white-5% checkbox indicator, #B7C0C6 on #435466 for combo boxes. Do not "fix" its contrast unasked, and do not copy disabled styling into hover or normal states.

### 6. Copy: say what the user needs, nothing about how the app works
- No explanatory text about internals — pydcs, sync, DCS, save files, game-state machines. Do not add paragraphs, banners or tooltips describing how the system works.
- Allowed: field labels; one short hint under a field only where people commonly get it wrong; validation errors that say how to fix; empty states ("No flights planned.").
- Buttons are verbs naming the outcome. No "Learn more" or info-only buttons.
- Do not add buttons, links or sections the task did not ask for.
- No emoji as icons.

### 7. Known stylesheet anomalies — do not reproduce
`style-dcs.css` contains two rules that look like leftover debug styling, not design intent: `QCalendarWidget { background-color:#ff0000; }` and `QComboBox::editable { border:4px solid red; }`. If a task touches either, flag it to the user and fix only with their approval.

### 8. Repo workflow
- User-facing UI changes get a line in `changelog.md` under the top version (per `AGENTS.md`).
- CI runs `black --check .`, `mypy game`, `mypy tests`, `pytest tests`; run them when you touch Python.
- Adversarial review in a fresh context before a PR, per `AGENTS.md`.

## Verification
Scale verification to the change; do not audit or exercise unrelated elements.
- **Qt app**: it is a DCS companion app — a full visual run may need a DCS install and a campaign. Verify what you can without it: the QSS selector matches a real widget or `style` attribute (grep the Python for it), the change cannot affect the Vanilla theme, and any Python touched passes the CI checks. If you could not run the app, say so plainly in your final message; never claim a visual change looks right without having run it.
- **Map client**: run the client tests (`npm test` in `client/`) and, where feasible, view the change in the dev server. Report unrun checks instead of skipping them silently.
- For a focused change, check the affected control and its changed states plus nearby regressions likely to be caused by the edit.

For a new or structurally changed screen, use the full checklist:
- [ ] Compared with the approved frame, if one covers this; otherwise with the nearest existing pattern, with the choice stated.
- [ ] No new colors, font sizes or radii beyond what an approved frame specifies.
- [ ] An existing button variant reused, not invented.
- [ ] Vanilla theme unaffected.
- [ ] No unrequested explanatory text, buttons or sections.
- [ ] `changelog.md` line added for user-facing changes.
- [ ] Unrun visual checks reported, not implied.

See the [token map](references/token-map.md) for the token ↔ QSS selector table and the [anti-patterns](references/anti-patterns.md) for wrong-versus-right examples.
