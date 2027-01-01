---
name: "ui-design-principles"
description: "Apply core UI, form and dense-desktop design principles when designing or reviewing an interface, dialog, window, table or map screen in DCS Retribution (Qt app or React map client). Use for new or structurally changed screens and relevant design decisions; keep review proportionate to the change."
---

# UI design principles

Use this when designing a new or structurally changed screen in DCS Retribution, or when a relevant design decision needs broad UI guidance. For a focused change to an existing interface, review the affected area and likely nearby regressions rather than repeating a full-screen audit. When reviewing existing work, identify which principles are affected and propose specific fixes rather than general advice. Repo-specific rules (exact tokens, themes, components) live in `retribution-ui-conventions` and take precedence where they are more specific.

## 1. Core UI principles
- **Hierarchy.** Size, weight, color contrast and spacing should make the most important thing obvious first. One primary action per window or dialog.
- **Progressive disclosure.** The app already splits long processes into steps and tabs (new-game wizard, base-menu tabs, flight-creation tabs). Show only what the current step needs and show progress. Hide rarely used options until asked for.
- **Consistency.** Same control, same look, same behavior everywhere. Reuse one set of components, spacing and wording. Have a reason for every exception.
- **Contrast.** Make the critical action visually strong and safer or secondary actions muted. Destructive actions look different from primary ones.
- **Accessibility.** Keyboard use matters on desktop: every control reachable and operable by keyboard with a visible focus state. Never rely on color alone for status — mission categories pair their color with text; keep it that way. New color pairings keep text contrast at least 4.5:1 (3:1 for large text); existing theme variants are used as they are, so report a contrast concern instead of recoloring them.
- **Proximity.** Group related controls (group boxes / fieldsets) and keep risky actions (sell, delete, cancel) apart from frequent ones.
- **Alignment.** Use consistent edges and column alignment so dense tables and panels scan easily.

## 2. Dense desktop layouts
This is an information-dense desktop app: flight lists, base menus, stats charts and the map client show many rows and panels at once.
- Design for scanning: aligned columns, consistent row height, aligned numbers, headers visually distinct from data.
- Follow the alignment of the surrounding screen, which Qt sets in layout code (the stylesheet's `QLabel` `text-align` has no effect).
- Keep dialogs compact; put grouping in group boxes instead of growing the window.
- Show real states: empty lists, loading, disabled controls, hover states. The stylesheet already defines hover and disabled looks — reuse them.

## 3. Forms and inputs
- Ask only for what is needed. Remove or defer every field that is not essential.
- Choose the input that fits the answer: combo boxes for fixed choices (aircraft type, mission task, squadron), spin boxes for bounded numbers (flight size, frequency), line edits for genuinely open text (callsigns, tacan). Free text only when the answer is truly open.
- Group related fields under a clear group-box title and put them in a logical order. Break long forms into steps or tabs with a visible sense of progress, and let people go back without losing answers.
- Validate inline, near the field, in plain words that say how to fix it. Never clear entered data on error.
- One clear primary action per dialog. Label it with what happens ("Start", "Buy", "Accept"). Keep secondary actions visually quieter.
- Do not use dense, wide forms with large empty gaps; keep spacing tight and consistent.

## 4. Visual polish
- Use the small, deliberate palette and type scale from the token map. The DCS World theme colors are fixed; do not decorate outside them.
- Avoid oversized controls, heavy borders, gradients outside the existing button gradients, emoji as icons, stock phrases, and decoration that does not help comprehension.
- Use real content and realistic data. Show real states: empty, loading, error, success.
- Let content, not chrome, take the space. Remove wasted banners, duplicate links and repeated buttons.

## 5. Review checklist
For new or structurally changed screens, check: Is the primary action obvious? Is every control the right type? Are errors specific and inline? Is anything duplicated or inconsistent? Do new elements stay inside the token palette? Does the layout scan at normal desktop density? Is any key detail only shown by color?

For a focused change, check only principles implicated by the change and nearby regressions. When proposing changes, group them by principle, say what would change on which screen, and order them by user impact.
