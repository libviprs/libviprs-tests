#!/usr/bin/env bash
set -euo pipefail

# ---------------------------------------------------------------------------
# install-hooks.sh: install git hooks for every repo in the libviprs org.
#
# THE CONTRACT
#
# There are two hooks and the split between them is by cost, not by taste.
#
#   pre-commit  the LINT HALF of a repo's CI. `mirror_jobs` below names, per
#               repo, the CI jobs this hook stands in for. It runs every `run:`
#               step in those jobs, except the ones `exempt_steps` names with a
#               reason. So a clean pre-commit means those jobs will be clean.
#
#   pre-push    the TEST HALF: tools/run-tests.sh, in the repos that suite
#               actually holds (`has_suite_slot`, libviprs/libviprs#691). The
#               acadsharp-rs-tests suite has a gate of its own, and the
#               acadsharp-rs and acadrust pushes run it with their tree in
#               their slot (acadsharp-rs-tests#26).
#
#   deferred_jobs names every CI job that is in neither half, and why. Between
#               the two lists every job in a repo's workflow is accounted for,
#               and tests/install_hooks_mirror_ci.rs goes red on a job that is
#               in neither, so a new CI job cannot slip past unnoticed.
#
# WHERE THEY RUN (libviprs-tests#311)
#
#   For libviprs, libviprs-tests and libviprs-bench (`mars_repo` below) both
#   hooks run on MARS through tools/mars-run.sh, and nothing runs cargo, clippy
#   or docker on the machine that is committing. pre-commit ships the STAGED
#   tree (not the working tree, so no untracked file and no case-insensitive
#   bind mount) and runs the generated checks in a toolchain container there;
#   pre-push ships the trees and runs tools/run-tests.sh there. If MARS can't be
#   reached the hook fails and names LIBVIPRS_HOOKS_SKIP_MARS=1, which skips
#   loudly. It never falls back to running here.
#
#   Test-first commits: pre-commit runs no tests, so a red commit that compiles
#   passes it. pre-push runs the suite unless the tip commit carries a
#   `Red-tests: <issue>` trailer (in the last paragraph), then only the
#   compile-and-lint half. Only the
#   tip counts, so the fix on top brings the full suite back. --no-verify is
#   not part of normal work.
#
#   Repos not on that list are untouched: libviprs-cli is another change's, and
#   the doc site, the dependency inputs and the forks need node, ruff and pytest
#   which the MARS toolchain image does not carry.
#
# WHY THE SPLIT FALLS WHERE IT DOES
#
# Measured in this repo on 2026-09-02, warm target directory, Apple M-series:
# the lint half is 39s (fmt 1s, five clippy cells 36s, the ported clippy scope
# 1s, shellcheck 1s) and `cargo test` alone is 279s, before the pre-push gate
# has even built its image. A commit costs 39s and a push costs minutes, which
# is the trade that keeps people off `--no-verify` (libviprs/libviprs#683).
# Anything that runs a test binary is therefore on push, with one deliberate
# exception argued from the same measurement:
#
#   libviprs-org's CI is six node scripts, one shell diff and a small cargo
#   extractor, and it runs in seconds. Splitting that buys nothing and leaving
#   half of it unguarded locally costs something, so the pre-commit hook there
#   mirrors the whole workflow bar one job: `msrv` clones libviprs to read its
#   rust-version, and reaching the network is not something a pre-commit hook
#   should do, so it is deferred rather than mirrored.
#   libviprs-dep is the same story at 2s, and all of its jobs are mirrored.
#
# The lists here are not maintained by hand and hope. `install_hooks_mirror_ci`
# runs the generated hook with recording stand-ins in front of every tool it
# shells out to, and compares what it actually invoked against the workflow.
# Grepping either file would be worth nothing, which is the standing lesson of
# libviprs/libviprs#695.
#
# Usage:  ./tools/install-hooks.sh [REPO...]  # from libviprs-tests/; REPO names
#                                             # limit the install to those repos
#         ./libviprs-tests/tools/install-hooks.sh   # from the workspace root
#         ./tools/install-hooks.sh --describe # print the contract, install
#                                             # nothing (this is what the
#                                             # guard reads)
#
# Repos are found as siblings of this checkout's parent directory.
# ---------------------------------------------------------------------------

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
WORKSPACE_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

REPOS=(
    "$WORKSPACE_ROOT/libviprs"
    "$WORKSPACE_ROOT/libviprs-cli"
    "$WORKSPACE_ROOT/libviprs-tests"
    "$WORKSPACE_ROOT/libviprs-bench"
    "$WORKSPACE_ROOT/libviprs-org"
    "$WORKSPACE_ROOT/libviprs-dep"
    "$WORKSPACE_ROOT/pdfium-render"
    "$WORKSPACE_ROOT/acadsharp-rs-tests"
    "$WORKSPACE_ROOT/acadsharp-rs"
    "$WORKSPACE_ROOT/acadrust"
)

# ---------------------------------------------------------------------------
# Where each repo keeps its workflow. Everything but the pdfium fork uses the
# same path; the fork carries upstream's file name.
# ---------------------------------------------------------------------------
workflow_for_repo() {
    case "$1" in
        pdfium-render) printf '%s\n' ".github/workflows/build_test.yml" ;;
        *)             printf '%s\n' ".github/workflows/ci.yml" ;;
    esac
}

# Some workflows check the repo out into a named subdirectory so a sibling can
# sit beside it, which puts that prefix on every path in those jobs' commands.
# Locally the repo IS the working directory, so the prefix comes off.
ci_checkout_path() {
    case "$1" in
        libviprs-bench) printf '%s\n' "libviprs-bench" ;;
        libviprs-org)   printf '%s\n' "libviprs-org" ;;
        *)              : ;;
    esac
}

