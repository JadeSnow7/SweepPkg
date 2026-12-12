---
name: sweep-pkg
description: Developer space diagnostics, environment registration, link repair, guarded package operations, and cross-provider manifest sync using sweep-pkg v0.3.0. Covers installed packages (Homebrew, npm, pip, RubyGems, Cargo, uv Tools), dependency graph export (`graph`), one-shot memory snapshots (`memory`), Git worktree safety audits (`worktrees`), build artifact scanning (`artifacts`), package and AI Agent cache analysis (`caches`), semantic disk trees (`disk`), unified reclaim reports (`reclaim`), and before/after snapshot diffs.
---

# SweepPkg Agent Skill (`sweep-pkg` v0.3.0)

Always pass `--json` when parsing results programmatically. Every JSON document uses `schemaVersion: 2`.

## Package management and migration

- Use `env add <path>` for a Python or Node environment or a workspace, and `env list --check --json` to verify it. Use `--no-registry` to ignore registrations.
- Inspect `duplicates --json` for dependents, PATH resolution, size and recommended instance IDs. Use `--no-size` when disk usage is unnecessary.
- Use `link check --scope <dir>` to inspect shadowing and broken links. Preview `link repair`, `link switch <formula>`, or `link relink --from <old> --to <new> --scope <dir>`.
- Preview native changes with `ops install <name> --provider <id>`, `ops upgrade`, `ops uninstall`, or `ops autoremove`. Review the plan before executing it with `--apply`. Add `--force` only when the caller authorizes overriding the reported guard.
- Use `manifest export packages.json` to save explicitly installed packages and registered environments. Use `--include-all` for the complete inventory. On the destination, run `manifest check packages.json --json`, then `manifest sync packages.json --json` for the dry-run plan. Restore missing environments and register them if discovery needs their paths.
- Sync installs missing packages. Add `--upgrade-mismatch` to upgrade differing versions and `--pin-versions` to pin missing pip, npm, Cargo and gem installs. After authorized `--apply`, inspect receipt status, before/after snapshots and diff. An incomplete or blocked receipt exits 1. Recheck the manifest to verify the destination.

## Canonical Provider IDs

Always use these exact IDs with `--provider <id>` (repeatable):

- `homebrew_formula` — Homebrew Formulae (`brew`)
- `homebrew_cask` — Homebrew Casks (`brew`)
- `npm` — npm Global (multi-environment: nvm, fnm, volta, mise, asdf, system)
- `pip` — Python packages (multi-environment: venv, pyenv, uv python, conda, mise, asdf, system)
- `gem` — Ruby Gems (`gem`)
- `cargo` — Cargo binaries (`cargo`)
- `uv_tool` — uv standalone CLI tools (`uv tool`)

## High-Signal Developer Space & Memory Commands (v0.2.0)

1. **One-shot developer disk triage (`reclaim`)**:
   - Aggregates orphan packages, Git worktrees (including T3/Codex/Cursor roots), project build artifacts, and package/AI caches with white-box `safety` (`safe` / `caution` / `protected`), `reasons`, and `suggestedCommand` — with nested-path deduplication so reclaimable totals are never double-counted:
     ```sh
     sweep-pkg reclaim --root ~/workspace --top 20 --json
     sweep-pkg reclaim --root ~/workspace --only-safe --no-packages --json
     ```
2. **One-shot system memory & pressure snapshot (`memory`)**:
   ```sh
   sweep-pkg memory --top 10 --json
   sweep-pkg memory --top 0 --json   # skip ps process enumeration
   ```
3. **Git repository & AI worktree safety audit (`worktrees`)**:
   - Read-only (`GIT_OPTIONAL_LOCKS=0`), checks untracked files, merge status vs default branch, unpushed commits, `prunable` registrations, and external-drive symlinks:
     ```sh
     sweep-pkg worktrees --root ~/workspace --only-reclaimable --json
     sweep-pkg worktrees --root ./repo --no-ai-roots --stale-days 7 --json
     ```
