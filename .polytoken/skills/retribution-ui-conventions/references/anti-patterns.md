# Anti-patterns for DCS Retribution UI (and what to do instead)

| Wrong | Right |
|---|---|
| New hex color picked for a button, label or panel | Exact values from `style-dcs.css`; if an approved frame needs a shade that does not exist, raise it with the user |
| New button variant with its own color | Reuse `btn-primary` / `btn-success` / `start-button` / `btn-buy` / `btn-sell` / `btn-danger` / `btn-accept` / `btn-info` |
| Mission category given a new color | Fixed pill colors per the token map; a new mission type is a user decision |
| `font-family` or a new font size in QSS | Qt system font; size scale 8/9/10/12/14/16/24 via the existing `QLabel[style=...]` names |
| Editing `style.css` or assuming it is active | Only `style-dcs.css` (DCS World) and `windows-style.css` (Vanilla) are loaded by the theme registry |
| Styling the Vanilla theme or restyling native widgets | Vanilla is intentionally native; QSS changes target DCS World only |
| Treating the calendar's #ff0000 or the editable combo's red border as "the look" | Both are suspected debug leftovers; flag them, fix only with approval |
| Paragraph explaining pydcs, sync, DCS or game internals | Delete it; if a consequence needs saying, one short line stating the real-world result |
| "Learn more" or info button that only explains the UI | Remove them |
| Restyling the disabled button's low contrast without being asked | The existing flat disabled look stays; report the concern instead of changing it |
| Restyling or reorganizing screens that were not part of the task | Smallest possible diff; mention any choice you had to make |
| Introducing a component library or styled-components in the map client | Plain CSS per component, following the existing files |
| Claiming a Qt visual change "looks right" without running the app | Run it if possible; otherwise report the check as unrun |
