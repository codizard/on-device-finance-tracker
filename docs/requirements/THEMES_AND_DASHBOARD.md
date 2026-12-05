# Requirements — Themes and a configurable Dashboard

> **Status 2026-10-24 — shipped:** Iteration A themes (6f4489c), Iteration B configurable Dashboard
> (c2d2342); decisions as built in `PRODUCT.md`. Still open: Home Screen widgets (§8, a later option).

Status: **approved for implementation** · 2026-10-12 · Author: feature PM (requirements only, no
code) · Reviewed: lead PM, 2026-10-12 (§10)
User request: "Add themes to the app — dark ones for example. See what other apps support. Then
make widgets on the homepage configurable."
Reading of "widgets on the homepage" (lead PM): the **Dashboard cards inside the app** (show, hide,
reorder). iOS Home Screen widgets (WidgetKit) are covered in §8 as a later option.

**Delivery: two iterations, each signed off and committed separately, A first.**
- **Iteration A — Themes:** THEME-1 … THEME-12 (includes the light-mode contrast fix).
- **Iteration B — Dashboard:** DASH-1 … DASH-12.

## 1. Problem and customer job

- **Themes.** The app already follows the iPhone's Light/Dark setting (it uses system colours), but
  the user can't choose a look for this app alone, and the only colour that is the app's own (the
  green accent `#1EA67A`, `Resources/Assets.xcassets/AccentColor`) has no dark or high-contrast
  variant. Job: "make the app comfortable to look at, especially in the evening when I log the
  day's spending, and make it feel like mine."
