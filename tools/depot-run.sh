#!/usr/bin/env bash
# shellcheck disable=SC2016
set -euo pipefail

RUST="${LIBVIPRS_HOOKS_RUST:-1.99.1}"
CPU="${LIBVIPRS_HOOKS_CPU:-4}"
MEM="${LIBVIPRS_HOOKS_MEM:-8GiB}"
WAIT="${LIBVIPRS_HOOKS_WAIT:-1800}"
SELF_DIR="$(cd "$(dirname "$0")" && pwd)"

say() { printf 'depot-run: %s\n' "$*" >&2; }
die() { say "$*"; exit 1; }

cleangit() {
    env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE -u GIT_PREFIX -u GIT_QUARANTINE_PATH git "$@"
}

preflight() {
    if [ "${LIBVIPRS_HOOKS_SKIP_MARS:-}" = 1 ]; then
        say "=================================================================="
        say "SKIPPED: LIBVIPRS_HOOKS_SKIP_MARS=1, so this hook ran NOTHING."
        say "No format, lint or test check was made. Nothing was run here either."
        say "Run it for real when the depot is back; the merge gate still applies."
        say "=================================================================="
        exit 0
    fi
    command -v busfactory >/dev/null 2>&1 || die "busfactory is not on PATH, so nothing ran. These checks run as busfactory depot passengers and never on this machine."
    if ! busfactory depot status >/dev/null 2>&1; then
        say "the depot does not answer, so nothing ran."
        say "These checks run as depot passengers only, so I'm stopping instead of passing."
        say "busfactory doctor --depot says which part is down."
        exit 1
    fi
}

LUGGAGE=""
cleanup() {
    if [ -n "$LUGGAGE" ]; then rm -rf "$LUGGAGE"; fi
}
trap cleanup EXIT
trap 'exit 130' INT TERM

new_luggage() {
    LUGGAGE="$(mktemp -d "${TMPDIR:-/tmp}/depot-run.XXXXXX")"
}

seal_luggage() {
    local tree commit
    cleangit -C "$LUGGAGE" init -q
    cleangit -C "$LUGGAGE" add -f -A
    tree="$(cleangit -C "$LUGGAGE" write-tree)"
    commit="$(printf 'luggage\n' | GIT_AUTHOR_NAME=depot-run GIT_AUTHOR_EMAIL=depot-run@localhost \
        GIT_COMMITTER_NAME=depot-run GIT_COMMITTER_EMAIL=depot-run@localhost \
        cleangit -C "$LUGGAGE" commit-tree "$tree")"
    cleangit -C "$LUGGAGE" update-ref HEAD "$commit"
}

cache_key() {
    local lane="$1" top="$2" name
    name="$(basename "$top" | tr '[:upper:]' '[:lower:]' | tr -c 'a-z0-9._\n-' '-' | cut -c1-40)"
    printf 'libviprs-%s-%s-%s\n' "$lane" "$name" "$(printf %s "$top" | cksum | cut -d' ' -f1)"
}

PRELUDE='toolchain=$1
shift
rustup toolchain install "$toolchain" --profile minimal -c rustfmt -c clippy >/dev/null
export RUSTUP_TOOLCHAIN=$toolchain CARGO_TERM_COLOR=never CARGO_PROFILE_DEV_DEBUG=0 CARGO_INCREMENTAL=0
rustc --version
uname -m'

HOOK_PASSENGER="$PRELUDE"'
repo=$1
if [ "$repo" = libviprs-tests ]; then
    curl -fsSL -o "$HOME/shellcheck.tar.xz" https://github.com/koalaman/shellcheck/releases/download/v0.9.0/shellcheck-v0.9.0.linux.x86_64.tar.xz
    echo "700324c6dd0ebea0117591c6cc9d7350d9c7c5c287acbad7630fa17b1d4d9e2f  $HOME/shellcheck.tar.xz" | sha256sum -c -
    tar -xJf "$HOME/shellcheck.tar.xz" -C "$HOME"
    export PATH="$HOME/shellcheck-v0.9.0:$PATH"
fi
cd "$repo"
LIBVIPRS_IN_DEPOT=1 exec bash ../hook.sh'

