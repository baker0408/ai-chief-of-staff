# Kubota Prototypes

Two self-contained, **full-bleed responsive** HTML homepages for Kubota demos — one brand system expressed as two "temperatures." Open either one and it reads as a real, live website: full viewport width, sticky header, reflows cleanly down to mobile — no mock browser window.

## Files

| File | What it is |
|---|---|
| `consumer.html` | **Consumer Parts & Accessories** storefront (`parts.kubotausa.com`) — light, photo-forward retail. Tells the **My Garage** + **dealer locator** fitment story. |
| `dealer.html` | **Dealer Portal** (`dealer.kubotausa.com`) — dark operations cockpit. Tells the **stock reorder**, **whole-goods configuration**, and **account health / dashboard** story. |
| `design.md` | The reusable Kubota brand + design system (logo, Kubota Orange `#F25822`, type, components) and the build spec. **Future Kubota demos reference this rather than re-deriving the brand.** |
| `plan.md` | The task-by-task implementation plan these pages were built from. |
| `assets/` | Real brand assets (see below). |

## How to open

Each page is a single `.html` file with inline CSS and inline vanilla JS — **no dependencies, no build step, no network**. Just open it in a browser:

```
open consumer.html
open dealer.html
```

Both are **full-bleed responsive sites** — they fill the browser at any width and reflow from desktop → tablet → mobile (consumer nav collapses to a hamburger; dealer sidebar becomes an off-canvas drawer). They also render **complete with JavaScript disabled** — the JS only enhances an already-valid default state (hero carousel, category tabs, My Garage dropdown, dealer picker and mobile menu on consumer; tab switching, KPI count-up, sidebar drawer, and toasts on dealer).

## Assets

- `assets/kubota-logo.png` — official Kubota logo (orange box + wordmark + chrome "K" emblem).
- `assets/hero-tractor-field.png` — primary consumer hero (tractor working a field).
- `assets/hero-tractor-lineup.png` — secondary hero / carousel slide.

Every hero photo sits over a CSS gradient + scrim fallback, so the pages stay legible if an image fails to load.

## Brand quick reference

- **Kubota Orange** `#F25822` (sampled from the official logo) — actions and accents only.
- Font: `"Helvetica Neue", Arial, sans-serif`.
- Consumer surface is white/gray; dealer surface is near-black (`#14181D`).

See `design.md` for the full system.
