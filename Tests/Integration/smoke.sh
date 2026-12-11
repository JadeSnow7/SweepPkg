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

expect_exit() {
    local expected=$1
    shift
    local actual=0
    "$sweep_pkg" "$@" 2>"$TMP/stderr" || actual=$?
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
elif kind == "diff":
    for field in ("before", "after", "summary"):
        assert isinstance(document[field], dict), path
    for field in ("changes", "incomparable"):
        assert isinstance(document[field], list), path
PY
}

expect_exit 0 --version >/dev/null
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
expect_exit 0 list --json >"$TMP/list.json"
check_json list "$TMP/list.json"
expect_exit 0 list --current-env-only --json >"$TMP/current.json"
check_json list "$TMP/current.json"
expect_exit 0 list --summary --current-env-only --json >"$TMP/summary.json"
check_json list_summary "$TMP/summary.json"
expect_exit 0 search openssl --json >"$TMP/search.json"
check_json search "$TMP/search.json"

for snapshot in "$TMP/before.json" "$TMP/after.json"; do
    expect_exit 0 snapshot save "$snapshot" >"$TMP/save.stdout"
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

printf 'SweepPkg smoke checks passed.\n'
