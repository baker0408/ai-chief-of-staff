# Kubota Prototypes — Design System & Page Specs

> **Purpose.** The reusable brand + design reference for Kubota demos, plus the build spec for two self-contained, **full-bleed responsive** HTML homepages: a **Consumer Parts & Accessories** site and a **Dealer Portal**. They should open and read as real, live websites — no mock browser chrome, full viewport width, responsive down to mobile. Future Kubota demos should reference this file rather than re-deriving the brand.
>
> *Created 2026-12-10. Brand values captured from a kubotausa.com screenshot — see "Confirm with real assets."*

---

## 1. Intent & Why

Kubota wants to show two distinct digital experiences for two very different audiences, both unmistakably Kubota:

- **Consumers** who own Kubota equipment and need to find and buy the right replacement parts and accessories — fast, with confidence they fit.
- **Dealers** who run a business with Kubota: stocking parts, configuring whole-goods orders (tractors, mowers, etc.), and watching the health of their Kubota relationship.

These are **story prototypes** — a single homepage each, enough to narrate a vision. They must feel like real, live sites: if you sent someone the file, they'd think they landed on an actual responsive website. Depth, real data, and working flows are explicitly out of scope.

### Goals
- Two homepages that look modern, polished, and on-brand with Kubota.
- **Full-bleed responsive sites** that fill the viewport and reflow cleanly from desktop → tablet → mobile — not mock images floating in a fake browser window.
- Clearly different look & feel per persona (retail storefront vs. operations cockpit) while sharing one brand system.
- Consumer site tells the **My Garage** and **dealer locator** stories visibly.
- Dealer site tells the **stock reorder**, **whole-goods configuration**, and **relationship/dashboard** stories visibly.
- A `design.md` (this file) reusable for future demos.

### Non-goals
- No multi-page navigation, routing, or working links.
- No backend, auth, cart, search, or real catalog/data.
- No build tooling, frameworks, or dependencies.

### Anti-goals (would make this a failure even if it "works")
- Looking like a generic Bootstrap template instead of Kubota.
- The two sites looking like the same page reskinned.
- Clutter or fake depth that distracts from the story in a screenshot.

### Constraints
- **Offline-reliable:** each site is one self-contained `.html` file with inline CSS, no external JS. Renders with no network so screenshots never depend on connectivity.
- Imagery must degrade gracefully (CSS/SVG stand-ins) if a photo URL doesn't load.

---

## 2. Approaches Considered

1. **Two fully independent designs** — maximum persona contrast, but drifts off-brand and doubles maintenance. Rejected: violates "one brand."
2. **One shared stylesheet, lightly reskinned** — easy and consistent, but the two sites end up looking the same. Rejected: violates the "distinct per persona" requirement and the anti-goal.
3. **✅ Chosen — shared brand system, two "temperatures."** One set of brand tokens (logo, Kubota Orange, type, spacing) expressed as two moods: consumer = light, warm, photo-forward retail; dealer = dark operations cockpit. Same DNA, different temperature. Gives both brand consistency and clear persona contrast.

Single self-contained HTML file per site (inline CSS) was chosen over a shared external stylesheet so each file is portable and screenshot-safe on its own.

---

## 3. Brand Foundation

### Logo
Use the **official raster logo** → `assets/kubota-logo.png` (736×207, Kubota Orange box, **black "Kubota" wordmark** + 3D chrome oval "K" emblem). Render it at ~34–40px tall in nav/top bars (keep aspect ratio ~3.55:1). The orange box reads on both the white consumer nav and the dark dealer bar — place as-is, don't recolor or add another orange background behind it.

### Color palette
| Token | Hex | Use |
|---|---|---|
| **Kubota Orange** | `#F25822` | Logo box, primary CTAs, key accents, active states. *(Sampled from the official logo PNG, 2026-12-10.)* |
| Orange Deep | `#D1430F` | Hover, prices, orange text on light |
| Ink / near-black | `#1A1A1A` | Primary text (light UI), secondary buttons |
| Cockpit Ink | `#14181D` | Dealer app background |
| Panel | `#1C2128` / `#232933` | Dealer cards / raised panels |
| Line (light) | `#E6E6E6` | Borders, dividers on light UI |
| Line (dark) | `#2E353F` | Borders on dark UI |
| Gray section | `#F2F2F2` | Alternating light sections |
| Muted text | `#6B7280` (light) / `#8B94A0` (dark) | Secondary text |
| Success green | `#157347` (light) / `#3FBF6A` (dark) | "Fits" tags, healthy stock, positive deltas |
| Warning amber | `#F6A04A` | Below-par stock, negative deltas |

Orange is used **sparingly** — actions and accents, not fields of color. White/gray dominate consumer; near-black dominates dealer.