GATE_PASSENGER="$PRELUDE"'
top=$PWD
mkrepo() {
    cd "$top/$1"
    git init -q
    git config core.fileMode true
    git add -f -A
    git -c user.name=gate -c user.email=gate@localhost commit -q -m gate
    while read -r sha name; do
        [ -n "${name:-}" ] || continue
        mkdir -p ".git/refs/tags/$(dirname "$name")"
        printf "%s\n" "$sha" > ".git/refs/tags/$name"
    done < "$top/$2"
    cd "$top"
}
mkrepo libviprs core-tags
mkrepo libviprs-tests tests-tags
export LIBVIPRS_DIR="$top/libviprs" LIBVIPRS_TESTS_DIR="$top/libviprs-tests"
exec bash "$top/depot-suite.sh" "$@"'

PASSENGER_ENV=()

run_passenger() {
    local profile="$1" key="$2" timeout="$3" script="$4" rc=0
    shift 4
    (
        cd "$LUGGAGE"
        env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE -u GIT_PREFIX -u GIT_QUARANTINE_PATH \
            busfactory depot run --profile "$profile" --image rust --platform amd64 \
            --cpu "$CPU" --memory "$MEM" --project libviprs --cache-key "$key" \
            --timeout "$timeout" --queue-timeout "${WAIT}s" --cancel-on-interrupt \
            --env "CARGO_BUILD_JOBS=$CPU" ${PASSENGER_ENV[@]+"${PASSENGER_ENV[@]}"} \
            -- bash -ec "$script" depot-run "$RUST" "$@" < /dev/null
    ) || rc=$?
    if [ "$rc" -ne 0 ]; then
        say "the passenger ended with status $rc, so the check did not pass."
        say "if the depot said it waited longer than its queue timeout, it never started: LIBVIPRS_HOOKS_WAIT is that wait in seconds (now $WAIT), so LIBVIPRS_HOOKS_WAIT=3600 waits an hour."
    fi
    return "$rc"
}

snapshot_tree() {
    local dir="$1" gd idx tree
    gd="$(cleangit -C "$dir" rev-parse --absolute-git-dir)"
    idx="$gd/depot-run-index.$$"
    rm -f "$idx"
    tree="$(
        export GIT_INDEX_FILE="$idx"
        cleangit() { env -u GIT_DIR -u GIT_WORK_TREE -u GIT_PREFIX git "$@"; }
        cleangit -C "$dir" read-tree HEAD
        cleangit -C "$dir" add -u
        cleangit -C "$dir" write-tree
    )"
    rm -f "$idx"
    printf '%s\n' "$tree"
}

pinned_rev() {
    local gitdir_of="$1" tree="$2" file="$3"
    cleangit -C "$gitdir_of" show "$tree:$file" 2>/dev/null \
        | { grep -v -E '^[[:space:]]*(#|$)' || true; } | head -1 | tr -d '[:space:]'
}

have_rev() {
    local core="$1" rev="$2"
    cleangit -C "$core" cat-file -e "$rev^{commit}" 2>/dev/null && return 0
    cleangit -C "$core" fetch -q origin 2>/dev/null || true
    cleangit -C "$core" cat-file -e "$rev^{commit}" 2>/dev/null && return 0
    cleangit -C "$core" fetch -q origin "$rev" 2>/dev/null || true
    cleangit -C "$core" cat-file -e "$rev^{commit}" 2>/dev/null
}

