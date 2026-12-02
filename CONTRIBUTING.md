# Contributing to Vela

Thanks for wanting to help. Vela is a small native macOS app, and I'd like to keep it that way: a tiny download, and nothing running in the background that you didn't ask for. This page explains how to contribute without wasting your time.

> **About the license.** Vela is *source-available*, not open source (see [LICENSE](LICENSE)). You're welcome to read the code and send bug reports, feature requests and pull requests to this repository. Forking to prepare a pull request is fine; redistributing or publishing your own version isn't.

## Where things go

| I want to… | Go here |
| --- | --- |
| Ask a question, get setup help, or float an idea | [Discussions](https://github.com/imRahul05/vela/discussions) |
| Report a bug | [New issue → Bug report](https://github.com/imRahul05/vela/issues/new/choose) |
| Suggest a feature | [New issue → Feature request](https://github.com/imRahul05/vela/issues/new/choose) |
| Report a security problem | [Private advisory](https://github.com/imRahul05/vela/security/advisories/new), see [SECURITY.md](SECURITY.md) |
| Fix something or build a feature | Open a pull request (see below) |

For anything bigger than a small fix, **open an issue or a discussion first** so we agree on the direction before you spend a weekend on it.

## What a good Vela change looks like

These are the habits that keep the app small and calm:

- **Use what macOS already ships.** SwiftUI, AppKit, Speech, Vision, FoundationModels, CryptoKit, IOKit. Vela has no third-party Swift packages, and a PR that adds one needs a very good reason.
- **Mind the size.** The download is about 1.7 MB. Avoid adding images, fonts or models. Draw with SwiftUI shapes instead of shipping artwork, and say in the PR what your change costs.
- **Stay idle when idle.** No timers or polling loops that run all the time; prefer system events and notifications. Anything that works in the background should be an opt-in plugin that does nothing until it's switched on.
- **Keep the collapsed notch still.** No looping idle animations. They have caused layout bugs before.
- **Keep it private.** No analytics or telemetry. Speech, OCR and text cleanup run on the device. New network access needs a clear reason and should be opt-in.
- **Target current macOS.** Vela requires macOS 26 on Apple Silicon. Please don't add compatibility code for older systems.

## Setting up

You need a Mac running macOS 26 or later on Apple Silicon, with the Swift 6.2+ command line tools (full Xcode isn't required).

```bash
git clone https://github.com/imRahul05/vela.git
cd vela

swift build                 # compile
swift run VelaSelfTest      # run the tests
./scripts/build-app.sh      # build build/Vela.app
open build/Vela.app
```

`./scripts/build-dmg.sh` builds the `Vela.dmg` that gets released.

If you have a released copy of Vela running, **quit it before launching your build**. Both want the same local port (`127.0.0.1:7878`) and the same global shortcuts.

### Where things live

```
Sources/
  VelaCore/        Models, services and app state. No UI code, so it's easy to test.
  Vela/            The macOS app: the notch window, menu bar and SwiftUI views.
  VelaNotifyCLI/   vela-notify, a small command-line tool that sends events to the running app.
  VelaSelfTest/    The test runner.
Helpers/           A tiny native helper used by the Now Playing plugin.
Resources/         Info.plist, the app icon and the agent hook templates.
scripts/           build-app.sh and build-dmg.sh.
web-companion/     The optional web page behind the Phone Companion relay (Next.js).
```

## Tests

Vela doesn't use XCTest. `Sources/VelaSelfTest/main.swift` is a plain program that runs a list of checks and exits with an error if any fail. For new logic, add one:

```swift
check("what this proves, in plain words", someCondition)
```

UI-only changes can't be covered this way. In that case, describe how you checked them by hand in the pull request, and attach a screenshot or short screen recording.

## Sending a pull request

1. Fork the repository, then create a branch from `main` named like `feat/short-name` or `fix/short-name`.
2. Keep the change focused. Several small PRs are easier to review than one big one.
3. Write commit messages in the style already used here: `feat(scope): …`, `fix(scope): …`, `perf`, `refactor`, `docs`, `ci`, `chore`. Keep the subject short, and use the body to explain *why*.
4. Open the pull request against `main` and fill in the template.
5. Don't change the version in `Resources/Info.plist`. Releases are built automatically from it when app code lands on `main`, and I'll take care of that.

### What to expect from checks

- `main` is protected. Nothing is pushed to it directly; every change goes through a pull request.
- The macOS build and self-tests run when your PR changes app code (`Sources/`, `Resources/`, `scripts/`, `Helpers/`, `Package.swift`). Docs-only PRs skip the build.
- Releases: if your PR bumps `CFBundleShortVersionString` in `Resources/Info.plist`, also add a `## [x.y.z] - Unreleased` section to [CHANGELOG.md](CHANGELOG.md) (Added / Changed / Fixed / Performance / Size / CI & Build). CI fails a version bump without one, and the release notes are built from that section. Leave the date as `Unreleased`; the release workflow stamps it.
- Checks don't run on **Draft** pull requests. Mark it **Ready for review** when you want them to run.
- On your very first contribution, GitHub asks me to approve the workflow run before it starts. That's normal.
- All review conversations need to be resolved before merging.

## Good places to start

- Add support for another agent or tool. Look at how the built-in adapters are defined in `Sources/VelaCore/Adapters/`. Custom JSON adapters are loaded from `~/Library/Application Support/Vela/adapters/`.
- Improve accessibility: VoiceOver labels, keyboard access, Reduce Motion.
- Tidy the docs, or fix anything in the README that's out of date.
- Browse issues labeled [`good first issue`](https://github.com/imRahul05/vela/labels/good%20first%20issue) or [`help wanted`](https://github.com/imRahul05/vela/labels/help%20wanted).

## Using AI tools

Vela itself is built with AI coding agents, so I'm happy for you to use them too. But you own what you submit: read the diff, build it, run it, and tell me how you tested it. Pull requests that look like unreviewed generated output may be closed.

## Your contribution

By opening a pull request you confirm that you wrote the change (or have the right to submit it), and that it may be included in Vela and distributed under the project's [license](LICENSE).

## Be kind

Assume good faith and keep feedback about the work, not the person. Harassment and personal attacks aren't welcome and can get you blocked from the repository.
