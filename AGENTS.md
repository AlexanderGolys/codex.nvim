# AGENTS.md

This repository uses Obsidian as canonical project memory. Keep this file short: it is a routing table and behavior contract, not project documentation.

## Project manifest

Paths are vault-relative unless absolute.

```yaml
project: codex-ide.nvim
repo: /home/flux/nvim-plugins/codex-ide.nvim
vault: /home/flux/obsidian/flux
docs_root: Projects/codex-ide.nvim
index: Projects/codex-ide.nvim/Index.md
roadmap: Projects/codex-ide.nvim/Roadmap.md
architecture: Projects/codex-ide.nvim/Architecture.md
features: Projects/codex-ide.nvim/Features
plans: Projects/codex-ide.nvim/Plans
decisions: Projects/codex-ide.nvim/Decisions
changelog: Projects/codex-ide.nvim/Changelog.md
canvases: Projects/codex-ide.nvim/Canvases
open_questions: Projects/codex-ide.nvim/Open Questions.md
```

## Before work

- Read the manifest, then read `Projects/codex-ide.nvim/Index.md`.
- Follow only the links relevant to the task.
- Prefer current architecture, feature notes, and accepted decisions over old plans.
- Treat old plans as historical unless their status is `active`.
- Check code before trusting docs about implementation details.

## Documentation rules

- Do not put roadmap, plans, feature specs, architecture essays, or historical notes in this file.
- `README.md` is user-facing: install, usage, examples, public API, quickstart.
- Obsidian is project memory: plans, roadmap, features, architecture, decisions, changelog, open questions, canvases.
- Update the smallest relevant Obsidian note.
- If docs contradict code, trust code and correct the docs.
- Delete or archive stale assumptions instead of preserving sediment.

## Skill triggers

Use these Codex skills when available:

- `$plan-obs` before nontrivial implementation or when asked to produce a plan.
- `$feature-obs` when behavior, API, command, UI, or workflow changes.
- `$decision-obs` when a meaningful design choice is made.
- `$update-obs` after implementation to sync docs with the diff.
- `$context-obs` before coding when the relevant docs are unclear.
- `$audit-obs` when docs look stale, oversized, duplicated, or contradictory.
- `$canvas-obs` when a visual map/protocol/architecture canvas is useful.

## Code style reminders

- Use 4-space indentation.
- Prefer short functions with early returns.
- Use trailing commas in multiline tables.
- Use `snake_case` for functions and fields.
- Keep public entrypoints thin and move behavior into domain modules.
- Add LuaLS annotations for public classes, config shapes, method params, and returns.
- Prefer class-like tables with `__index` and explicit `.new(...)` constructors for stateful modules.
- Keep the codebase as object-oriented as practical.
- Do not silently accept illegal input; throw errors where invalid states should not be reached.

## User change preservation

- Treat existing unstaged, staged, or committed-but-recent behavior changes as user-authored unless you made them in the current turn.
- Do not resolve review feedback by restoring an old default, config value, keymap, highlight, UI behavior, or public API shape when that behavior was already changed before the current turn.
- If review feedback says code and docs are inconsistent, assume the behavior change is intentional and update docs/tests/compatibility around it unless the user explicitly asks to revert the behavior.
- Before editing a file with existing unrelated changes, identify which parts are yours and which parts pre-existed, and keep the pre-existing changes intact.
