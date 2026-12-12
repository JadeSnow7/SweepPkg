#!/usr/bin/env bash
set -euo pipefail

sweep_pkg=${1:-.build/release/sweep-pkg}
if [[ ! -f "$sweep_pkg" || ! -x "$sweep_pkg" ]]; then
    printf 'Cannot execute %s. Build the release product or pass its path.\n' "$sweep_pkg" >&2
    exit 1
fi

# A binary name without a slash is still a path relative to the working directory.
case "$sweep_pkg" in
    */*) ;;
    *) sweep_pkg="./$sweep_pkg" ;;
esac

TMP=$(mktemp -d)
trap 'rm -rf -- "$TMP"' EXIT
export SWEEP_PKG_REGISTRY_PATH="$TMP/registry.json"
export SWEEP_PKG_STATE_DIR="$TMP/state"

# Keep installed software and user caches out of the release-binary checks.
workspace="$TMP/workspace"
home_dir="$TMP/home"
fixture_bin="$TMP/env/bin"
mkdir -p "$fixture_bin" "$workspace/.build" "$home_dir/.codex/cache"
touch "$workspace/Package.swift"
printf 'build payload\n' >"$workspace/.build/product"
printf 'cache payload\n' >"$home_dir/.codex/cache/content"
git init -q "$workspace"

cat >"$fixture_bin/provider" <<'SH'
#!/bin/sh
case "${0##*/} $*" in
    'cargo install --list') if [ ! -f "$HOME/cargo-missing" ]; then echo 'smoke-tool v1.0.0:'; fi ;;
    'npm ls -g --depth=0 --json') echo '{"dependencies":{}}' ;;
    'python3 -m pip list --format=json --verbose') echo '[]' ;;
    'brew --prefix'|'gem env gemdir'|'npm root -g') echo "$HOME" ;;
    'brew list --formula --versions'|'brew list --cask --versions'|'gem list --local'|'uv tool list --show-paths --color never') ;;
    *) exit 1 ;;
esac
SH
chmod +x "$fixture_bin/provider"
for tool in brew cargo gem npm python3 uv; do
    ln "$fixture_bin/provider" "$fixture_bin/$tool"
done
isolated_env=(--env-path "$TMP/env" --only-env-path)

expect_exit() {
    local expected=$1
    shift
    local actual=0
    HOME="$home_dir" CARGO_HOME="$home_dir/.cargo" PATH="$fixture_bin:$PATH" "$sweep_pkg" "$@" 2>"$TMP/stderr" || actual=$?
    if [[ "$actual" -ne "$expected" ]]; then
        printf 'Expected exit %s, got %s when running:' "$expected" "$actual" >&2
        printf ' %q' "$sweep_pkg" "$@" >&2
        printf '\n' >&2
        cat "$TMP/stderr" >&2
        exit 1
    fi
}

check_no_ansi() {
    python3 -E -c '
import sys

output = sys.stdin.buffer.read()
shell = sys.argv[1]
if shell and not output.strip():
    sys.exit(f"Expected a non-empty {shell} completion script")
if b"\x1b[" in output:
    label = f"{shell} completion script" if shell else "text output"
    sys.exit(f"Unexpected ANSI escape sequence in {label}")
' "${1:-}"
}

