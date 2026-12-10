# Kubota Prototypes

Two self-contained, screenshot-ready HTML homepages for Kubota demos — one brand system expressed as two "temperatures."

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

Designed for a desktop ~1440×900 viewport; a full-page screenshot is the expected capture. Both pages render **complete and screenshot-perfect with JavaScript disabled** — the JS only enhances an already-valid default state (hero carousel, category tabs, My Garage dropdown and dealer picker on consumer; tab switching, KPI count-up, and toasts on dealer).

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