# ---------------------------------------------------------------------------
# Which CI jobs the pre-commit hook stands in for.
# ---------------------------------------------------------------------------
mirror_jobs() {
    case "$1" in
        libviprs)       printf '%s\n' check ;;
        libviprs-cli)   printf '%s\n' check ;;
        libviprs-tests) printf '%s\n' lint feature-cells ported-tests ;;
        libviprs-bench) printf '%s\n' check ;;
        # The whole workflow, on the cost argument in the header.
        libviprs-org)   printf '%s\n' sync extract test-flags gen-op-sections ;;
        libviprs-dep)   printf '%s\n' lint test shellcheck ;;
        # Nothing. The fork's CI runs no lint at all, so there is nothing here
        # to mirror; see the note above write_pdfium_pre_commit.
        pdfium-render)  : ;;
        # The suite and the crate it tests: the `check` job is the lint half
        # (fmt, clippy and a script lint). `test` is the test half, run by the
        # suite's gate.
        acadsharp-rs-tests) printf '%s\n' check ;;
        acadsharp-rs)       printf '%s\n' check ;;
        # Nothing. The fork's CI runs no lint at all.
        acadrust)       : ;;
        *)              : ;;
    esac
}

# Every CI job that is in neither half, and why. `job<TAB>reason`.
deferred_jobs() {
    case "$1" in
        libviprs)
            printf '%s\t%s\n' \
                msrv 'pinned to a 1.99 toolchain, and checking with the toolchain you happen to have installed answers a different question' \
                docs 'rustdoc over every feature; it cannot fail on anything the clippy cells pass' \
                test 'the test half' \
                integration-test 'the test half, and it lays this harness down beside the core' \
                pvec-gate-fidelity 'the test half: it runs test binaries, which the pre-push gate runs' \
                pvec-gate-view 'the test half: it runs test binaries, which the pre-push gate runs' \
                pvec-gate-classification 'the test half: it runs test binaries, which the pre-push gate runs' \
                pvec-gate-determinism 'the test half: it runs test binaries, which the pre-push gate runs'
            ;;
        libviprs-cli)
            printf '%s\t%s\n' \
                msrv 'pinned to a 1.99 toolchain, so a local run answers a different question' \
                test 'the test half'
            ;;
        libviprs-tests)
            printf '%s\t%s\n' \
                test 'the test half; 279s measured, and the pre-push gate runs it' \
                test-pdfium 'the test half, and it needs libpdfium.so installed' \
                cli-differential 'the test half; 18 vips-differential binaries plus the CLI-driven PMTiles cell, against the cli at CLI_COUNTERPART_REV' \
                pmtiles-interop 'the test half, and it downloads a pinned go-pmtiles release and runs the real binary against an archive libviprs generated' \
                hook-mirror 'the job that holds these hooks to every repo'"'"'s CI, which needs every repo laid down side by side'
            ;;
        libviprs-bench)
            printf '%s\t%s\n' \
                test 'the test half, and linking it needs libvips on the linker path rather than merely installed'
            ;;
        libviprs-org)
            printf '%s\t%s\n' \
                msrv 'clones libviprs over the network to read its rust-version, and a pre-commit hook should not reach the network; the floor it checks is prose on a page rather than something a local build could contradict'
            ;;
        libviprs-dep) : ;;
        pdfium-render)
            printf '%s\t%s\n' \
                build 'upstream'"'"'s file: one job of 205 compatibility cells plus a wasm-pack build, and it runs no lint at all'
            ;;
        acadsharp-rs-tests)
            printf '%s\t%s\n' \
                msrv 'pinned to a 1.99 toolchain, so a local run answers a different question' \
                docs 'rustdoc over every feature; it cannot fail on anything the clippy cells pass' \
                test 'the test half; tools/run-tests.sh is the pre-push gate and runs the same cargo lines in a stock rust container' \
                native-linux-x64 'the test half: the native lane on a stock runner, which fetches the native archive by hash and clones the core and the fork' \
                native-mac-arm64 'the test half, on a macOS runner that a local commit cannot stand in for, and it fetches the native archive' \
                native-linux-x64-lsan 'the test half: a nightly toolchain with the leak sanitizer over the native boundary, far too slow for a commit' \
                parity 'the test half: it runs tools/run-tests.sh --in-ci, which is the pre-push gate itself' \
                native-plan 'plans the native matrix from NATIVE_ARTIFACT.toml and runs nothing a hook could mirror; it only feeds native-matrix' \
                native-matrix 'the test half: every published native target, shared and static, on the runner each one needs' \
                native-compare 'the test half: compares the cell results the native jobs upload, so it has nothing to run without them' \
                miri 'the test half: a nightly toolchain with miri over the pure-Rust parsers, which is minutes per run'
            ;;
        acadsharp-rs)
            printf '%s\t%s\n' \
                msrv 'pinned to a 1.99 toolchain, so a local run answers a different question' \
                docs 'rustdoc over every feature; it cannot fail on anything the clippy cells pass' \
                test 'the test half, and it fetches the native archive' \
                suite 'the test half: the pre-push gate is the suite'"'"'s tools/run-tests.sh with this tree in its slot'
            ;;
        acadrust)
            printf '%s\t%s\n' \
                test 'the test half' \
                suite 'the test half: the pre-push gate is the suite'"'"'s tools/run-tests.sh with the fork'"'"'s tree in its slot; it replaced conformance (acadrust#18)'
            ;;
        *) : ;;
    esac
}