### Typography
- Family: `"Helvetica Neue", Arial, sans-serif` (clean geometric sans; swap to Kubota's licensed face if provided).
- Headlines: heavy weight (800), tight leading, **uppercase for hero** on consumer (matches kubotausa.com).
- Body: 14–16px, 1.5 line-height. Labels: 10–12px uppercase, letter-spacing ~0.06–0.14em.

### Voice & tagline
- Tagline: **"For Earth, For Life."** (utility-bar left, small).
- Tone: confident, practical, no fluff. Consumer copy is reassuring ("the right parts, made to fit"); dealer copy is operational ("your Kubota business at a glance").

### Imagery
- Full-bleed, high-quality equipment-in-use photography. Dark left-to-right gradient scrim over the photo so white headline text stays legible over the left third.
- **Real assets provided (use these):**
  - `assets/hero-tractor-field.png` (1600×625) — tractor working a field. **Primary consumer hero.** Wide cinematic crop; subject sits center/right, so the left-side gradient scrim keeps headline/search readable.
  - `assets/hero-tractor-lineup.png` (1192×560) — lineup of tractors with loaders on green grass. Secondary banner option (e.g. a consumer "shop by equipment" band) or dealer accent.
- Keep a CSS gradient fallback layer behind each photo so the page still reads if an image fails to load.

### Iconography
- Simple line/emoji glyphs acceptable for the prototype (🚜 📍 🛒 🔎 🧰 🔔). Swap for a consistent line-icon set if the demo is dressed up.

---

## 4. Shared Components

- **Utility bar (light):** thin white strip. Left: "For Earth, For Life." + small KUBOTA. Right: secondary links incl. **📍 Find a Dealer** and Sign In.
- **Primary button:** Kubota Orange, white text, 7px radius, weight 800.
- **Secondary button:** Ink fill (light UI) or white fill (dark UI), opposite text.
- **Pill CTA:** white pill, dark text (hero overlay button, matches native).
- **Card:** white, 1px `#E6E6E6` border, 8px radius (light); panel fill + dark border (dark).
- **Pill-tab filter:** gray track, white active pill with soft shadow.
- **Sticky site header:** the nav (consumer) / top bar (dealer) sticks to the top of the viewport on scroll — real-site behavior, no mock browser chrome.
- **Footer (consumer):** dark multi-column footer (Shop / Support / Dealers) + copyright, so the page reads as a complete site.

### Layout & spacing
- **Full-bleed sections, constrained content.** Sections (header bars, hero, bands) span the full viewport width; inner content sits in a centered `.container` (max-width ~1280px, fluid `clamp()` side padding). This is how real sites behave — not a fixed centered card.
- **Responsive breakpoints.** Consumer: nav collapses to a hamburger + mobile menu ≤960px; card/product grids reflow 4→2→1. Dealer: left sidebar becomes an off-canvas drawer (☰) ≤1040px; KPI grid 4→2→1, main panel grid → single column.
- Section padding ~22–30px (fluid). Card gaps 14–18px. One consistent rhythm; avoid empty scaffolding.

---

## 5. Site 1 — Consumer Parts & Accessories

**Mood:** light, warm, photo-forward retail storefront. **Represents:** `parts.kubotausa.com` (conceptual — not rendered as a mock address bar).

**Sections, top to bottom:**
1. **Utility bar** — "For Earth, For Life." · Support · Order Status · **📍 Find a Dealer** · Sign In.
2. **Main nav** — orange logo box · links: Parts ▾, Accessories ▾, Attachments ▾, Maintenance Kits, Find My Model · right: **🚜 My Garage (1)** orange pill, 🛒 cart, 🔎 search.
3. **Hero** — full-bleed photo/gradient; eyebrow "Genuine Kubota Parts · Shipped Fast"; uppercase headline "The right parts, made to fit your Kubota."; subcopy referencing My Garage; **fitment search bar** with a model selector chip (🚜 BX2380 ▾) + Search; carousel arrows + dots.
4. **Quick-link cards (4)** — My Garage · Find My Model · 📍 Find a Dealer · Maintenance Kits.
5. **My Garage band** — orange left-border card: "In your garage → BX2380 Sub-Compact Tractor," serial, "14 parts fit," last service kit date, "Shop parts that fit →" button.
6. **Shop by category** — centered heading; pill tabs (Filters & Fluids / Blades / Belts / Batteries / Attachments); 4 product cards (image, green "✓ Fits your BX2380" tag where applicable, name, price).

**Story features to keep visible:** My Garage appears 4 ways (nav pill, hero selector, garage band, "fits" tags); dealer locator in native top-right spot + quick card.

---

## 6. Site 2 — Dealer Portal

**Mood:** dark operations cockpit — dense, data-forward, efficient. **Represents:** `dealer.kubotausa.com` (conceptual — not rendered as a mock address bar).

**Layout:** top bar + left sidebar + main content (app shell) filling the full viewport; sidebar collapses to an off-canvas drawer on narrow screens.

1. **Top bar (Cockpit Ink)** — orange logo box · "DEALER PORTAL" · tabs: Dashboard, Parts & Stock, Build an Order, Whole Goods, Warranty · right: dealer name + account # badge, 🔔, avatar.
2. **Left nav**, grouped: **Overview** (Dashboard) · **Ordering** (Quick Reorder, Stock Levels, Whole Goods Config) · **Business** (Orders & Shipments, Co-op & Rebates, Statements). Active item uses orange-tinted background.
3. **Header** — "Welcome back, Prairie Land Equipment · Platinum Dealer" / "Your Kubota business at a glance."
4. **KPI tiles (4)** — YTD Purchases $2.41M (▲8.2%), Open Orders 37 (6 shipping today), Backordered 12 (▲3, amber), Co-op Available $18.7K (expires Q1).
5. **Suggested stock reorder** panel — rows with par-level bars + status tags (Below par / Healthy) + "Add all suggested to cart →".
6. **Account health** panel — on-time delivery 96%, warranty claims open 5, sales tier Platinum, next rebate check, territory rank #2 of 14.
7. **Whole-goods configurator** — full-width hero action card: "Configure a whole-goods order," one-line description, "Start a build →".

**Story features to keep visible:** stock reorder, whole-goods configuration, and relationship/dashboard data — the three dealer value props.

---

## 7. Principles / Do & Don't

- **Do** keep orange for action and accent; let white (consumer) and near-black (dealer) carry the surface.
- **Do** make the two sites feel like siblings, not twins — temperature is the lever.
- **Don't** add nav depth, empty sections, or fake controls that don't support the screenshot story.
- **Don't** stretch content below the fold without purpose — the hero + first 1–2 sections carry the narrative.

---

## 8. Build Notes

- One `.html` per site at the project root: `consumer.html`, `dealer.html`. Inline `<style>` + inline `<script>`, no external CSS/JS/fonts (system font stack). Images referenced locally from `./assets/` (logo + hero photos) — fully offline-safe since everything lives in the project.
- **Progressive enhancement — no dependencies.** Light vanilla JS is allowed to make the pages feel real (see Interactions). Rules: inline only, no libraries/CDN/backend/network. The page must render **complete and screenshot-perfect with JS disabled** — JS only enhances a already-valid default state. This preserves the offline guarantee.

### Interactions (presentational only)
**Consumer:**
- Hero carousel — auto-rotates through 2–3 slides (hero photos) + clickable arrows and dots.
- Category pill tabs — click swaps the product grid; "Filters & Fluids" is the default-rendered state.
- My Garage pill — opens a dropdown (owned equipment: BX2380 + "Add equipment").
- Find a Dealer — opens a small dealer-picker panel; selecting a dealer updates the "ship to / pickup at" line.

**Dealer:**
- Left-nav / top tabs — switch the active view (visual; "Dashboard" is the default).
- KPI tiles — subtle count-up animation on load.
- "Add all suggested to cart" — shows a confirmation toast.
- Panels/rows — hover states.

None of these fetch data or hit a server; they toggle or animate pre-rendered content. The mobile nav/drawer toggles are part of the same inline JS and likewise enhance an already-valid default state.
- **No browser-chrome frame.** The pages are real full-bleed sites: `<body>` fills the viewport (white for consumer, cockpit ink for dealer), sections span edge to edge, inner content sits in a centered `.container`. No mock window, traffic-light dots, URL bar, or dark backdrop padding.
- **Responsive, mobile-first-friendly.** Works from wide desktop down to a phone. Consumer breakpoints at 960px (nav → hamburger, grids 4→2) and 640px (grids → 1, search stacks). Dealer breakpoints at 1040px (sidebar → off-canvas drawer, main grid → 1 col), 860px (top tabs hide, KPIs 4→2) and 560px (KPIs → 1, configurator stacks).
- Looks good at any width; desktop remains the primary narration view, but a phone screenshot should look like a real mobile site, not a shrunken desktop.
- Real photography optional at final polish; always keep the CSS gradient fallback layer.

### Resolved build calls (from builder check — my calls, not open questions)
- **Dealer panel grid:** "Suggested stock reorder" (wider, ~1.5fr) beside "Account health" (~1fr); the whole-goods configurator is a full-width card below both. Reorder shows 3 rows — 2 **Below par** (amber), 1 **Healthy** (green); bars encode stock vs. par level.
- **Consumer "fits" tags:** of the 4 category cards, 3 carry the green "✓ Fits your BX2380" tag (oil filter, air filter, maintenance kit); the universal fluid is untagged — supports the "14 parts fit" story without looking like everything auto-fits.
- **Product/hero imagery:** simple CSS/glyph stand-ins, low-detail; polish only if real Kubota imagery is dropped in later.

### Asset status
- **Kubota Orange** — ✅ confirmed `#F25822` (sampled from the official logo).
- **Logo** — ✅ provided → `assets/kubota-logo.png`.
- **Hero photos** — ✅ provided → `assets/hero-tractor-field.png`, `assets/hero-tractor-lineup.png`.
- **Typeface** — system Helvetica stand-in; swap to Kubota's licensed font if ever supplied (not blocking).

### Left to the builder
- Exact placeholder copy, part numbers, and prices (illustrative only — any realistic values fine).
- Precise pixel spacing within the ranges above.
- Choice of emoji vs. line-icon set (emoji is the default).
