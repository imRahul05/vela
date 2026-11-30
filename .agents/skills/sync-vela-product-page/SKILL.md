---
name: sync-vela-product-page
description: Keep the RHL AI Vela product page (/products/vela) in sync whenever a major Vela feature, plugin, or DMG size optimization is added or released.
---

# Sync Vela Product Page (`/products/vela`)

Use this skill whenever you add a major feature, new opt-in plugin, UX change, or build-size optimization to the **Vela** macOS app (`/Users/amananku/.gemini/antigravity/scratch/Vela`).

## Target Repository & Files
- **Repo:** `/Users/amananku/Documents/Projects/rhl-ai` (GitHub: `imRahul05/rhl-ai`)
- **Primary files to check & update:**
  1. `apps/landing-page/src/content/vela.ts` — `VELA.summary`, `VELA_FIRST_MINUTE`, `VELA_FEATURES`, `VELA_PLUGINS`, `VELA_INSTALL`
  2. `apps/landing-page/src/app/products/vela/page.tsx` — `FACTS` strip (exact DMG & `.app` sizes, plugin count) and Section 01 visual UI showcase cards
  3. `apps/landing-page/src/app/products/page.tsx` — Vela product card `packageScope`
  4. `apps/landing-page/src/content/site.ts` — site-wide Vela summary
  5. `apps/landing-page/src/components/home/iso-vela.tsx` — isometric hero badge (`3 LIVE · <DMG size>`)

## Mandatory Procedure
1. **Measure Exact Real Sizes First (Never Guess):**
   - Run `./scripts/build-dmg.sh` in Vela and record exact `build/Vela.dmg` size and `du -sh build/Vela.app`.
   - Always state **DMG download size**, **installed `.app` size**, and **+~10 KB for all opt-in plugins enabled** accurately.
2. **Add Visual UI Cards for Major Interactive Features:**
   - Do not bury major UX features (like Cross-Agent Handoff, Notch Resizing/Shapes, or Meeting Transcriber) in plain text only — add a concise visual preview card in Section 01 of `apps/landing-page/src/app/products/vela/page.tsx`.
3. **Never Disturb Unrelated Local Work in `rhl-ai`:**
   - Always check `git status` in `/Users/amananku/Documents/Projects/rhl-ai`. If there are unrelated local edits, use a clean temporary `git worktree` off `origin/main` to edit, verify (`pnpm --filter rhl-ai-landing-page run build && pnpm --filter rhl-ai-landing-page exec tsc --noEmit && pnpm --filter rhl-ai-landing-page run lint`), commit, push, and open a PR — then remove the temporary worktree.
4. **Match Release Timing:**
   - Only merge the landing-page PR for unreleased Vela features **after** the corresponding Vela release PR is merged (or open the landing-page PR as a draft until the release is live).