4. **Project build artifacts (`artifacts`) & package/AI caches (`caches`)**:
   ```sh
   sweep-pkg artifacts --root ~/workspace --stale-days 14 --json
   sweep-pkg caches --category all --json
   sweep-pkg caches --category ai_cache --json
   ```
5. **Semantic disk tree for Treemap / directory triage (`disk`)**:
   - Single-pass `lstat` + inode-deduplicated tree with 8 semantic categories (`package`, `package_cache`, `ai_cache`, `ai_data`, `build_artifact`, `git_worktree`, `git_object`, `general`) and exact byte-conserving sibling folding:
     ```sh
     sweep-pkg disk ~/workspace/my-project --max-depth 2 --top-children 10 --json
     ```
6. **Dependency graph export (`graph`)**:
   - Exports `nodes`, `edges` (`depends_on`, `duplicate_of`), `clusters`, and verified cross-ecosystem `clusterLinks` (`runtime_provides`), or diffs two snapshots:
     ```sh
     sweep-pkg graph --provider homebrew_formula --provider pip --no-size --json
     sweep-pkg graph --diff before.json after.json --json
     ```

## High-Signal Package Patterns (Save Context & Latency)

1. **Isolate specific virtual environments (`--only-env-path`)**:
   ```sh
   sweep-pkg list --provider pip --env-path ./projA/.venv --only-env-path --json
   sweep-pkg duplicates --provider pip --env-path ./projA/.venv --env-path ./projB/.venv --only-env-path --json
   ```
2. **Get package counts without dumping full lists (`list --summary`)**:
   ```sh
   sweep-pkg list --summary --provider homebrew_formula --provider uv_tool --json
   ```
3. **Query a single package's disk attribution (`size <package>`)**:
   ```sh
   sweep-pkg size openjdk@17 --provider homebrew_formula --json
   sweep-pkg size --provider homebrew_formula --sort exclusive --top 5 --json
   ```
4. **Check removal risk (`deps <package>`) & broken paths (`doctor`)**:
   ```sh
   sweep-pkg deps openssl@4 --provider homebrew_formula --json
   sweep-pkg doctor --current-env-only --json
   sweep-pkg doctor --snapshot ./before.json --json
   ```

## Task Audit Workflow (Before / After Snapshot Diff)

```sh
# 1. Capture before snapshot
sweep-pkg snapshot save before.json --provider pip --env-path ./.venv --only-env-path --json

# 2. Execute the task that modifies packages

# 3. Capture after snapshot with identical scope
sweep-pkg snapshot save after.json --provider pip --env-path ./.venv --only-env-path --json

# 4. Diff snapshots or export a diff graph
sweep-pkg snapshot diff before.json after.json --json
sweep-pkg graph --diff before.json after.json --json
```

## JSON & Exit-Code Gotchas

- **Exit code `0` means the command completed**, even when:
  - A provider failed or returned incomplete data (unless `--strict` is passed, which exits `1` after printing output);
  - `doctor` found broken paths — always inspect `summary.issueCount`;
  - `snapshot diff` found changes or `incomparable` environments — inspect `summary.added`, `summary.removed`, `summary.changed`, and `summary.incomparable`;
  - `worktrees` / `artifacts` / `caches` / `reclaim` found `caution` items — always respect `safety` (`safe` vs `caution` vs `protected`) and `reasons` before suggesting deletion.
- **Exit code `1`**: runtime error (unreadable/invalid snapshot, unsupported `schemaVersion > 2`, or `--strict` failure).
- **Exit code `2`**: invalid CLI usage (unknown `--provider`, missing `--env-path`, negative `--top`/`--stale-days`/`--max-depth`, conflicting flags).
- **Environment key naming (v2 schema)**:
  - `list`, `search`, `snapshot`, `graph`: package items use `environmentId` (matching `environments[].id`).
  - `deps`, `duplicates`, `doctor`, `size`, `snapshot diff`: items use `environment`.
