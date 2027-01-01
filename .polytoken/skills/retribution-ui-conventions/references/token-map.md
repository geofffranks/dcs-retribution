# DCS Retribution token map

Derived from `resources/stylesheets/style-dcs.css` (theme "DCS World", default, icons `light`). The QSS file is the source of truth; if it changes, update this table. Token names are the ones used in the Figma library.

Theme registry: `qt_ui/liberation_theme.py` — THEMES 0=Vanilla (`windows-style.css`, native OS, no tokens), 1=DCS World.
Qt QSS has no CSS variables; tokens are raw hex values inside QSS rules.
Mapping convention: every Figma semantic token documents its QSS selector(s). The Figma web code syntax `var(--dcs-<name>)` is a handoff alias only, not defined in QSS or the map client; the QSS selector is the true source.

## Primitives collection "DCS Primitives" (mode "Value")

Ordered by increasing luminance within family (100 = darkest).

slate (dark blue-greys):
- slate/100 #14202B  (QListView bg, QToolButton:checked bg, tab borders)
- slate/200 #1D2731  (QTopPanel bg, menu-bar item selected, QComboBox/QSpinBox bg, tab hover, .tacan-edit bg)
- slate/300 #202C3A  (QTabBar::tab bg)
- slate/400 #2C3E4C  (QTabBar::tab selected bg)
- slate/500 #2D3E50  (QWidget/QLiberationWindow bg)
- slate/600 #3B4656  (QComboBox/QSpinBox/QLineEdit border)
- slate/700 #435466  (borders: QGroupBox, info-element, indicators; scrollbar and selected QMenu item bg; disabled combobox bg)
- slate/800 #465C74  (QLineEdit bg, combobox popup bg)
- slate/900 #4B5B74  (QHeaderView bg)
- slate/1000 #4E5760 (documented "dark grey" in palette comment)
- slate/1100 #536476 (QToolButton:hover bg)
- slate/1200 #5B626B (unselected tab text)
- slate/1300 #6C7B7F (QPushButton:hover)

grey (button greys + muted text):
- grey/100 #888888  (disabled text)
- grey/200 #85989D  (default button gradient stop 1)
- grey/300 #97A9A9  (default button border)
- grey/400 #A4B3B9  (default button gradient stop 0)
- grey/500 #B7C0C6  (secondary text; QGroupBox::title)
- grey/600 #D6D6D6  (disabled button bg)

blue:
- blue/100 #445299  (BARCAP/TARCAP/CAP label bg)
- blue/200 #48719D  (icon-plane / icon-armor label bg)
- blue/300 #3592C4  (selected-tab text, combo/spin hover border)
- blue/400 #43A6C6  (QConditionsWidget hover accent)

purple:
- purple/100 #7752BC (INTERCEPTION label bg)

green:
- green/100 #5C863F (success hover; gradient stop 1)
- green/200 #699245 (QCalendarWidget item view bg; documented green)
- green/300 #82A466 (success/accept/buy button bg; gradient stop 0)

red:
- red/100 #9E3232 (danger/sell bg)
- red/200 #AB2244 (CAS/BAI/ANTISHIP/STRIKE label bg)
- red/300 #D84545 (danger hover)

amber:
- amber/100 #AA7744 (SEAD label bg)
- amber/200 #CC8844 (DEAD label bg)

teal:
- teal/100 #329E9E (btn-info bg)
- teal/200 #45D8D8 (btn-info hover)

neutral:
- white/100 #FFFFFF (primary text)
- black/100 #000000 (mission label borders)

## Semantic collection "Color" (mode "DCS World", aliases → primitives)

Backgrounds:
- color/bg/window        → slate/500   (QWidget, QLiberationWindow)
- color/bg/panel         → slate/200   (QTopPanel, QComboBox, QSpinBox, selected menu-bar item, tab hover)
- color/bg/inset         → slate/100   (QListView, checked QToolButton)
- color/bg/tab           → slate/300   (QTabBar::tab)
- color/bg/tab-selected  → slate/400   (QTabBar::tab:selected)
- color/bg/field         → slate/800   (QLineEdit, combobox popup)
- color/bg/table-header  → slate/900   (QHeaderView::section)
- color/bg/hover         → slate/1100  (QToolButton:hover)
- color/bg/disabled      → grey/600    (QPushButton:disabled)
- color/bg/indicator-disabled → rgba(255,255,255,5%) — special; keep the literal in components.

