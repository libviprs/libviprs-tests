#!/usr/bin/env bash
set -euo pipefail

core="${LIBVIPRS_DIR:?depot-suite.sh needs LIBVIPRS_DIR}"
tests="${LIBVIPRS_TESTS_DIR:?depot-suite.sh needs LIBVIPRS_TESTS_DIR}"
pdfium_dir="${TMPDIR:-/tmp}/pdfium-libs"

release="$(sed -n 's/^ARG PDFIUM_RELEASE=//p' "$tests/Dockerfile" | head -1)"
sha256="$(sed -n 's/.*amd64) PDFIUM_ARCH="linux-x64"; *PDFIUM_SHA256="\([0-9a-f]\{64\}\)".*/\1/p' "$tests/Dockerfile" | head -1)"
if [ -z "$release" ] || [ -z "$sha256" ]; then
    echo "depot-suite: the harness Dockerfile pins no pdfium release or no linux-x64 digest" >&2
    exit 1
fi

mkdir -p "$pdfium_dir"
curl -fsSL -o "$pdfium_dir/pdfium.tgz" \
    "https://github.com/libviprs/libviprs-dep/releases/download/$release/pdfium-linux-x64.tgz"
echo "$sha256  $pdfium_dir/pdfium.tgz" | sha256sum -c -
tar xzf "$pdfium_dir/pdfium.tgz" -C "$pdfium_dir" --strip-components=1
export LD_LIBRARY_PATH="$pdfium_dir/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"

export LIBVIPRS_SCOPE_KEEP_TARGET=1

(cd "$tests" && ./tools/fetch_reference_suite.sh)

if [ -n "${LIBVIPRS_GATE_SCOPE:-}" ]; then
    LIBVIPRS_SCOPE_CORE_DIR="$core" LIBVIPRS_SCOPE_TESTS_DIR="$tests" exec sh "$tests/tools/scoped-suite.sh"
fi

echo "Running libviprs unit tests (with pdfium)..."
(cd "$core" && cargo test --features pdfium)

echo "Running libviprs-tests integration tests (with pdfium)..."
(cd "$tests" && cargo test --features pdfium --no-run)
sync
(cd "$tests" && cargo test --features pdfium)

echo "Running libviprs-tests green ported cells (ported_tests)..."
(cd "$tests" && ./tools/run_ported_cells.sh --require-fixtures)
