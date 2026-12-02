## What and why

<!-- What does this change, and why? Link the issue if there is one: "Closes #123". -->

## How you tested it

- [ ] `swift run VelaSelfTest` passes
- [ ] I built and ran the app (`./scripts/build-app.sh`, then `open build/Vela.app`)
- [ ] New logic has a check in `Sources/VelaSelfTest/main.swift` (or this is UI-only, and I describe how I tested it by hand below)

<!-- For UI changes, add a screenshot or short screen recording. -->

## Size and background work

- Size impact on `Vela.dmg` (before → after, or "none"):
- [ ] No new third-party packages or bundled assets, or I explained why above
- [ ] Anything that runs in the background is opt-in and idle when not needed

## Checklist

- [ ] Builds with no new warnings
- [ ] I didn't change the version in `Resources/Info.plist` (releases are cut by the maintainer)
- [ ] I wrote this, or have the right to submit it, and it can be included in Vela under the project's [license](../LICENSE)