# Steps inside a mirrored job that the hook deliberately does not run, and why.
# `step<TAB>reason`, where step is the workflow step's `name:` when it has one
# and its `run:` text when it does not. A stale entry here is a failure too:
# the guard requires every one of these to still match a step CI actually runs.
exempt_steps() {
    case "$1" in
        libviprs)
            printf '%s\t%s\n' \
                'cargo build --features s3' 'there to prove a deprecated feature alias still resolves, which the manifest settles without a whole extra build on every commit'
            ;;
        libviprs-cli)
            printf '%s\t%s\n' \
                'Clone libviprs (matching branch or main)' 'CI has to fetch the core to get a sibling; locally it already is one, which is the layout this script assumes'
            ;;
        libviprs-tests)
            printf '%s\t%s\n' \
                'Fetch libvips reference suite at pinned revision' 'a network fetch of the pinned reference suite, so it is setup rather than a check' \
                './tools/run_ported_cells.sh --require-fixtures' 'this one runs the ported cells, so it is the test half, and it needs the fixtures the fetch above brings down'
            ;;
        libviprs-bench)
            printf '%s\t%s\n' \
                'Clone libviprs core (sibling path dep)' 'CI has to fetch the core to get a sibling; locally it already is one' \
                'Install libvips' 'apt-get on the runner image; locally libvips is a prerequisite, and the cells below fail loudly without it'
            ;;
        libviprs-org)
            printf '%s\t%s\n' \
                'Resolve the pinned counterpart revision' 'reads the pin and writes it to GITHUB_OUTPUT for a later step to consume, and that file has no local meaning; sync-pin.test.js below is the part of this step that checks anything, and the hook runs it' \
                'Advisory — has libviprs-cli main moved past the pin?' 'continue-on-error, and it git ls-remotes github.com to report drift; a warning that cannot fail the job is not a check, and a hook should not reach the network'
            ;;
        libviprs-dep)
            printf '%s\t%s\n' \
                'pip install ruff' 'installs the tool rather than checking anything; the hook fails loudly if ruff is not on PATH' \
                'pip install pytest pyyaml' 'same, for pytest; pyyaml rides along because pdfium/tests/test_release_workflow.py importorskips it, and without it those tests skipped while the job looked green'
            ;;
        *) : ;;
    esac
}

# ---------------------------------------------------------------------------
# What the pre-commit hook runs, in order; the first failure aborts.
#
# These have to be the mirrored jobs' steps, minus the exemptions above, or
# tests/install_hooks_mirror_ci.rs fails naming what drifted. `cargo clippy`
# already does `cargo check`'s work, so where a job runs both over the same
# features only the clippy line is here; libviprs-bench is the exception,
# because three of its four check cells have no clippy pass to hide behind.
#
# A step may carry a condition, written `test%%skip note%%command`. Only
# libviprs-org needs one, and it mirrors a step-level `if:` in the workflow.
# ---------------------------------------------------------------------------

# The core lints the default cell and eleven feature-gated ones. Each of the
# latter is in CI because the default pass compiles none of that code, and the
# list sat at two of them for as long as a comment was the only thing asking
# anyone to keep it in step (libviprs/libviprs#715).
LIBVIPRS_STEPS=(
    "cargo fmt -- --check"
    "cargo clippy --all-targets -- -D warnings -W clippy::incompatible_msrv -W deprecated"
    "cargo clippy --all-targets --features pdfium -- -D warnings -W clippy::incompatible_msrv -W deprecated"
    "cargo clippy --all-targets --features object-store-sink -- -D warnings -W clippy::incompatible_msrv -W deprecated"
    "cargo clippy --all-targets --features svg -- -D warnings -W clippy::incompatible_msrv -W deprecated"
    "cargo clippy --all-targets --features jxl -- -D warnings -W clippy::incompatible_msrv -W deprecated"
    "cargo clippy --all-targets --features jp2k -- -D warnings -W clippy::incompatible_msrv -W deprecated"
    "cargo clippy --all-targets --features avif -- -D warnings -W clippy::incompatible_msrv -W deprecated"
    "cargo clippy --all-targets --features packfile -- -D warnings -W clippy::incompatible_msrv -W deprecated"
    "cargo clippy --all-targets --features serde -- -D warnings -W clippy::incompatible_msrv -W deprecated"
    "cargo clippy --all-targets --features tracing -- -D warnings -W clippy::incompatible_msrv -W deprecated"
    "cargo clippy -p libviprs-dwg-acadsharp --all-targets -- -D warnings -W clippy::incompatible_msrv -W deprecated"
    "cargo clippy --all-targets --features dwg-acadrust -- -D warnings -W clippy::incompatible_msrv -W deprecated"
    "cargo clippy --all-targets --features pvec-normalized -- -D warnings -W clippy::incompatible_msrv -W deprecated"
    "cargo clippy --all-targets --features pvec-spline -- -D warnings -W clippy::incompatible_msrv -W deprecated"
    "cargo clippy --all-targets --features pvec-raster -- -D warnings -W clippy::incompatible_msrv -W deprecated"
    "cargo clippy --all-targets --features pvec-write -- -D warnings -W clippy::incompatible_msrv -W deprecated"
    "cargo clippy --all-targets --features pvec-convert -- -D warnings -W clippy::incompatible_msrv -W deprecated"
    "cargo clippy --all-targets --features pvec-convert,pvec-raster -- -D warnings -W clippy::incompatible_msrv -W deprecated"
    "cargo clippy --all-targets --features pvec-raster-thumbnail -- -D warnings -W clippy::incompatible_msrv -W deprecated"
    "cargo clippy --all-targets --features jbig2 -- -D warnings -W clippy::incompatible_msrv -W deprecated"
)

