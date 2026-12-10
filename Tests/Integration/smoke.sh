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

check_json() {
    python3 -E - "$@" <<'PY'
import json
import sys

kind, path = sys.argv[1:]
with open(path, encoding="utf-8") as source:
    document = json.load(source)

assert type(document["schemaVersion"]) is int and document["schemaVersion"] == 1, path
assert document["kind"] == kind, path

if kind != "diff":
    providers = document["providers"]
    assert isinstance(providers, list), path
    default_ids = {"homebrew_formula", "homebrew_cask", "npm", "pip", "gem"}
    assert default_ids <= {provider["id"] for provider in providers}, path
    for provider in providers:
        assert isinstance(provider["id"], str), path
        assert isinstance(provider["displayName"], str), path
        if kind == "providers":
            assert isinstance(provider["available"], bool), path
        else:
            assert provider["status"] in {"ok", "notInstalled", "failed"}, path
            assert isinstance(provider["complete"], bool), path
            assert type(provider["scanDurationMs"]) is int, path
            assert isinstance(provider["packages"], list), path
            for package in provider["packages"]:
                assert isinstance(package["name"], str), path
                assert isinstance(package["version"], str), path

if kind == "search":
    assert document["query"] == "openssl", path
elif kind == "snapshot":
    assert isinstance(document["scope"], list), path
    assert default_ids <= set(document["scope"]), path
    for field in ("os", "osVersion", "arch"):
        assert isinstance(document["host"][field], str), path
elif kind == "diff":
    for field in ("before", "after", "summary"):
        assert isinstance(document[field], dict), path
    for field in ("changes", "incomparable"):
        assert isinstance(document[field], list), path
PY
}

expect_exit 0 --version >/dev/null
expect_exit 0 --help >/dev/null
expect_exit 0 providers >/dev/null

expect_exit 0 providers --json >"$TMP/providers.json"
check_json providers "$TMP/providers.json"
expect_exit 0 list --json >"$TMP/list.json"
check_json list "$TMP/list.json"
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

expect_exit 0 snapshot diff "$TMP/before.json" "$TMP/after.json" --json >"$TMP/diff.json"
check_json diff "$TMP/diff.json"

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

printf 'SweepPkg smoke checks passed.\n'