check_json() {
    python3 -E - "$@" <<'PY'
import json
import sys

kind, path, *options = sys.argv[1:]
with open(path, encoding="utf-8") as source:
    document = json.load(source)

assert type(document["schemaVersion"]) is int and document["schemaVersion"] == 2, path
assert document["kind"] == kind, path

if kind in {"providers", "list", "search", "snapshot"}:
    providers = document["providers"]
    assert isinstance(providers, list), path
    default_ids = ["homebrew_formula", "homebrew_cask", "npm", "pip", "gem", "cargo", "uv_tool"]
    assert [provider["id"] for provider in providers] == default_ids, path
    for provider in providers:
        assert isinstance(provider["id"], str), path
        assert isinstance(provider["displayName"], str), path
        if kind == "providers":
            assert isinstance(provider["available"], bool), path
        else:
            assert provider["status"] in {"ok", "notInstalled", "failed"}, path
            assert isinstance(provider["complete"], bool), path
            assert type(provider["scanDurationMs"]) is int, path
            assert isinstance(provider["environments"], list), path
            assert isinstance(provider["packages"], list), path
            for package in provider["packages"]:
                if "no-deps" in options:
                    assert "dependencies" not in package, path
                for field in ("name", "version", "environmentId", "fingerprint", "instanceId"):
                    assert isinstance(package[field], str), (path, field)

if kind == "list_summary":
    providers = document["providers"]
    for provider in providers:
        assert "packages" not in provider, path
        assert provider["packageCount"] == sum(e["packageCount"] for e in provider["environments"]), path
        assert all("packages" not in e for e in provider["environments"]), path
    assert document["totalPackages"] == sum(p["packageCount"] for p in providers), path
elif kind == "snapshot_saved":
    assert document["file"] == options[0], path
    with open(document["file"], encoding="utf-8") as source:
        snapshot = json.load(source)
    assert document["scope"] == snapshot["scope"], path
    assert document["providerCount"] == len(snapshot["providers"]), path
    assert document["packageCount"] == sum(len(p["packages"]) for p in snapshot["providers"]), path
elif kind == "search":
    assert document["query"] == "openssl", path
elif kind == "snapshot":
    assert document["scope"] == default_ids, path
    for field in ("os", "osVersion", "arch"):
        assert isinstance(document["host"][field], str), path
elif kind in {"deps", "duplicates", "doctor", "size"}:
    assert isinstance(document["summary"], dict), path
    fields = {"deps": ["leaves"], "duplicates": ["groups"], "doctor": ["issues"], "size": ["packages", "byProvider"]}
    for field in fields[kind]:
        assert isinstance(document[field], list), (path, field)
    if kind == "doctor":
        assert document["source"] == "snapshot", path
    if kind == "size":
        metric, limit = options
        assert document["sortBy"] == metric and len(document["packages"]) <= int(limit), path
        sizes = [p.get(metric + "Bytes", -1) for p in document["packages"]]
        assert sizes == sorted(sizes, reverse=True), path
elif kind == "memory":
    assert document["summary"]["totalBytes"] > 0 and 0 < len(document["topProcesses"]) <= 3, path
elif kind == "graph":
    assert document["mode"] == "live" and "totalBytes" not in document["summary"], path
    assert [(n["provider"], n["name"]) for n in document["nodes"]] == [("cargo", "smoke-tool")], path
elif kind == "worktrees":
    assert document["summary"]["repositoryCount"] == 1 and document["worktrees"][0]["isMain"], path
elif kind == "artifacts":
    assert [a["kind"] for a in document["artifacts"]] == ["swift_build"], path
elif kind == "caches":
    assert [e["category"] for e in document["entries"]] == ["ai_cache"], path
elif kind == "disk":
    assert document["summary"]["totalPhysicalBytes"] == document["root"]["physicalBytes"] > 0, path
elif kind == "reclaim":
    items = document["items"]
    assert [i["source"] for i in items] == ["cache", "artifact"], path
    assert document["summary"]["totalBytes"] == sum(i["sizeBytes"] for i in items), path
elif kind == "env_mutation":
    assert document["status"] == "added", path
elif kind == "env_list":
    assert document["checked"] and [e["valid"] for e in document["entries"]] == [True], path
elif kind == "link_check":
    assert any(link["path"].endswith("/smoke-link") for link in document["brokenSymlinks"]), path
elif kind == "operation_plan":
    command, count = options
    assert document["dryRun"] and document["command"] == command, path
    assert document["summary"]["totalSteps"] == int(count), path
elif kind == "manifest_exported":
    assert document["selectionMode"] == "explicit" and document["packageCount"] == 1, path
elif kind == "manifest":
    assert [p["name"] for p in document["packages"]] == ["smoke-tool"], path
elif kind == "manifest_check":
    missing = int(options[0])
    assert document["summary"]["satisfied"] == 1 - missing and document["summary"]["missing"] == missing, path
    assert len(document["plan"]["steps"]) == missing, path
elif kind == "diff":
    for field in ("before", "after", "summary"):
        assert isinstance(document[field], dict), path
    for field in ("changes", "incomparable"):
        assert isinstance(document[field], list), path
PY
}

