# Security Policy

## Reporting a vulnerability

Please **don't open a public issue** for security problems. Report it privately instead:

**[Report a vulnerability](https://github.com/imRahul05/vela/security/advisories/new)**

Include what you found, the steps to reproduce it, the Vela version, and your macOS version. I'll look at it as soon as I can and keep you updated in the private thread.

## What's worth reporting

Vela runs on your Mac and touches a few sensitive things, so these areas matter most:

- The local event server on `127.0.0.1:7878` and the approval prompts that Allow or Deny agent commands.
- The hooks Vela writes into agent config files (Claude Code, Antigravity, Codex and others).
- The 1-click self-updater and its SHA-256 check of `Vela.dmg`.
- Secret redaction in Agent Handoff.
- The Phone Companion relay and its end-to-end encryption.

## Supported versions

Only the [latest release](https://github.com/imRahul05/vela/releases/latest) receives fixes. Vela updates itself, so please check that you can reproduce the problem on the newest version before reporting.