# The cli lints thirteen configurations (libviprs-cli#48, #64). The bare pass IS
# the pdfium pass, because pdfium is the cli's default feature, and the
# `--no-default-features` one is the only build that ever compiles the
# `#[cfg(not(feature = "pdfium"))]` halves. #64 added one cell per forwarded
# codec and sink feature, plus `full`.
LIBVIPRS_CLI_STEPS=(
    "cargo fmt -- --check"
    "cargo clippy --all-targets -- -D warnings -W clippy::incompatible_msrv -W deprecated"
    "cargo clippy --all-targets --features tracing -- -D warnings -W clippy::incompatible_msrv -W deprecated"
    "cargo clippy --all-targets --features packfile -- -D warnings -W clippy::incompatible_msrv -W deprecated"
    "cargo clippy --all-targets --features s3 -- -D warnings -W clippy::incompatible_msrv -W deprecated"
    "cargo clippy --all-targets --features avif -- -D warnings -W clippy::incompatible_msrv -W deprecated"
    "cargo clippy --all-targets --features svg -- -D warnings -W clippy::incompatible_msrv -W deprecated"
    "cargo clippy --all-targets --features jxl -- -D warnings -W clippy::incompatible_msrv -W deprecated"
    "cargo clippy --all-targets --features jp2k -- -D warnings -W clippy::incompatible_msrv -W deprecated"
    "cargo clippy --all-targets --features object-store-sink -- -D warnings -W clippy::incompatible_msrv -W deprecated"
    "cargo clippy --all-targets --features pdfium-static -- -D warnings -W clippy::incompatible_msrv -W deprecated"
    "cargo clippy --all-targets --features dwg-acadsharp -- -D warnings -W clippy::incompatible_msrv -W deprecated"
    "cargo clippy --all-targets --features full -- -D warnings -W clippy::incompatible_msrv -W deprecated"
    "cargo clippy --all-targets --no-default-features -- -D warnings -W clippy::incompatible_msrv -W deprecated"
)

# This harness. The feature cells are the `feature-cells` matrix expanded; the
# ported step is scoped through tools/run_ported_cells.sh because the deferred
# codec cells do not compile, so `--all-targets` cannot carry that feature
# (issue #77). shellcheck is here because the `lint` job runs it and this hook
# did not, which left the one check that reads the hook's own shell to CI.
LIBVIPRS_TESTS_STEPS=(
    "cargo fmt -- --check"
    "cargo clippy --all-targets -- -D warnings"
    "cargo clippy --all-targets --features object-store-sink -- -D warnings"
    "cargo clippy --all-targets --features packfile -- -D warnings"
    "cargo clippy --all-targets --features tracing -- -D warnings"
    "cargo clippy --all-targets --features jxl -- -D warnings"
    "cargo clippy --all-targets --features avif -- -D warnings"
    "cargo clippy --all-targets --features svg -- -D warnings"
    "cargo clippy --all-targets --features jp2k -- -D warnings"
    "cargo clippy --all-targets --features pvec-raster -- -D warnings"
    "cargo clippy --all-targets --features pdfium-static -- -D warnings"
    "./tools/run_ported_cells.sh --clippy"
    "shellcheck tools/*.sh tools/hooks/pre-push"
)

# libviprs-bench has no `cargo fmt` line in CI, so there is none here: a hook
# step CI does not have is drift in the other direction and the guard refuses
# it. Its check job is four `cargo check` cells and one clippy, and the checks
# are not redundant with the clippy the way they are elsewhere, because that
# clippy pass covers only the `libvips` feature.
LIBVIPRS_BENCH_STEPS=(
    "cargo check --lib --bins --tests"
    "cargo check --lib --bins --tests --features libvips"
    "cargo check --lib --bins --features pdfium"
    "cargo check --lib --bins --features polars"
    "cargo clippy --lib --tests --features libvips"
)

# The doc site. Not Rust, and the jobs are regenerate-and-assert-no-drift
# gates, which is exactly the check you want before a commit rather than after
# it: they catch "you edited the source and did not re-run the generator".
#
# The sync step is conditional, and it is the only one that is. CI's used to
# be too, with a skip arm that printed a note; libviprs-org#63 removed that so
# the gate stops passing by skipping, and it now runs unconditionally against a
# checkout pinned to CLI_COUNTERPART_REV. The local condition is a different
# question that is still worth asking: whether the sibling is checked out at
# all, since a contributor who has only this repo should still be able to
# commit. Unlike CI's, this hook's sibling is whatever you have checked out
# rather than the pinned revision, so a green here is a weaker claim than a
# green there. The note it prints says so.
LIBVIPRS_ORG_STEPS=(
    "node cli/tools/sync-pin.test.js"
    "test -d ../libviprs-cli%%no libviprs-cli sibling, so the frozen-copy sync check has nothing to compare. CI has no skip arm here and runs it against the pinned checkout; skipping is local-only, so you can commit without the cli%%cli/tools/sync-cli-src.sh --check"
    "cargo run --manifest-path cli/tools/extract-snippets/Cargo.toml"
    "git diff --exit-code cli/js/snippets.generated.json"
    "cd cli/tools/extract-snippets && cargo test --quiet"
    "node cli/tools/test-flags/test.js"
    "node cli/tools/test-flags/anchors.js"
    "node cli/tools/gen-op-sections/index.js --out cli/tools/gen-op-sections/generated-op-sections.html"
    "git diff --exit-code cli/tools/gen-op-sections/generated-op-sections.html"
    "node cli/tools/gen-op-sections/placeholder-substitution.test.js"
    "node cli/tools/gen-op-sections/hand-authored.test.js"
)

# The dependency build inputs. Python and shell rather than Rust, and the
# whole workflow runs in about 2s locally, so all of it is here.
#
# That repo used to ship its own installer, writing a hook whose lint step was
# skipped whenever the tool was missing, which is the false green this whole
# file exists to refuse. It was retired in libviprs-dep#36, so this is now the
# only installer writing its hook.
#
# None of these name a dependency directory any more. libviprs-dep#34 added a
# second one (zstd/) and found that every step there said pdfium/, so a new
# dependency landed lint-free; the paths are discovered from the tree now, and
# this list follows. shellcheck goes through a tracked script for a reason
# that belongs here rather than there: install_hooks_mirror_ci refuses to
# stand in for a multi-line `run:` block, and an exempted step is one this
# hook does not run, so an inline block would have quietly taken shellcheck
# back out of the local gate.
#
# CI runs pytest on 3.9 and on 3.12; the hook runs it on whatever `pytest`
# resolves to, which is one of the two cells rather than both.
LIBVIPRS_DEP_STEPS=(
    "ruff check ."
    "ruff format --check ."
    "tools/shellcheck-all.sh"
    "pytest -v"
)