hook_mode() {
    local repo="$1" hookfile="$2"
    [ -f "$hookfile" ] || die "no hook file at $hookfile"
    preflight

    local top main ws tree sib_rev="" core=""
    top="$(cleangit rev-parse --show-toplevel)"
    main="$(cd "$top" && cd "$(dirname "$(cleangit rev-parse --git-common-dir)")" && pwd)"
    ws="$(dirname "$main")"

    if [ -n "${LIBVIPRS_HOOK_TREEISH:-}" ]; then
        tree="$(cleangit -C "$top" rev-parse "${LIBVIPRS_HOOK_TREEISH}^{tree}")"
    else
        tree="$(cd "$top" && git write-tree)"
    fi

    case "$repo" in
        libviprs-tests)
            core="$ws/libviprs"
            sib_rev="$(pinned_rev "$top" "$tree" COUNTERPART_REV)"
            [ -n "$sib_rev" ] || die "COUNTERPART_REV has no revision in the tree being checked"
            ;;
        libviprs-bench)
            core="$ws/libviprs"
            sib_rev="$(cleangit -C "$top" show "$tree:.github/workflows/ci.yml" 2>/dev/null \
                | sed -n 's/^[[:space:]]*LIBVIPRS_REV:[[:space:]]*\([0-9a-f]\{40\}\).*$/\1/p' | head -1)"
            [ -n "$sib_rev" ] || die "LIBVIPRS_REV has no revision in .github/workflows/ci.yml of the tree being checked"
            ;;
        *) : ;;
    esac
    if [ -n "$core" ]; then
        [ -d "$core/.git" ] || [ -f "$core/.git" ] || die "no libviprs checkout at $core (the path dependency)"
        have_rev "$core" "$sib_rev" || die "libviprs revision $sib_rev is not in $core, even after a fetch"
    fi

    new_luggage
    mkdir "$LUGGAGE/$repo"
    cleangit -C "$top" archive --format=tar "$tree" | tar -x -C "$LUGGAGE/$repo"
    if [ -n "$core" ]; then
        mkdir "$LUGGAGE/libviprs"
        cleangit -C "$core" archive --format=tar "$sib_rev" | tar -x -C "$LUGGAGE/libviprs"
    fi
    cp "$hookfile" "$LUGGAGE/hook.sh"
    seal_luggage

    say "running the $repo checks in the depot ($(printf '%.12s' "$tree"))"
    run_passenger lint "$(cache_key "hook-$repo" "$top")" 90m "$HOOK_PASSENGER" "$repo"
}

SCOPE_B64=""
SCOPE_LINT=false

scope_plan() {
    local core="$1" core_tree="$2" tests="$3" tests_tree="$4"
    local gs="$SELF_DIR/gate-scope.sh" pushed tip dir plan rc=0 n=0
    local margs=()
    [ -n "${LIBVIPRS_GATE_CHANGED_FILE:-}" ] || return 0
    [ "${LIBVIPRS_PREPUSH_ALL:-0}" != 1 ] || return 0
    if [ ! -r "$gs" ] || [ ! -r "$LIBVIPRS_GATE_CHANGED_FILE" ]; then
        say "no gate-scope.sh or no list of changed paths, so the whole suite runs"
        return 0
    fi
    pushed="$tests"
    [ "${LIBVIPRS_GATE_REPO:-}" != libviprs ] || pushed="$core"
    dir="$(mktemp -d "${TMPDIR:-/tmp}/depot-run-scope.XXXXXX")"
    for tip in ${LIBVIPRS_GATE_TIPS:-}; do
        n=$((n + 1))
        cleangit -C "$pushed" log -1 --format=%B "$tip" > "$dir/message-$n" 2>/dev/null || true
        margs+=(--message "$dir/message-$n")
    done
    plan="$(bash "$gs" --repo "${LIBVIPRS_GATE_REPO:-}" --changed "$LIBVIPRS_GATE_CHANGED_FILE" \
        --core-git "$core" --core-tree "$core_tree" --tests-git "$tests" --tests-tree "$tests_tree" \
        ${margs[@]+"${margs[@]}"})" || rc=$?
    while [ "$n" -gt 0 ]; do
        rm -f "$dir/message-$n"
        n=$((n - 1))
    done
    rmdir "$dir" 2>/dev/null || true
    if [ "$rc" -eq 3 ]; then
        die "this push is refused, see above"
    fi
    if [ "$rc" -ne 0 ]; then
        say "gate-scope.sh failed (status $rc), so the whole suite runs"
        return 0
    fi
    case "$plan" in
        FULL\|* | "") return 0 ;;
    esac
    if ! grep -qE '^(core\|(test|lib|doc)|tests\|test)\||^ported$' <<<"$plan"; then
        say "gate-scope.sh answered with no target, so the whole suite runs"
        return 0
    fi
    SCOPE_B64="$(printf '%s\n' "$plan" | base64 | tr -d '\n')"
    if grep -qx lint <<<"$plan"; then
        SCOPE_LINT=true
    fi
}

lint_tips() {
    local tip
    local hook="${LIBVIPRS_GATE_LINT_HOOK:-}"
    if [ ! -x "$hook" ]; then
        say "a scoped run lints each tip with the pre-commit hook, and there is none at '$hook'."
        say "Run libviprs-tests/tools/install-hooks.sh."
        return 1
    fi
    for tip in ${LIBVIPRS_GATE_TIPS:-}; do
        say "scoped run: the lint half for ${tip:0:12}"
        LIBVIPRS_HOOK_TREEISH="$tip" "$hook" || return 1
    done
}

