---
name: detailed-commit-messages
description: Write rich, structured multi-line Git commit messages (headline + detailed body explaining what was achieved, how it works, and how it was verified) whenever committing or pushing changes to GitHub.
---

# Detailed Commit Messages

Whenever committing code or pushing to GitHub in this repository, **never use a bare single-line commit message** for feature, fix, or refactor commits. Write a structured multi-line commit message so anyone reading `git log` can understand the full story without opening the diff.

## Required Format

```text
<type>(<scope>): <concise imperative headline, <= 72 chars>

<1-2 sentence summary explaining the motivation / problem solved.>

What changed:
- <Feature / Fix 1: exact behavior and how it works>
- <Feature / Fix 2: key design or UX detail>
- <Feature / Fix 3: safety, performance, or compatibility note>

Verification:
- <Exact tests, builds, or live checks run and their results>
```

## Rules
1. **Headline (`<= 72` chars):** Conventional Commits format (`feat`, `fix`, `perf`, `refactor`, `docs`, `chore`) with clear scope (e.g., `feat(handoff): ...`, `fix(meetings): ...`).
2. **Rich Body (5–15 lines):** Always include a blank line after the headline, followed by:
   - **Context / Why:** What user problem or bug this solves.
   - **What Changed (bulleted):** Concrete features, architecture decisions, and user-facing behavior.
   - **Verification:** Exact commands run (`swift build`, `swift run VelaSelfTest`, `./scripts/build-dmg.sh`, etc.) and outcomes.
3. **Use `git commit -F -` or multiple `-m` flags** so multi-line formatting is preserved cleanly in `git log`.
4. **Never combine unrelated changes** into one vague commit — keep each commit cohesive and self-explanatory.
