---
name: sweep-pkg
description: Read-only package inventory, multi-environment discovery, dependency/removal-impact analysis, duplicate/broken-path detection, disk-usage attribution, and snapshot diff auditing using the `sweep-pkg` CLI. Use whenever an agent needs to inspect installed packages across Homebrew, npm, pip, RubyGems, Cargo, or uv Tools, audit environment changes before/after a task, or evaluate whether removing a package is safe.
---

# SweepPkg Agent Skill (`sweep-pkg`)

`sweep-pkg` is a strictly **read-only** CLI (never installs, upgrades, or uninstalls packages). Always pass `--json` when parsing results programmatically.

## Canonical Provider IDs

Always use these exact IDs with `--provider <id>` (repeatable):

- `homebrew_formula` — Homebrew Formulae (`brew`)
- `homebrew_cask` — Homebrew Casks (`brew`)
- `npm` — npm Global (multi-environment: nvm, fnm, volta, mise, asdf, system)
- `pip` — Python packages (multi-environment: venv, pyenv, uv python, conda, mise, asdf, system)
- `gem` — Ruby Gems (`gem`)
- `cargo` — Cargo binaries (`cargo`)
- `uv_tool` — uv standalone CLI tools (`uv tool`)

## High-Signal Patterns (Save Context & Latency)

1. **Isolate specific virtual environments (`--only-env-path`)**:
   - By default, `--env-path` *adds* to host auto-discovery (which may scan 6+ host Python/Node installs).
   - When auditing specific project environments, ALWAYS pair `--env-path` with `--only-env-path`:
     ```sh
     sweep-pkg list --provider pip --env-path ./projA/.venv --only-env-path --json
     sweep-pkg duplicates --provider pip --env-path ./projA/.venv --env-path ./projB/.venv --only-env-path --json
     ```
2. **Get counts without dumping huge JSON (`list --summary`)**:
   ```sh
   sweep-pkg list --summary --provider homebrew_formula --provider uv_tool --json
   ```
3. **Query a single package's disk attribution (`size <package>`)**:
   ```sh
   sweep-pkg size openjdk@17 --provider homebrew_formula --json
   sweep-pkg size --provider homebrew_formula --sort own --top 5 --json
   ```
   `--sort` accepts `own` (default), `exclusive`, or `closure`. `ownBytes` = package's own files; `exclusiveBytes` = bytes reclaimable only by removing this package and its unshared dependencies; `sharedBytes` = shared dependency bytes; `closureBytes = exclusiveBytes + sharedBytes`.
4. **Check removal risk (`deps <package>`)**:
   ```sh
   sweep-pkg deps openssl@4 --provider homebrew_formula --json
   ```
   `transitiveDependents` includes `directDependents`; read `directDependentCount`, `transitiveDependentCount`, and `isSafeToRemove`.
5. **Check broken paths & dangling symlinks (`doctor`)**:
   ```sh
   sweep-pkg doctor --current-env-only --json
   sweep-pkg doctor --snapshot ./before.json --json
   ```

## Task Audit Workflow (Before / After Snapshot Diff)

Use this pattern to audit dependency changes caused by an automated task:

```sh
# 1. Capture before snapshot (add --only-env-path for isolated venv tasks; --json prints structured summary)
sweep-pkg snapshot save before.json --provider pip --env-path ./.venv --only-env-path --json

# 2. Execute the task that modifies packages

# 3. Capture after snapshot with identical scope
sweep-pkg snapshot save after.json --provider pip --env-path ./.venv --only-env-path --json

# 4. Diff snapshots (compatible with both v1 and v2 snapshots)
sweep-pkg snapshot diff before.json after.json --json
```

## JSON & Exit-Code Gotchas

- **Exit code `0` means the command completed**, even when:
  - A provider failed or returned incomplete data (unless `--strict` is passed, which exits `1` after printing output);
  - `doctor` found broken paths — always inspect `summary.issueCount`;
  - `snapshot diff` found changes or `incomparable` environments — always inspect `summary.added`, `summary.removed`, `summary.changed`, and `summary.incomparable`.
- **Exit code `1`**: runtime error (unreadable/invalid snapshot, unsupported `schemaVersion > 2`, or `--strict` failure).
- **Exit code `2`**: invalid CLI usage (unknown `--provider`, missing `--env-path`, conflicting flags).
- **Environment key naming (v2 schema)**:
  - `list`, `search`, `snapshot`: package items use `environmentId` (matching `environments[].id`).
  - `deps`, `duplicates`, `doctor`, `size`, `snapshot diff`: items use `environment`.