# The suite. Its `check` job also runs `cargo clippy` over the `acadrust`
# feature, because feature-gated code is invisible to the default pass.
ACADSHARP_RS_TESTS_STEPS=(
    "cargo fmt -- --check"
    "cargo clippy --locked --all-targets -- -D warnings -W clippy::incompatible_msrv -W deprecated"
    "cargo clippy --locked --all-targets --features acadrust -- -D warnings"
    "shellcheck tools/counterpart.sh tools/no_dotnet_proof.sh tools/lsan_cell.sh"
)

# The crate: fmt and two clippy cells, the default one and `link-static`.
ACADSHARP_RS_STEPS=(
    "cargo fmt -- --check"
    "cargo clippy --all-targets -- -D warnings -W clippy::incompatible_msrv -W deprecated"
    "cargo clippy --all-targets --features link-static -- -D warnings -W clippy::incompatible_msrv -W deprecated"
)

steps_for_repo() {
    case "$1" in
        libviprs)       printf '%s\n' "${LIBVIPRS_STEPS[@]}" ;;
        libviprs-cli)   printf '%s\n' "${LIBVIPRS_CLI_STEPS[@]}" ;;
        libviprs-tests) printf '%s\n' "${LIBVIPRS_TESTS_STEPS[@]}" ;;
        libviprs-bench) printf '%s\n' "${LIBVIPRS_BENCH_STEPS[@]}" ;;
        libviprs-org)   printf '%s\n' "${LIBVIPRS_ORG_STEPS[@]}" ;;
        libviprs-dep)   printf '%s\n' "${LIBVIPRS_DEP_STEPS[@]}" ;;
        acadsharp-rs-tests) printf '%s\n' "${ACADSHARP_RS_TESTS_STEPS[@]}" ;;
        acadsharp-rs)   printf '%s\n' "${ACADSHARP_RS_STEPS[@]}" ;;
        *)              : ;;
    esac
}

# ---------------------------------------------------------------------------
# Which repos get the pre-push gate
# ---------------------------------------------------------------------------
# The gate runs tools/run-tests.sh, whose image holds the core crate and this
# harness and nothing else, so those two are the only repos where a green
# verdict says anything about the commits going out. libviprs-cli used to get
# the hook as well and paid a full image build plus a suite run for an answer
# that could not fail on its own change, which is exactly the trade that
# teaches people to reach for --no-verify (libviprs/libviprs#691).
#
# The cli is not left unguarded: the dedicated `cli-differential` CI job lays
# it down at CLI_COUNTERPART_REV and runs with VIPRS_REQUIRE_CLI=1, so a silent
# skip there is a hard panic (tests/common/cli.rs, CLI_CONTRACT.md §7). What
# goes away is a local promise the suite could not keep. The same is true of
# the three repos added since: the image holds no bench, no doc site and no
# pdfium build inputs.
#
# tests/install_hooks_pre_push_slots.rs runs this script against a stand-in
# workspace and pins the answer per repo. It also asks run-tests.sh whether it
# has grown a cli slot, so giving the suite one turns that guard red pointing
# back here rather than leaving the two facts to drift.
has_suite_slot() {
    case "$1" in
        libviprs|libviprs-tests) return 0 ;;
        # The suite's gate is tools/run-tests.sh in acadsharp-rs-tests. A push
        # from the suite runs the pushed tree's copy, and a push from either
        # engine runs it with that tree in the engine's slot.
        acadsharp-rs-tests|acadsharp-rs|acadrust) return 0 ;;
        *)                       return 1 ;;
    esac
}

# Which repos run their hooks on MARS (libviprs-tests#311). Their pre-commit
# hook ships the staged tree to MARS and runs the generated checks there, and
# their pre-push hook runs the suite there. Nothing runs cargo or docker on the
# machine that is committing. The rest are left as they were: libviprs-cli is
# another change's, and the doc site, the dependency inputs and the forks need
# node, ruff and pytest, which the MARS toolchain image does not carry.
mars_repo() {
    case "$1" in
        libviprs|libviprs-tests|libviprs-bench) return 0 ;;
        *)                                      return 1 ;;
    esac
}

# The comment line every hook this script writes carries. It is what tells our
# own output apart from a hook somebody wrote by hand.
INSTALLER_MARKER="Installed by libviprs-tests/tools/install-hooks.sh"

# ---------------------------------------------------------------------------
# --describe: print the contract and install nothing.
#
# The guard reads this rather than the arrays, so the script stays the single
# place any of it is written down and the guard is still driving the real
# thing rather than parsing it.
# ---------------------------------------------------------------------------
describe() {
    local repo_dir repo name reason job
    for repo_dir in "${REPOS[@]}"; do
        repo="$(basename "$repo_dir")"
        printf 'repo\t%s\n' "$repo"
        printf 'workflow\t%s\t%s\n' "$repo" "$(workflow_for_repo "$repo")"
        if name="$(ci_checkout_path "$repo")" && [ -n "$name" ]; then
            printf 'checkout-path\t%s\t%s\n' "$repo" "$name"
        fi
        while IFS= read -r job; do
            [ -z "$job" ] && continue
            printf 'mirror\t%s\t%s\n' "$repo" "$job"
        done < <(mirror_jobs "$repo")
        while IFS=$'\t' read -r job reason; do
            [ -z "$job" ] && continue
            printf 'defer\t%s\t%s\t%s\n' "$repo" "$job" "$reason"
        done < <(deferred_jobs "$repo")
        while IFS=$'\t' read -r job reason; do
            [ -z "$job" ] && continue
            printf 'exempt\t%s\t%s\t%s\n' "$repo" "$job" "$reason"
        done < <(exempt_steps "$repo")
        if has_suite_slot "$repo"; then
            printf 'prepush\t%s\tyes\n' "$repo"
        else
            printf 'prepush\t%s\tno\n' "$repo"
        fi
        if mars_repo "$repo"; then
            printf 'mars\t%s\tyes\n' "$repo"
        else
            printf 'mars\t%s\tno\n' "$repo"
        fi
    done
}