gate_mode() {
    preflight
    local core="${LIBVIPRS_DIR:-}" tests="${LIBVIPRS_TESTS_DIR:-}"
    if [ -z "$core" ] || [ -z "$tests" ]; then
        die "gate mode needs LIBVIPRS_DIR and LIBVIPRS_TESTS_DIR"
    fi
    local core_tree tests_tree
    if [ -n "${LIBVIPRS_TESTS_REV:-}" ]; then
        cleangit -C "$tests" fetch -q origin 2>/dev/null || say "could not fetch libviprs-tests, using what is here"
        tests_tree="$(cleangit -C "$tests" rev-parse --verify "${LIBVIPRS_TESTS_REV}^{tree}")" \
            || die "no ${LIBVIPRS_TESTS_REV} in the libviprs-tests checkout at $tests"
    else
        tests_tree="$(snapshot_tree "$tests")"
    fi
    if [ -n "${LIBVIPRS_CORE_REV:-}" ]; then
        local core_rev="$LIBVIPRS_CORE_REV"
        if [ "$core_rev" = pin ]; then
            core_rev="$(pinned_rev "$tests" "$tests_tree" COUNTERPART_REV)"
            [ -n "$core_rev" ] || die "COUNTERPART_REV has no revision in the harness being gated"
        fi
        have_rev "$core" "$core_rev" || die "libviprs revision $core_rev is not in $core, even after a fetch"
        core_tree="$(cleangit -C "$core" rev-parse --verify "${core_rev}^{tree}")"
    else
        core_tree="$(snapshot_tree "$core")"
    fi

    scope_plan "$core" "$core_tree" "$tests" "$tests_tree"
    if [ -n "$SCOPE_B64" ]; then
        PASSENGER_ENV+=(--env "LIBVIPRS_GATE_SCOPE=$SCOPE_B64")
    fi

    new_luggage
    mkdir "$LUGGAGE/libviprs" "$LUGGAGE/libviprs-tests"
    cleangit -C "$core" archive --format=tar "$core_tree" | tar -x -C "$LUGGAGE/libviprs"
    cleangit -C "$tests" archive --format=tar "$tests_tree" | tar -x -C "$LUGGAGE/libviprs-tests"
    cleangit -C "$core" for-each-ref --format='%(objectname) %(refname:strip=2)' refs/tags > "$LUGGAGE/core-tags"
    cleangit -C "$tests" for-each-ref --format='%(objectname) %(refname:strip=2)' refs/tags > "$LUGGAGE/tests-tags"
    cp "$SELF_DIR/depot-suite.sh" "$LUGGAGE/depot-suite.sh"
    seal_luggage

    say "shipping libviprs ($(printf '%.12s' "$core_tree")) and libviprs-tests ($(printf '%.12s' "$tests_tree")) to the depot"
    local rc=0
    run_passenger unit-test "$(cache_key gate "$PWD")" 150m "$GATE_PASSENGER" ${@+"$@"} || rc=$?
    if [ "$rc" -eq 0 ] && [ "$SCOPE_LINT" = true ]; then
        lint_tips || rc=$?
    fi
    return "$rc"
}

clean_mode() {
    [ $# -eq 0 ] || die "usage: depot-run.sh clean"
    command -v busfactory >/dev/null 2>&1 || die "busfactory is not on PATH, so no cache was dropped."
    local top key repo
    top="$(cleangit rev-parse --show-toplevel 2>/dev/null || pwd)"
    for repo in libviprs libviprs-tests libviprs-bench; do
        key="$(cache_key "hook-$repo" "$top")"
        busfactory depot cache drop "$key" --reason "tools/depot-run.sh clean" || say "could not drop $key"
    done
    key="$(cache_key gate "$top")"
    busfactory depot cache drop "$key" --reason "tools/depot-run.sh clean" || say "could not drop $key"
}

cmd="${1:-}"
[ $# -gt 0 ] && shift
case "$cmd" in
    hook)
        [ $# -eq 2 ] || die "usage: depot-run.sh hook REPO HOOKFILE"
        hook_mode "$1" "$2"
        ;;
    gate) gate_mode "$@" ;;
    clean) clean_mode "$@" ;;
    *)
        die "usage: depot-run.sh hook REPO HOOKFILE | gate ARGS... | clean"
        ;;
esac