expect_exit 0 --version >"$TMP/version"
[[ "$(<"$TMP/version")" == "0.3.0" ]]
expect_exit 0 --help >/dev/null
TERM=xterm-256color NO_COLOR= expect_exit 0 providers | check_no_ansi
TERM=xterm-256color NO_COLOR= expect_exit 0 list --current-env-only | check_no_ansi
TERM=xterm-256color NO_COLOR= expect_exit 0 providers --no-color | check_no_ansi

for shell in zsh bash fish; do
    expect_exit 0 completion "$shell" | check_no_ansi "$shell"
done
expect_exit 2 completion powershell >/dev/null

expect_exit 0 providers --json >"$TMP/providers.json"
check_json providers "$TMP/providers.json"
expect_exit 0 list "${isolated_env[@]}" --json >"$TMP/list.json"
check_json list "$TMP/list.json"
expect_exit 0 list --current-env-only --json >"$TMP/current.json"
check_json list "$TMP/current.json"
expect_exit 0 list --summary --current-env-only --json >"$TMP/summary.json"
check_json list_summary "$TMP/summary.json"
expect_exit 0 search openssl "${isolated_env[@]}" --json >"$TMP/search.json"
check_json search "$TMP/search.json"

for snapshot in "$TMP/before.json" "$TMP/after.json"; do
    expect_exit 0 snapshot save "$snapshot" "${isolated_env[@]}" >"$TMP/save.stdout"
    if [[ -s "$TMP/save.stdout" || ! -f "$snapshot" ]]; then
        printf 'Expected a saved snapshot at %s and empty stdout.\n' "$snapshot" >&2
        exit 1
    fi
    check_json snapshot "$snapshot"
done

for kind in deps duplicates; do
    expect_exit 0 "$kind" --current-env-only --json >"$TMP/$kind.json"
    check_json "$kind" "$TMP/$kind.json"
done
expect_exit 0 doctor --snapshot "$TMP/before.json" --json >"$TMP/doctor.json"
check_json doctor "$TMP/doctor.json"
expect_exit 0 size --current-env-only --top 5 --json >"$TMP/size.json"
check_json size "$TMP/size.json" own 5
expect_exit 0 size --sort closure --top 3 --current-env-only --json >"$TMP/closure.json"
check_json size "$TMP/closure.json" closure 3
expect_exit 0 snapshot save "$TMP/nodeps.json" --current-env-only --no-deps --json >"$TMP/saved.json"
check_json snapshot_saved "$TMP/saved.json" "$TMP/nodeps.json"
check_json snapshot "$TMP/nodeps.json" no-deps
expect_exit 2 size --top 0 >/dev/null
expect_exit 2 deps foo --leaves >/dev/null

expect_exit 0 snapshot diff "$TMP/before.json" "$TMP/after.json" --json >"$TMP/diff.json"
check_json diff "$TMP/diff.json"

cat >"$TMP/v1.json" <<'JSON'
{
    "schemaVersion": 1,
    "kind": "snapshot",
    "generatedAt": "2026-12-10T08:00:00Z",
    "tool": {"name": "sweep-pkg", "version": "0.1.0"},
    "scope": ["npm"],
    "host": {"os": "macOS", "osVersion": "13.0", "arch": "arm64"},
    "providers": [{
        "id": "npm", "displayName": "npm Global", "status": "notInstalled",
        "complete": true, "scanDurationMs": 0, "packages": []
    }]
}
JSON
expect_exit 0 snapshot diff "$TMP/v1.json" "$TMP/after.json" --json >"$TMP/v1-diff.json"
check_json diff "$TMP/v1-diff.json"