if [ "${1:-}" = "--describe" ]; then
    describe
    exit 0
fi
# Repo names on the command line limit the install to those repos, so one repo
# can move to a new hook without rewriting the rest.
ONLY=("$@")
for name in ${ONLY[@]+"${ONLY[@]}"}; do
    case "$name" in
        -*) echo "usage: $0 [--describe] [REPO...]" >&2; exit 2 ;;
    esac
done

# A repo that no longer gets the gate must not keep the copy an older version
# of this script left in it. Nothing but this script writes to .git/hooks, so
# "stop writing it" on its own leaves the misleading gate running in every
# clone it already reached, for as long as that clone lives.
drop_generated_pre_push() {
    local hooks_dir="$1"
    local pre_push="$hooks_dir/pre-push"

    [ -f "$pre_push" ] || return 0
    if grep -q "$INSTALLER_MARKER" "$pre_push"; then
        rm -f "$pre_push"
        echo "        removed the pre-push hook an older install left here"
    else
        echo "        left a pre-push hook this script did not write alone"
    fi
}

write_pre_commit() {
    local hooks_dir="$1"
    local repo_name="$2"
    local pre_commit="$hooks_dir/pre-commit"

    {
        cat << HEAD
#!/usr/bin/env bash
set -euo pipefail

# Pre-commit hook: the lint half of this repo's CI, which is the jobs
# install-hooks.sh lists under mirror_jobs for $repo_name. Tests run on push.
# $INSTALLER_MARKER
# To update it, edit that script and re-run it. To skip (emergency only):
#   git commit --no-verify

HEAD
        if mars_repo "$repo_name"; then
            cat << MARSHEAD
# This hook runs on MARS, not here (libviprs-tests#311). The first time through
# it hands itself and the staged tree to tools/mars-run.sh, which runs this very
# file inside the toolchain container there with LIBVIPRS_ON_MARS=1, so the
# commands below are the same ones on both sides and nothing here runs cargo.
# If MARS is down: LIBVIPRS_HOOKS_SKIP_MARS=1 git commit ... skips it, loudly.
# Never --no-verify for that. A test-first commit that is meant to be red needs
# nothing special here: this hook runs no tests, only format and lint.
if [ "\${LIBVIPRS_ON_MARS:-}" != 1 ]; then
    MARS_RUN="$SCRIPT_DIR/mars-run.sh"
    TREE_RUNNER="\$(git rev-parse --show-toplevel)/tools/mars-run.sh"
    if [ -x "\$TREE_RUNNER" ]; then MARS_RUN="\$TREE_RUNNER"; fi
    # The seam the guards use to stand in for MARS. Not a way to run locally:
    # the runner it names is what decides where anything runs.
    if [ -n "\${LIBVIPRS_HOOKS_MARS_RUN:-}" ]; then MARS_RUN="\$LIBVIPRS_HOOKS_MARS_RUN"; fi
    if [ ! -x "\$MARS_RUN" ]; then
        echo "pre-commit: no executable mars-run.sh at \$MARS_RUN" >&2
        echo "Re-run libviprs-tests/tools/install-hooks.sh, or restore that checkout." >&2
        exit 1
    fi
    exec "\$MARS_RUN" hook $repo_name "\$0"
fi

MARSHEAD
        fi
        cat << HEAD2
echo "Running pre-commit checks (the lint half of CI)..."

HEAD2
        # One command per CI step, so a failure prints exactly which CI line it
        # would have flunked.
        local step guard note cmd
        while IFS= read -r step; do
            [ -z "$step" ] && continue
            if [[ "$step" == *"%%"* ]]; then
                guard="${step%%\%\%*}"
                cmd="${step##*%%}"
                note="${step#*%%}"
                note="${note%%\%\%*}"
                cat <<HOOK
if $guard; then
HOOK
                emit_step "$cmd" "    "
                cat <<HOOK
else
    echo "  skipping: $cmd"
    echo "    $note"
fi

HOOK
            else
                emit_step "$step" ""
                printf '\n'
            fi
        done < <(steps_for_repo "$repo_name")

        if [ -z "$(steps_for_repo "$repo_name")" ]; then
            echo 'echo "  (this repo'"'"'s CI runs no lint, so there is nothing to mirror here)"'
        fi
        echo 'echo "Pre-commit checks passed. Tests run on push."'
    } > "$pre_commit"
    chmod +x "$pre_commit"
}

# One step of the generated hook. `$2` is the indent, so a conditional step
# nests without the heredoc having to know.
#
# The subshell around the command is load-bearing twice over. `if ! cd x &&
# cargo test` parses as `(! cd x) && (cargo test)`, so with the `cd` working
# the second half never runs at all and the step reports a pass having done
# nothing, which is the exact false green these hooks exist to refuse. And a
# `cd` that is not contained moves the working directory for every step after
# it. `( ... )` fixes both.
emit_step() {
    local cmd="$1"
    local pad="$2"
    local hint="Fix and re-stage. (This command is a CI step; if it passes"

    case "$cmd" in
        "cargo fmt"*) hint="Run 'cargo fmt' and re-stage. (This command is a CI step; if it passes" ;;
        "ruff format"*) hint="Run 'ruff format pdfium/' and re-stage. (This command is a CI step; if it passes" ;;
        "git diff --exit-code"*) hint="Re-run the generator above and commit what it wrote. (This command is a CI step; if it passes" ;;
    esac

    cat <<HOOK
${pad}echo "  $cmd"
${pad}if ! ( $cmd ); then
${pad}    echo ""
${pad}    echo "Failed: $cmd"
${pad}    echo "$hint"
${pad}    echo "locally the matching CI step will too.)"
${pad}    exit 1
${pad}fi
HOOK
}