- **Dashboard.** The Dashboard is a fixed list of up to 8 cards. Not every household uses every
  card (e.g. no recurring bills, or a person who never scans receipts), and what matters most
  differs (net worth vs this month's spending). Job: "see the numbers I care about first, without
  scrolling past the ones I don't."

### What the code does today (facts the requirements build on)

| Order | Card (`DashboardView.swift`) | Shown when | Only way to reach…? |
|---|---|---|---|
| 0 | Welcome / "Add Transaction" | no transactions at all | — (empty state) |
| 1 | "N transactions to review" | `reviewCount > 0` | **Yes: the review queue is reachable only from this card** |
| 2 | Scan Receipt | always | No (the entry form has a "Scan Receipt" row under the amount) |
| 3 | Month (income / spending / net) | always | No (Transactions tab) |
| 4 | Spending vs last month | any transactions exist | — |
| 5 | Upcoming · next 14 days ("All recurring") | always (empty text if none) | No (More → Recurring) |
| 6 | Top spending ("Budgets") | always (empty text if none) | No (Budgets tab) |
| 7 | Accounts + net worth | always | No (More → Accounts) |

- The person filter (`@AppStorage("personFilter")`) is applied once to the snapshot; every card is
  computed for the accounts in view; the filter menu is in the toolbar (households only).
- `Color.accentColor` is read directly in 8 places (Dashboard scan icon, Reports charts, Bill
  calendar, Onboarding); `.tint` in others. Semantic colours are SwiftUI system colours:
  `.green` (income, under budget, spending down), `.red` (negative net/net worth, over budget,
  spending up), `.orange` (budget approaching), chart series green / red 75 % / blue.
- The lock/privacy cover (`AppLockWindow`) is a separate `UIWindow` at alert level, so it does
  **not** inherit SwiftUI modifiers set on `RootView`.
- Category colours are stored data (`CategoryRecord.colorHex`, 13 curated light-palette hexes).
  The receipt viewer forces dark (`ReceiptImageViews.swift`); receipt JPEGs have a white background.
- UserDefaults keys are pinned by GR-9 (`PinnedLocationsTests`); UI tests reset `@AppStorage` keys in
  `LaunchOptions.prepareDefaults()` on every in-memory launch.
- **Contrast defect (light mode, today):** WCAG 2.x ratios from the hex values — accent `#1EA67A`
  as link text ("All recurring", "Budgets") on white **3.1:1**; system green (income amounts) on
  white **2.2:1**; system red on white **3.6:1**; orange budget bar on white **2.2:1**. Body text
  needs 4.5:1, graphics 3:1. In dark mode the same colours mostly pass.

## 2. Research summary

| App | Light/Dark choice in app | True black | Accent / colour themes | Alt. icons | Dashboard customisation | Paid? |
|---|---|---|---|---|---|---|
| Monarch [1] | Yes ("Appearance", follows system or override) | No mention | No | Yes (icon appearance) | **Remove and reorder widgets (drag and drop); "Customize" button at the bottom of the mobile dashboard** | Subscription app |
| Copilot Money [2][3] | Not in listing/help | — | No | — | No: dashboard categories chosen automatically by budget use | Subscription |
| YNAB [4] | Dark interface (system) | — | No | — | Card vs list mode toggle; Hide Amounts | Subscription |
| Rocket Money [5] | Not in listing | — | No | — | No | Freemium |
| Spendee [6] | "Dark Mode" | — | No | — | Home Screen widgets | Freemium |
| Money Manager (Realbyte) [7] | "Styles" (user review) | — | Styles | Yes (review) | Home Screen widgets | Lite + paid |
| Mint (legacy) | — | — | — | — | — | Shut down in 2024; not researched |
| Things 3 [8] | Yes, incl. a **"Black"** appearance | Yes | Tinted icon/widgets follow iOS | Dark icon | — | One-time price |
| Ivory [9] | Light/dark, **high/low contrast** | Not stated | **11 accent colours** | 20+ icons | — | Subscription |
| Apollo [10] | Themes in Settings → **Appearance**; scheduled light/dark | — | Many themes (paid, later free) | 100+ icons (paid, later free) | — | Pro/Ultra |
| Apple HIG [11] | "Avoid offering an app-specific appearance setting" | — | Colours with light + dark variants; aim 4.5:1, 7:1 for small custom text | — | — | — |
| Apple Health / Fitness [12] | System only | — | — | — | **"Edit" on Summary: pin/unpin and reorder cards** | Free |

Take-aways:
1. Finance apps compete on data, not looks: most offer only system dark mode. Theme pickers (accent,
   black, many icons) come from "enthusiast" apps (Ivory, Apollo, Things) and are often paid there.
   Ours are free (tenet: free).
2. Apple advises against an app-only appearance switch; apps that add one still default to
   **System**. We follow both: default System, the override is an option.
3. Dashboard customisation where it exists is **show/hide + reorder** behind one Edit/Customize
   entry, with the edit control at the bottom of the screen (Monarch mobile, Apple Fitness). Sizes
   and presets are rare on phones.

Sources: [1] https://www.monarch.com/features/tracking and https://apps.apple.com/us/app/monarch-budget-track-money/id1459319842 ·
[2] https://apps.apple.com/us/app/copilot-track-budget-money/id1447330651 ·
[3] https://help.copilot.money/en/articles/10238054-dashboard-faq ·
[4] https://apps.apple.com/us/app/ynab/id1010865877 ·
[5] https://apps.apple.com/us/app/rocket-money-bills-budgets/id1130616675 ·
[6] https://apps.apple.com/us/app/spendee-budget-money-tracker/id635861140 ·
[7] https://apps.apple.com/us/app/money-manager-expense-budget/id560481810 ·
[8] https://apps.apple.com/us/app/things-3/id904237743 · [9] https://tapbots.com/ivory/ ·
[10] https://apps.apple.com/us/app/apollo-for-reddit/id979274575 ·
[11] https://developer.apple.com/design/human-interface-guidelines/dark-mode ·
[12] Apple iPhone User Guide, Health and Fitness chapters, https://support.apple.com/guide/iphone/
(Web search was blocked from this environment; findings come from the store listings and pages
above, fetched 2026-10-12. Monarch's help centre returned 403. The fetched HIG and Apple Support
pages came back without body text: the HIG quote and the Health/Fitness "Edit" behaviour are from
the author's knowledge of those pages — check them before quoting further.)

## 3. Scope

**Iteration A (Themes) — in**
- Settings → **Appearance** section: **Appearance** System (default) / Light / Dark, and **Accent
  colour** from 6 curated colours (today's green stays the default, in its contrast-safe form).
- One palette (`FinanceCore.ThemePalette`, §4.1) for every colour the app owns: accent and semantic
  colours, each with Light, Dark, Increased-Contrast Light and Increased-Contrast Dark values that
  pass contrast. This fixes today's light-mode contrast defect for everyone.

**Iteration B (Dashboard) — in**
- One **Edit Dashboard** button at the bottom of the Dashboard opens a sheet where each card can be
  shown/hidden and reordered, with **Reset to Default**.

**Out, and why**
| Item | Why not now |
|---|---|
| True black ("Black"/OLED) theme | iOS Dark already uses pure black for the base background; a black theme needs custom backgrounds on every List/Form/sheet, and system menus, pickers and dialogs would not follow — inconsistent, many screens to touch. Dark × 6 accents covers "dark ones". **First follow-up candidate.** |
| Own high-contrast theme | iOS **Increase Contrast** already exists; the palette honours it (one way to do a thing). |
| Alternate app icons | No icon artwork exists yet (backlog 1). iOS also shows a system alert on every icon change. After the icon ships. |
| Scheduled light/dark | iOS "Automatic" appearance does this; System covers it. |
| Card sizes, presets, new card types, per-person layouts | Lists don't need sizes; presets are a second way to do the same thing; one household layout keeps it simple. The person filter already changes what the cards show. |
| Theme/layout in backups or CSV | §6. |
| Home Screen widgets | §8 — later, own requirements doc. |

## 4. Iteration A — Themes

### 4.1 Palette (normative values)

`ThemePalette` lives in **FinanceCore** as plain values (hex strings and ids, Foundation only), so
THEME-6's WCAG test runs in FinanceCore on Linux. The app only maps hex → a dynamic
`UIColor`/`Color` (trait collection: user interface style × accessibility contrast). No colour
literal for an app-owned colour lives in a view.

"Text" values are used for text, tint, icons and chart marks. Columns: Light / Dark /
Increased-Contrast (IC) Light / IC Dark. Accent ids are stored values (pinned, §6).

| Token (id) | Light | Dark | IC Light | IC Dark |
|---|---|---|---|---|
| accent `green` (default) | `#177D5C` | `#1EA67A` | `#115D44` | `#26D19A` |
| accent `blue` | `#0040DD` | `#2B95FF` | `#003ED5` | `#7DBEFF` |
| accent `indigo` | `#5856D6` | `#8987FF` | `#3C39CF` | `#B4B2FF` |
| accent `purple` | `#8944AB` | `#C66DF3` | `#72388E` | `#DBA3F8` |
| accent `teal` | `#217989` | `#40C8E0` | `#185964` | `#40C8E0` |
| accent `graphite` | `#6C6C70` | `#AEAEB2` | `#505053` | `#B8B8BC` |
| positive (income, under budget, spending down, chart income) | `#217E38` | `#30D158` | `#195E2A` | `#38D35F` |
| negative (net/net worth < 0, over budget, spending up, chart expense) | `#DD0C00` | `#FF5B51` | `#A50900` | `#FF9E98` |
| warning (budget approaching) | `#A15E00` | `#FF9F0A` | `#784600` | `#FFA417` |

Chart "net" series uses the `blue` accent row (it is a series colour, not the user's accent).

Targets (computed, enforced by THEME-6): Light and IC Light values against white (`systemBackground`
/ `secondarySystemGroupedBackground`) and `#F2F2F7` (`systemGroupedBackground`); Dark and IC Dark
values against `#000000`, `#1C1C1E` and `#2C2C2E` (elevated sheets). Normal ≥ **4.5:1**; IC ≥ **7:1**.
Example: today's green `#1EA67A` (3.1:1 on white) becomes `#177D5C` (5.1:1 on white, 4.6:1 on
`#F2F2F7`); income green `#34C759` (2.2:1) becomes `#217E38` (5.1:1 / 4.6:1).

**Fills with a white glyph or label** (Dashboard scan tile, bill-calendar "today" circle,
`.borderedProminent` buttons, swipe-action backgrounds, category-editor selected swatch) use the
**Light** value (IC Light under Increase Contrast) in **every** appearance. Because that value is
≥ 4.5:1 against white, a white glyph on it is ≥ 4.5:1 (requirement: ≥ 3:1), in Light and Dark. (A
Dark text value such as `#2B95FF` would give white only ~3:1 — not used for fills.)

Accent set rationale: no red (means negative / over budget), no yellow (fails contrast), no orange
(it is the budget "approaching" colour). Teal replaces the draft's Orange.

### 4.2 Requirements

| ID | Requirement | Acceptance |
|---|---|---|
| THEME-1 | Settings has an "Appearance" section (above "Household") with a picker **Appearance**: System, Light, Dark. Default **System**. | UI: open Settings; `settings.appearance` exists and reads "System" on a fresh install. |
| THEME-2 | The choice applies at once, without relaunch, to every screen, tab, sheet, full-screen cover, menu, confirmation dialog and alert, UIKit-presented UI (`fileExporter`/`fileImporter`, share sheet, photo picker), and to the **lock and privacy cover window**. Choosing System returns to the iPhone's setting at once. The chosen accent reaches the same places. | UI (simulator in Light): pick Dark → pixel sample of the Settings background is dark; open the Add sheet → dark; open Import/Export → Restore picker → dark; pick System → light again. UI: Dark chosen, app lock on (or privacy cover via inactive) → cover screenshot is dark. |
| THEME-3 | The choice survives relaunch. | Unit: writing the choice stores `"dark"` under key `appearance` and reading it back gives Dark; an unknown value reads as System. UI: launch with DEBUG-only `-UITestKeepPreferences` (skips the preference reset in `prepareDefaults()`; the store is still in-memory) → pick Dark, terminate, relaunch with the same argument → still Dark. |
| THEME-4 | **Accent colour** picker with the 6 accents of §4.1 (Green, Blue, Indigo, Purple, Teal, Graphite). Each row shows a swatch **and the name**; the selected one has a checkmark; VoiceOver reads "Blue, selected". | UI: `settings.accent.<id>` rows exist; tapping Blue marks it selected (accessibility value). |
| THEME-5 | Every app-owned colour comes from `ThemePalette`: tint, the 8 `Color.accentColor` uses, semantic colours (`SignedAmountText`, Dashboard net/movers, `BudgetStatusStyle`, chart series), lock-cover button. | Static check in `verify.sh`: no `Color.accentColor`, `.green`, `.red`, `.orange`, `.blue` (as colour) in `App/Sources` outside the theme mapping file (allow-list with reasons). Screenshots reviewed in Light and Dark for each accent. |
| THEME-6 | **Contrast in every combination, no exceptions:** each palette value meets §4.1's targets for its appearance (text ≥ 4.5:1, IC ≥ 7:1); each fill value gives a white glyph ≥ 3:1. | FinanceCore unit test (Linux): WCAG 2.x contrast function over every token × appearance × background; a palette edit that breaks a target fails the gate. Negative control: set `green` Light back to `#1EA67A` → test fails. |
| THEME-7 | Colour is never the only signal (unchanged rule): signs/arrows/text stay with every coloured amount, budget status and chart series; category rows keep icon + name. | Existing UI tests keep passing; reviewer checks screenshots. |
| THEME-8 | Category colours are **never rewritten** in the store. If a stored category colour is under 3:1 against the card background of the current appearance, the icon/slice is drawn with a contrast-safe variant at render time only (the mapping lives in FinanceCore). | FinanceCore unit: the mapping returns ≥ 3:1 for each of the 13 curated hexes on white and on `#1C1C1E` (Indigo is 3.0:1 there today); schema tripwire unchanged. |
| THEME-9 | Receipt images are shown unchanged in every theme (no dimming or inversion); the full-screen viewer stays dark. | Screenshot review. |
| THEME-10 | Dynamic Type and VoiceOver: the Appearance section works at Accessibility XL (labels wrap, nothing truncated); every control has a label and value. | UI test at `-UIPreferredContentSizeCategoryName UICTContentSizeCategoryAccessibilityXL`. |
| THEME-11 | With no choice made (fresh install or upgrade), the app looks as today **except** the contrast-safe palette values: in Light, the accent (`#1EA67A` → `#177D5C`), positive/income green, negative red and warning orange; in both appearances, white-glyph fills use the Light value. Nothing else changes. | Screenshot comparison of Dashboard, Budgets, Reports vs the current build (sample data), reviewed by sign-off. |
| THEME-12 | `PRIVACY.md` lists the new UserDefaults keys; `PRODUCT.md` logs the decisions in §10. | Sign-off checks docs. |

**Implementation note for THEME-2 (expected mechanism, not a requirement):** apply the appearance
by setting `overrideUserInterfaceStyle` (`.unspecified` / `.light` / `.dark`) and `tintColor` on
**every `UIWindow` of the scene**, including `AppLockWindow`'s window when it is created or updated.
UIKit-presented controllers and SwiftUI sheets inherit from their window, and the separate lock
window is covered. Do not rely on SwiftUI `.preferredColorScheme` alone: it does not reach
`AppLockWindow`, and going from an explicit scheme back to `nil` (System) has been unreliable in
practice. SwiftUI `.tint(...)` on `RootView` and on the lock overlay's root carries the accent to
SwiftUI controls. Mature iOS 13+ APIs; no iOS 18 API.

## 5. Iteration B — Dashboard

Card ids are exact pinned values (§6): `review`, `scanReceipt`, `month`, `comparison`,
`upcoming`, `topCategories`, `accounts`, + `investments` (PORT-19). The welcome empty state is not a card.

| ID | Requirement | Acceptance |
|---|---|---|
| DASH-1 | The last row of the Dashboard is a plain **Edit Dashboard** button (`dashboard.edit`). It is the only entry point (not also in Settings or the toolbar). | UI: scroll to bottom, button exists; Settings has no Dashboard row. |
| DASH-2 | It opens a sheet "Edit Dashboard" listing every card by its plain name, in the current order, each with a **Show** toggle (`dashboardEdit.toggle.<id>`) and a reorder handle (List edit mode). Done closes it; changes apply as they are made. | UI: toggle off "Spending vs last month", Done → section `dashboard.card.comparison` absent. |
| DASH-3 | Reordering works by drag **and** by VoiceOver/Switch Control: each row has accessibility actions "Move up" / "Move down". | UI: perform "Move up" on Accounts until first movable → Dashboard shows Accounts right after any review card. |
| DASH-4 | **Reset to Default** (`dashboardEdit.reset`) restores the default order with every card shown, after one confirmation. | UI: change order, reset, confirm → order equals default. |
| DASH-5 | The **review card cannot be hidden and stays first**: it is the only path to the review queue ("nothing that matters hidden"). The editor shows it as a fixed row: "To review — always shown when something needs a check". Every other card is hideable, **including Scan Receipt**: the entry form (Add tab) keeps its "Scan Receipt" row directly under the amount, so the fast receipt path (one tap to scan, one to save from the form) still exists; the other cards' destinations stay reachable from tabs and More. | UI: no toggle/handle for `review`; with sample data needing review it is the first card whatever the order. UI: hide Scan Receipt → card gone; Add tab → `entry.scanReceipt` present. |
| DASH-6 | Conditional cards keep their condition: a shown `comparison` still appears only when transactions exist, `review` only when count > 0. The editor lists `comparison` anyway, with a caption ("Shows once you have transactions"). | UI with empty store: comparison absent although shown in the editor. |
| DASH-7 | When the store has no transactions, the welcome empty state is shown first, regardless of layout. | UI: empty store → welcome first. |
| DASH-8 | If every hideable card is hidden, the Dashboard shows one calm line "All cards are hidden." plus the Edit Dashboard button ("All other cards are hidden." when the review card shows; lead PM 2026-10-16). | UI. |
| DASH-9 | One layout for the household: switching the person filter never changes which cards show or their order, only their content (headers keep "· Sam" labels). The filter menu is not part of the layout. | UI: hide Upcoming, switch to the partner → still hidden; Accounts header "Accounts · <name>". |
| DASH-10 | Default layout = today's order, all shown. An existing user sees no change until they edit. | UI screenshot comparison vs the Iteration A build. |
| DASH-11 | Layout logic lives in FinanceCore (`DashboardLayout`): resolve(stored, knownIds) → ordered visible cards. Rules: unknown ids are ignored on read; a known id missing from storage (a card added in a later version) is inserted at its default position, **shown**; duplicates → first wins; `review` is forced first and shown; undecodable data → default layout, and the stored value is **not overwritten** until the user edits; writing keeps unknown entries in place (a downgrade then upgrade loses nothing). | FinanceCore unit tests for each rule (Linux). |
| DASH-12 | The editor works at Accessibility XL and with VoiceOver (names read, toggle state "On/Off", fixed review row explained). | UI at Accessibility XL. |

## 6. Data and storage decision

**Decision: UserDefaults via `@AppStorage`; no SwiftData change; not in backups or CSV.**

Exact pinned values (GR-9 — never renamed; add to `PinnedLocationsTests`):

| What | Pinned value |
|---|---|
| UserDefaults key, appearance | `appearance` → `"system"` / `"light"` / `"dark"` (absent = system) — Iteration A |
| UserDefaults key, accent | `accentColor` → `"green"` / `"blue"` / `"indigo"` / `"purple"` / `"teal"` / `"graphite"` (absent = green) — Iteration A |
| UserDefaults key, layout | `dashboardLayout` → JSON array, e.g. `[{"id":"month","shown":true},…]` (absent = default) — Iteration B |
| Dashboard card ids | `review`, `scanReceipt`, `month`, `comparison`, `upcoming`, `topCategories`, `accounts`, + `investments` (PORT-19) — Iteration B |

Why: these are display preferences of one device, like `personFilter`. A SwiftData property would
trip GR-2 and need a new migration fixture and manifest work for no user benefit. Putting them in
`backup.json` would widen restore's scope (restore would write UserDefaults) and add golden-file
work (GR-6); losing a theme on a new phone costs one tap. (Older apps ignore unknown `settings`
keys, so this could be added later without a schemaVersion bump.) CSV carries transactions only.

Rules:
- Unknown or invalid raw values read as the default; the app never rewrites a key it did not
  understand (DASH-11 for the layout). Ids are never reused for a different meaning.
- **Upgrade:** keys absent → defaults (THEME-11, DASH-10).
- **Restore of any backup (v1 or v2):** preferences are untouched; restore neither reads nor
  writes them. **Erase all data:** preferences are kept (as the other UserDefaults keys today).
- **Removed card in a future version:** its id is ignored on read and kept on write (DASH-11).
- **Guardrails:** pinning edits a guardrail test, so the Guardrails PM reviews each iteration's
  `PinnedLocationsTests` change. Otherwise no gate impact (no schema, no backup format, no deletes).
- **Tests:** `LaunchOptions.prepareDefaults()` removes these keys on in-memory launches unless
  `-UITestKeepPreferences` (DEBUG only, documented in `LaunchOptions` and `AGENT_GUIDE.md`) is
  present. Tests change preferences through the UI, never via `-key value` arguments.

## 7. Edge cases

- **Partner/person filter:** DASH-9. The filter label in the toolbar stays visible, so a reordered
  layout can't make one person's numbers read as everyone's.
- **Empty states:** Upcoming and Top spending keep their "Nothing due…"/"No spending yet" text when
  shown; hiding them is the user's choice.
- **Conditional cards:** DASH-5/6/7. A card whose condition is false takes no space.
- **Charts in dark:** series use the palette's positive / negative / blue rows (THEME-5); legends
  keep names (THEME-7). Category pie slices use THEME-8's render variant, so slice and legend match.
- **Category icons in dark:** the 18 %-opacity circle plus coloured glyph is checked under THEME-8.
- **App lock and privacy cover:** separate window → gets the appearance and accent explicitly
  (THEME-2). It stays fully opaque in every theme; the app-switcher snapshot never shows content.
- **Launch screen:** `UILaunchScreen` follows the iPhone's setting, not the app's; a user on Dark
  with a light iPhone sees a brief light launch frame. Accepted (iOS limitation).
- **Receipts:** THEME-9. The capture screen's dark overlay is unchanged.
- **Sheets and system UI:** THEME-2. The camera is always dark (system).
- **Edit sheet open when the app locks:** the lock window covers it (existing behaviour).
- **Restore/erase while on a pushed Dashboard screen:** `RootView` rebuilds the stack; the layout is
  not data and survives.

## 8. Later: iOS Home Screen widgets (WidgetKit) — own requirements doc

What it would take: a widget extension (WidgetKit; iOS 17 interactive widgets via App Intents —
mature, allowed), plus an **App Group** so the extension can read data.

| Concern | Implication |
|---|---|
| Tenets | Local only is kept (no network). Zero dependencies kept. |
| Data safety | Moving the SwiftData store into the App Group container **moves where data lives** — a GR-9 break and the riskiest kind of migration. Do **not** do that. Instead the app writes a small read-only snapshot (totals only) to the App Group after each save; the widget never opens the store. |
| Privacy | A widget shows amounts on the Home and Lock Screen **without Face ID**, bypassing App Lock. With App Lock on, widgets show no amounts (or use `privacySensitive` redaction on a locked device). |
| Value | Highest-value, lowest-risk widget is an amount-free **"Add expense / Scan receipt"** launcher. |

## 9. Decisions (closed — see §10)

1. Black/OLED theme: out of v1; first follow-up candidate.
2. Light-mode contrast fix: yes, for everyone, in Iteration A (THEME-6 with no exception, THEME-11).
3. Theme and layout in backups: no.
4. Home Screen widgets: later, own requirements doc, starting with the amount-free launcher.

## 10. Lead PM review 2026-10-12

The user delegated product calls to the lead PM. Decided:
- **Black/OLED out of v1.** iOS Dark is already black at the base; a custom black theme touches
  every screen and system UI would not follow. Dark × 6 accents answers "dark ones".
- **Contrast fix for everyone, in v1.** Accessibility is a UX principle; text below 4.5:1 is a
  defect, not a style. The only default-look change is the contrast-safe palette (THEME-11).
- **No backups / CSV** for preferences (§6). **Widgets later**, own doc (§8).
- **Two iterations**, A (Themes) then B (Dashboard), each signed off and committed separately.
- Palette in FinanceCore (`ThemePalette`) so the contrast test runs on Linux; THEME-3 relaunch
  test via `-UITestKeepPreferences`; THEME-2 mechanism named (window `overrideUserInterfaceStyle`);
  Scan Receipt card hideable (DASH-5); card ids and keys pinned (§6).

Feature-PM notes on this revision: making THEME-6 exception-free also requires contrast-safe
**red** and **orange** in Light (system red is 3.6:1, the orange bar 2.2:1), so THEME-11 lists them
with the greens. Orange was dropped as an accent (it is the budget-warning colour) and replaced by
Teal. Fills use the Light value in every appearance, which slightly darkens the Dashboard scan tile
in Dark too.