Buttons:
- color/button/default        → grey/400  (gradient stop 0)
- color/button/default-end    → grey/200  (gradient stop 1)
- color/button/default-hover  → slate/1300
- color/button/success        → green/300
- color/button/success-hover  → green/100
- color/button/danger         → red/100
- color/button/danger-hover   → red/300
- color/button/info           → teal/100
- color/button/info-hover     → teal/200

Text:
- color/text/primary   → white/100
- color/text/secondary → grey/500   (QTopPanel text, QGroupBox::title, QCalendarWidget)
- color/text/link      → blue/300   (selected tab)
- color/text/disabled  → grey/100
- color/text/tab       → slate/1200 (unselected tab)

Borders:
- color/border/default → slate/700 (QGroupBox, info-element, checkbox indicator)
- color/border/field   → slate/600 (QComboBox, QSpinBox, QLineEdit)
- color/border/accent  → blue/300  (combo/spin hover border)
- color/border/button  → grey/300  (default button border)
- color/border/mission → black/100 (mission label border)

Accents:
- color/accent/hover   → blue/400 (QConditionsWidget:hover)
- color/accent/unit-bg → blue/200 (icon-plane/icon-armor bg)

Mission category fills:
- color/mission/air-cap       → blue/100
- color/mission/interception  → purple/100
- color/mission/strike        → red/200
- color/mission/dead          → amber/200
- color/mission/sead          → amber/100
- color/mission/calendar      → green/200

## Spacing

- spacing/xs = 2   (menu item margin steps, mission label padding, .comms padding)
- spacing/sm = 4   (menu item padding-y, combo/spin padding, header padding)
- spacing/md = 5   (QGroupBox margin/padding)
- spacing/lg = 6   (button padding, tab padding-y)
- spacing/xl = 10  (menu item padding-x, combo padding-x, tab padding-x)
- spacing/2xl = 20 (budget-label margin-right)
- spacing/3xl = 30 (start-button padding-x)

Radius:
- radius/button = 2 (all buttons: border-radius 2px)
- radius/menu-item = 2 (QMenuBar::item)

## Typography

Font family: Qt system default (Segoe UI on Windows; no font-family set in QSS). Figma uses Inter as a documented substitution.
Size scale (mirrors QLabel[style=...] names exactly):
- typography/size/text-xs = 8
- typography/size/weather = 9   (QWeatherWidget/IntelSummary labels)
- typography/size/text-sm = 10
- typography/size/text-md = 12  (also QTopPanel)
- typography/size/text-xl = 14
- typography/size/budget-label = 16
- typography/size/base-title = 24

Figma text styles (styles, not variables; QSS sets no font size for the group-box title or buttons, which use the Qt default):
- Label/text-xs      8px Regular
- Label/weather      9px Regular
- Label/text-sm      10px Regular
- Label/text-md      12px Regular
- Label/text-xl      14px Regular
- Title/budget-label 16px Regular
- Title/base-title   24px Regular
- Panel/top-panel    12px Bold (QTopPanel, color/text/secondary)
- Title/group-box    12px Bold (QGroupBox::title, weight 800, color/text/secondary)
- Button/default     12px Bold (btn-primary: bold + uppercase)
- Button/label       12px Regular

## Components (Qt → Figma mapping)

- Button (variants: default, primary, success, start, buy, sell, danger, accept, info, disabled; hover states where specified)
- Menu Bar Item (default, selected/pressed)
- Tool Button (default, checked, hover)
- Tab (unselected, hover, selected)
- Combo Box (closed, hover, disabled) + dropdown list item
- Spin Box, Line Edit (+ .tacan-edit variant)
- Check Box + indicator (unchecked, hover, checked, disabled)
- Group Box (fieldset w/ title), info-element, info-desc
- Table header section
- Mission label pills (BARCAP-family, INTERCEPTION, CAS-family, DEAD, SEAD)
- Unit chip (icon-plane 84px / icon-armor 64px)
- Scrollbar track

## Known stylesheet anomalies (not design intent)

- `QCalendarWidget { background-color:#ff0000; }` — leftover debug styling; flag before fixing.
- `QComboBox::editable { border:4px solid red; }` — leftover debug styling; flag before fixing.