# The pre-push hook is not generated. It is a real file at tools/hooks/pre-push
# and this writes a shim that runs it, so a linter can see it, the guards can
# execute it, and a pull into this checkout updates the hook in every repo
# pointing at it instead of needing a redeploy per fix
# (libviprs/libviprs#695).
PRE_PUSH_HOOK="$SCRIPT_DIR/hooks/pre-push"

install_pre_push() {
    local hooks_dir="$1"
    local pre_push="$hooks_dir/pre-push"

    if [ ! -x "$PRE_PUSH_HOOK" ]; then
        echo "Error: no executable pre-push hook at $PRE_PUSH_HOOK." >&2
        echo "It is tracked in this repo; check the checkout is complete and" >&2
        echo "that the executable bit survived." >&2
        exit 1
    fi

    # Unquoted marker: the installed path is baked in here, once, at install
    # time. Nothing else in this chunk expands.
    cat > "$pre_push" << HOOK
#!/usr/bin/env bash
# Pre-push shim. $INSTALLER_MARKER
# To skip (emergency only): git push --no-verify
#
# No behaviour lives here on purpose. The hook is checked in at
# libviprs-tests/tools/hooks/pre-push (libviprs/libviprs#695); this only points
# at it, so a pull updates every repo at once and no clone can quietly run a
# vintage nobody can name.
HOOK_PATH="$PRE_PUSH_HOOK"
HOOK

    cat >> "$pre_push" << 'HOOK'

# A harness push runs the hook it is pushing, the same way it gates on the
# suite it is pushing (libviprs/libviprs#684). Only libviprs-tests carries this
# file, so for every other repo the test below is simply false.
TREE="$(git rev-parse --show-toplevel 2>/dev/null || true)"
if [ -n "$TREE" ] && [ -x "$TREE/tools/hooks/pre-push" ]; then
    HOOK_PATH="$TREE/tools/hooks/pre-push"
fi

# Installing by reference has one failure mode copying does not: the file can
# go away, and git skips a hook it cannot execute without printing anything. A
# gate that disappears in silence is the failure #683 and #684 were both about,
# so refuse the push and say where to look.
if [ ! -x "$HOOK_PATH" ]; then
    echo "pre-push: no executable hook at $HOOK_PATH" >&2
    echo "Re-run libviprs-tests/tools/install-hooks.sh, or restore that checkout." >&2
    echo "To push without a gate: git push --no-verify" >&2
    exit 1
fi

exec "$HOOK_PATH" "$@"
HOOK
    chmod +x "$pre_push"
}