printf '%s\n' '{broken' >"$TMP/invalid.json"
python3 - "$TMP/before.json" "$TMP/unsupported.json" <<'PY'
import json
import sys

with open(sys.argv[1], encoding="utf-8") as source:
    document = json.load(source)
document["schemaVersion"] = 99
with open(sys.argv[2], "w", encoding="utf-8") as destination:
    json.dump(document, destination)
PY

expect_exit 1 snapshot diff "$TMP/before.json" "$TMP/missing.json" --json >/dev/null
expect_exit 1 snapshot diff "$TMP/before.json" "$TMP/invalid.json" --json >/dev/null
expect_exit 1 snapshot diff "$TMP/before.json" "$TMP/unsupported.json" --json >/dev/null
expect_exit 2 unknown-command >/dev/null
expect_exit 2 list --provider nonexistent_provider >/dev/null
expect_exit 2 list --provider brew >/dev/null
if ! grep -Fq 'Did you mean homebrew_formula' "$TMP/stderr"; then
    printf 'Expected a Homebrew provider suggestion for --provider brew.\n' >&2
    cat "$TMP/stderr" >&2
    exit 1
fi
expect_exit 2 list --only-env-path >/dev/null
expect_exit 2 list --env-path "$TMP/does-not-exist" >/dev/null

check_command() {
    local kind=$1
    shift
    expect_exit 0 "$kind" "$@" --json >"$TMP/$kind.json"
    check_json "$kind" "$TMP/$kind.json"
}

check_command memory --top 3
check_command graph --no-size --provider cargo
check_command worktrees --root "$workspace" --no-ai-roots
check_command artifacts --root "$workspace"
check_command caches
check_command disk "$workspace"
check_command reclaim --root "$workspace" --no-ai-roots --no-packages

expect_exit 0 env add "$workspace" --kind workspace --json >"$TMP/added.json"
check_json env_mutation "$TMP/added.json"
expect_exit 0 env list --check --json >"$TMP/env.json"
check_json env_list "$TMP/env.json"

mkdir -p "$TMP/links" "$TMP/new"
touch "$TMP/new/tool"
ln -s "$TMP/old/tool" "$TMP/links/smoke-link"
expect_exit 0 link check --scope "$TMP/links" --json >"$TMP/links.json"
check_json link_check "$TMP/links.json"
expect_exit 0 link relink --from "$TMP/old" --to "$TMP/new" --scope "$TMP/links" --json >"$TMP/relink.json"
check_json operation_plan "$TMP/relink.json" "link relink" 1
[[ "$(readlink "$TMP/links/smoke-link")" == "$TMP/old/tool" ]]

expect_exit 0 ops install smoke-tool --provider cargo --json >"$TMP/ops.json"
check_json operation_plan "$TMP/ops.json" "ops install" 1
expect_exit 0 manifest export "$TMP/manifest.json" --provider cargo --json >"$TMP/export.json"
check_json manifest_exported "$TMP/export.json"
check_json manifest "$TMP/manifest.json"
expect_exit 0 manifest check "$TMP/manifest.json" --json >"$TMP/check.json"
check_json manifest_check "$TMP/check.json" 0
touch "$home_dir/cargo-missing"
expect_exit 0 manifest check "$TMP/manifest.json" --json >"$TMP/check.json"
check_json manifest_check "$TMP/check.json" 1
expect_exit 0 manifest sync "$TMP/manifest.json" --json >"$TMP/sync.json"
check_json operation_plan "$TMP/sync.json" "manifest sync" 1
expect_exit 0 manifest sync "$TMP/manifest.json" | grep -F 'Re-run with --apply' >/dev/null
[[ ! -e "$SWEEP_PKG_STATE_DIR" ]]

printf 'SweepPkg smoke checks passed.\n'