# ---------------------------------------------------------------------------
# pdfium-render gets a hook of its own, and it is the one place here that is
# not a CI mirror. Upstream's workflow runs `cargo build`, `cargo test`, a
# wasm-pack build and 205 `cargo check` compatibility cells, and not one line
# of `cargo fmt` or `cargo clippy`. So there is nothing to mirror, and what
# this hook enforces is fork policy instead: keep the lines we write clean.
#
# It cannot be a blanket `cargo clippy -- -D warnings`, because upstream
# carries hundreds of pre-existing lints (~470 missing-safety-doc, ~22
# doc-nested-refdefs) and that would block every commit including merges from
# upstream. So clippy runs over the whole tree and the result is filtered to
# lints whose primary span sits on a line the commit in hand is changing.
#
# It used to filter against the whole fork delta vs upstream/master, and that
# does not survive a clippy upgrade: a newer clippy grew `deref on an
# immutable reference`, 54 of them landed on fork lines written months ago,
# and the hook then refused every commit on an unmodified `origin/master`
# checkout with nothing staged. Measured 2026-09-02: 54 warnings, exit 1, on a
# clean tree. A gate that is red before you have typed anything is a gate
# people delete.
#
# The scope is `git diff HEAD`, the working tree against the commit you are
# on, and not `git diff --cached`, because clippy compiles the working tree.
# Scoping to the index would number the lints against content clippy never
# saw, and the failure mode of that is a lint pointing at an innocent line or
# a real one slipping through because its line moved. For the ordinary `git
# add` then `git commit` the two sets are identical anyway.
# ---------------------------------------------------------------------------
write_pdfium_pre_commit() {
    local hooks_dir="$1"
    local pre_commit="$hooks_dir/pre-commit"

    cat > "$pre_commit" << HOOK
#!/usr/bin/env bash
set -euo pipefail

# Pre-commit hook for the libviprs/pdfium-render fork. This is fork policy,
# not a CI mirror: upstream's workflow runs no lint at all.
# $INSTALLER_MARKER
# To update it, edit that script and re-run it. To skip (emergency only):
#   git commit --no-verify
HOOK

    cat >> "$pre_commit" << 'HOOK'

echo "Running pre-commit checks (fork-scoped)..."

echo "  cargo fmt --check..."
if ! cargo fmt -- --check; then
    echo ""
    echo "Formatting check failed. Run 'cargo fmt' and re-stage."
    exit 1
fi

echo "  cargo clippy --all-targets (scoped to the lines this commit changes)..."

if ! command -v python3 >/dev/null 2>&1; then
    echo "  python3 is not on PATH, and the scoping needs it." >&2
    echo "  Install python3, or commit with --no-verify and say so." >&2
    exit 1
fi

python3 - <<'PY'
import json
import os
import subprocess
import sys

# Lines the working tree changes against HEAD. That is the commit in hand,
# and it is also exactly the content clippy is about to compile, so the line
# numbers on both sides refer to the same file. `--unified=0` makes the hunk
# headers line up with the changed lines and nothing else.
diff = subprocess.run(
    ["git", "diff", "--unified=0", "HEAD", "--", "*.rs"],
    capture_output=True,
    text=True,
)
if diff.returncode != 0:
    print("  git diff failed, so the scope cannot be computed:", file=sys.stderr)
    print(diff.stderr, file=sys.stderr)
    sys.exit(1)

file_lines = {}
current_file = None
for line in diff.stdout.splitlines():
    if line.startswith("+++ b/"):
        current_file = line[6:]
    elif line.startswith("@@") and current_file:
        # "@@ -a,b +c,d @@", where c is the first changed line on the new side and
        # d how many there are, defaulting to 1 when it is left off.
        plus = line.split("+", 1)[1].split(" ", 1)[0]
        start, _, count = plus.partition(",")
        count = int(count) if count else 1
        if count:
            file_lines.setdefault(current_file, set()).update(
                range(int(start), int(start) + count)
            )

if not diff.stdout.strip():
    print("  no Rust file differs from HEAD, so there is nothing to check")
    sys.exit(0)

# A commit can be all deletions, which gives a real diff and no added lines to
# scope to. Skipping there would be a commit that changes the crate and gets no
# check at all, and deleting the wrong line is a perfectly ordinary way to
# break a build, so clippy still runs and the exit code below still counts.
if not file_lines:
    print("  only deletions against HEAD, so nothing is scoped, but the tree")
    print("  still has to build")

# An ambient `-D warnings` has to come off for this one call. The whole
# arrangement here rests on clippy reporting an inherited lint as a warning so
# the scope filter can drop it; with `-D warnings` in RUSTFLAGS every one of
# them arrives as an error instead, clippy exits non-zero, and the hook refuses
# a commit over debt it was written to ignore. That is not hypothetical: this
# repo's own CI sets RUSTFLAGS at the workflow level, and the guard for this
# hook went red there the first time it ran. Real compile errors are unaffected,
# because they are errors without it.
env = dict(os.environ)
flags = env.get("RUSTFLAGS", "").split()
kept = []
i = 0
while i < len(flags):
    if flags[i] in ("-Dwarnings", "--deny=warnings"):
        i += 1
        continue
    if flags[i] in ("-D", "--deny") and i + 1 < len(flags) and flags[i + 1] == "warnings":
        i += 2
        continue
    kept.append(flags[i])
    i += 1
env["RUSTFLAGS"] = " ".join(kept)

clippy = subprocess.run(
    ["cargo", "clippy", "--all-targets", "--message-format=json"],
    capture_output=True,
    text=True,
    env=env,
)

hits = []
errors = []
for line in clippy.stdout.splitlines():
    try:
        rec = json.loads(line)
    except json.JSONDecodeError:
        continue
    if rec.get("reason") != "compiler-message":
        continue
    msg = rec.get("message") or {}
    level = msg.get("level")
    if level not in ("warning", "error"):
        continue
    if level == "error":
        errors.append(msg.get("rendered") or msg.get("message", ""))
    for span in msg.get("spans") or []:
        if not span.get("is_primary"):
            continue
        owned = file_lines.get(span.get("file_name"))
        first = span.get("line_start")
        last = span.get("line_end") or first
        if owned and any(i in owned for i in range(first, last + 1)):
            hits.append(
                f"  {level}: {msg.get('message','')}\n"
                f"    --> {span.get('file_name')}:{first}:{span.get('column_start','?')}"
            )
            break

# A crate that does not build is not a pass. The filter above only ever looks
# at lines this commit touches, so a hard error anywhere else would otherwise
# come back green, which is the shape of false green this hook is here to
# avoid rather than to grow. Deleting a line another file depends on is the
# everyday way to land one of those.
if clippy.returncode != 0 and not hits:
    print("")
    print("cargo clippy exited %d, so the tree does not build." % clippy.returncode)
    print("None of it lands on a line this commit changes, so it is not")
    print("something you introduced, but it still has to be fixed to commit.")
    print("")
    print("".join(errors[:5]) if errors else clippy.stderr[-2000:])
    sys.exit(1)

if hits:
    print("")
    print("Clippy lints on lines this commit changes:")
    print("\n".join(hits))
    print("")
    print("Fix and re-stage. (Lints on lines this commit leaves alone are")
    print("ignored, whether they came from upstream or from an older commit")
    print("of ours that a newer clippy has since caught up with.)")
    sys.exit(1)
PY

echo "Pre-commit checks passed."
HOOK
    chmod +x "$pre_commit"
}

installed=0
skipped=0

for REPO_DIR in "${REPOS[@]}"; do
    REPO_NAME="$(basename "$REPO_DIR")"
    HOOKS_DIR="$REPO_DIR/.git/hooks"

    if [ "${#ONLY[@]}" -gt 0 ]; then
        wanted=false
        for name in "${ONLY[@]}"; do
            [ "$name" = "$REPO_NAME" ] && wanted=true
        done
        [ "$wanted" = true ] || continue
    fi

    if [ ! -d "$HOOKS_DIR" ]; then
        echo "  skip: $REPO_NAME (not a git repo)"
        skipped=$((skipped + 1))
        continue
    fi

    case "$REPO_NAME" in
        pdfium-render)
            write_pdfium_pre_commit "$HOOKS_DIR"
            echo "  done: $REPO_NAME (fork-scoped pre-commit)"
            drop_generated_pre_push "$HOOKS_DIR"
            ;;
        *)
            # The pre-commit hook goes everywhere: it runs the repo's own
            # checks in the repo it is installed in, so for the cli it gates
            # the cli.
            write_pre_commit "$HOOKS_DIR" "$REPO_NAME"
            if has_suite_slot "$REPO_NAME"; then
                install_pre_push "$HOOKS_DIR"
                echo "  done: $REPO_NAME (pre-commit + pre-push)"
            else
                echo "  done: $REPO_NAME (pre-commit only; the suite has no slot for it)"
                drop_generated_pre_push "$HOOKS_DIR"
            fi
            ;;
    esac
    installed=$((installed + 1))
done

echo ""
echo "Installed hooks in $installed repo(s), skipped $skipped."
