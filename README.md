<p align="center">
  <img src="https://raw.githubusercontent.com/libviprs/libviprs/main/images/libviprs-logo-claws.svg" alt="libviprs" width="200">
</p>

<h1 align="center">libviprs-tests</h1>

<p align="center">
  <a href="https://github.com/libviprs/libviprs-tests/actions/workflows/ci.yml"><img src="https://github.com/libviprs/libviprs-tests/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <img src="https://img.shields.io/badge/rust-1.99%2B-orange?logo=rust" alt="Rust 1.99+">
  <img src="https://img.shields.io/badge/license-MIT-blue" alt="MIT License">
</p>

Integration and system tests for [libviprs](../libviprs), a pure-Rust image pyramiding engine.

This crate is kept in a separate repository to keep the libviprs library crate clean — no test fixtures, no heavy test-only dependencies.

## Documentation: What's Tested Where

The [libviprs CLI docs page](https://libviprs.org/cli/) now indexes the most
representative test in this repo for every documented flag and subcommand. Next
to each flag, the docs render a **"test"** link that resolves to the GitHub blob
URL of the relevant `#[test]` function — so you can read the spec and jump
straight to executable proof of the behavior.

### Finding the test for a feature

- **By flag** — visit `https://libviprs.org/cli/#flag-<name>` (e.g.
  [`#flag-tile-size`](https://libviprs.org/cli/#flag-tile-size),
  [`#flag-layout`](https://libviprs.org/cli/#flag-layout)). Each anchor reveals
  a per-flag link to the test that demonstrates that feature.
- **By command** — visit `https://libviprs.org/cli/#<command>` (e.g.
  [`#pyramid`](https://libviprs.org/cli/#pyramid)) for the canonical end-to-end
  test of that subcommand.
- **By file** — see the [Test Suites](#test-suites) table below for a per-file
  summary, or browse `tests/` directly.

If you add a new flag to the CLI and want it indexed, add a test here whose
name matches the flag (e.g. `tile_size_overrides_default`) — the docs build
picks the closest-named `#[test]` per flag.

## Running Tests

```bash
# All integration tests (no pdfium required)
cargo test

# Include pdfium tests (requires libpdfium installed)
cargo test --features pdfium

# Stress tests (large images, slow)
cargo test -- --ignored stress

# PDFium system check (manual diagnostic)
cargo test --features pdfium -- --ignored pdfium_system

# Ported libvips reference suite (fetch the fixtures first, see below)
cargo test --features ported_tests
```

## Cross-repo Pinning

This suite depends on the `libviprs` core crate as a sibling checkout
(`{ path = "../libviprs" }`). CI checks the counterpart out at the exact commit
pinned in [`COUNTERPART_REV`](./COUNTERPART_REV) via the reusable
[`clone-counterpart`](./.github/actions/clone-counterpart/action.yml) action,
so a PR is always tested against the revision it declares, never a branch-name
guess that silently falls back to `main`. To point at a newer core, set the SHA
in `COUNTERPART_REV`, run the suite against that sibling checkout, and update the
label comment. The `counterpart_pinning` test guards these invariants.

## Reference Fixtures

The `ported_*` suites (feature `ported_tests`) compare libviprs output against
the real libvips reference images. Those fixtures are fetched, not vendored, by
a pinned script:

```bash
./tools/fetch_reference_suite.sh          # populate tmp/ from the pinned libvips rev
./tools/fetch_reference_suite.sh --force  # refetch even if already present
```

The script sparse-clones only `test/test-suite` from a single pinned libvips
commit into `tmp/libvips-reference-tests/` (git-ignored). Verify it populated
everything the suites need:

```bash
cargo test --features ported_tests --test fixture_audit
```

### Docker (via run-tests.sh)

`run-tests.sh` builds a Docker image with PDFium and runs the full test suite
without requiring any local dependencies. It can be invoked from either repo:

```bash
# From libviprs/
./run-tests.sh              # auto-detect arch
./run-tests.sh arm          # force arm64
./run-tests.sh amd64        # force amd64

# From libviprs-tests/
./tools/run-tests.sh
```

#### Miri and Loom

After the Docker tests pass, you can optionally run Miri and/or Loom on the
host (not in Docker):

```bash
./run-tests.sh --miri           # + Miri (requires nightly + miri component)
./run-tests.sh --loom           # + Loom concurrency tests
./run-tests.sh --miri --loom    # both
./run-tests.sh arm --miri       # combine arch + flags
```

Miri runs `cargo +nightly miri test` on libviprs. Loom runs
`RUSTFLAGS="--cfg loom" cargo test --lib loom_tests` on libviprs.

#### Docker directly

You can also use Docker without the script:

```bash
# From the workspace root (parent of libviprs/ and libviprs-tests/)
docker build -f libviprs-tests/Dockerfile -t libviprs-tests .

# Run all tests (default)
docker run --rm libviprs-tests

# Run specific tests
docker run --rm libviprs-tests cargo test --features pdfium pdf_to_pyramid

# Run stress tests
docker run --rm libviprs-tests cargo test -- --ignored stress

# PDFium system check
docker run --rm libviprs-tests cargo test --features pdfium -- --ignored pdfium_system
```

## Git Hooks

`install-hooks.sh` installs the pre-commit hook into the seven repos its
`REPOS=(...)` array lists (libviprs, libviprs-cli, libviprs-tests,
libviprs-bench, libviprs-org, libviprs-dep, pdfium-render) and the pre-push
hook into the two the suite can see. That array is the list, and it is the
thing to read rather than any count written into prose:

**The org is nine repos, not seven.** `acadsharp-rs` and `acadsharp-rs-tests`
were added on 2026-09-12 and are in neither `REPOS` nor `STANDIN_REPOS`, so
they have no installed hook and the mirror job does not check them. That is a
gap rather than a decision. Adding them needs three things in one change, or
`every_repo_the_installer_visits_has_a_test_here` fails: the two arrays, a
`the_hook_mirrors_the_<repo>_ci` test, and a `mirror_jobs` / `deferred_jobs`
entry for each.

```bash
# From libviprs-tests/
./tools/install-hooks.sh
```

**Where they run.** For libviprs, libviprs-tests and libviprs-bench both hooks run as
`busfactory depot run` passengers on the amd64 buses (that is MARS today), and nothing
runs cargo, clippy, docker or ssh on the machine that is committing. `tools/depot-run.sh`
is the one place that knows how. It builds a throw-away git directory that holds only the
tree being checked, taken from git and not from the working tree (the staged tree for
pre-commit, the commit being pushed for the red-tests half, the tracked files of each
checkout for the suite), and starts the depot from inside it, so a tracked file the ignore
rules cover still rides and an untracked scratch file never does. The core comes along at the
revision the check pairs it with: `COUNTERPART_REV` for a harness commit, `LIBVIPRS_REV` for
the bench, `origin/main` of the harness for a core push. Each lane has its own depot cache
key per worktree, so two lanes never wait for each other's build cache, and
`tools/depot-run.sh clean` drops the keys of the worktree it runs in. The depot queue replaces
the old slot counting. If `busfactory` is missing or the depot does not answer, the hook fails
and says so, and it never falls back to running anything here. A passenger waits up to
`LIBVIPRS_HOOKS_WAIT` seconds (1800 by default) for a seat; past that the depot ends it with a
queue timeout, nothing has run, and the hook fails and names the setting so you can wait longer.

What the depot cannot do for these hooks yet is tracked in spdrman/busfactory#879: a passenger
has no docker, so the suite runs as plain cargo from `tools/depot-suite.sh` instead of building
the Dockerfile image (the pdfium library is fetched at the digest the Dockerfile pins), and a
git-ignored file never reaches a passenger (spdrman/busfactory#876).

**Pre-commit** (runs on every `git commit`):
- `cargo fmt -- --check` — rejects unformatted code
- Every `cargo clippy` pass that repo's `ci.yml` runs, feature matrix
  expanded, so a feature-gated regression cannot pass locally and fail
  remotely. For this repo that is the default cell plus `object-store-sink`,
  `packfile`, `tracing`, `jxl`, `avif`, `svg`, `jp2k` and `pdfium-static`,
  then `./tools/run_ported_cells.sh --clippy`.
- The lockstep is enforced rather than asked for:
  `tests/install_hooks_mirror_ci.rs` runs the generated hook with a recording
  stand-in for `cargo` and compares what it invokes against the workflow
  (libviprs/).

**Pre-push** (libviprs and libviprs-tests only; runs on `git push`, when the
push can reach the suite):
- The hook is `tools/hooks/pre-push`, a tracked file. What lands in
  `.git/hooks/pre-push` is a shim that runs it, so a `git pull` here updates
  the hook in every repo at once and no clone is left running a vintage nobody
  can name (libviprs/). Re-run `install-hooks.sh` only when the
  workspace layout moves. A harness push runs the hook out of the tree it is
  pushing, so a change to the hook is gated by the changed hook.
- Runs the suite as one depot passenger (`tools/depot-run.sh gate`, which hands the
  passenger `tools/depot-suite.sh`), against the tracked files of the tree being
  pushed. A linked worktree gates on its own branch, not on the main checkout
  (libviprs/). The paths the push changes go through `tools/gate-scope.sh` first, so a
  push runs its own tests and the plan is printed before anything runs; a `Tests:` trailer
  adds targets, and a tip with a `Red-tests:` trailer runs the compile-and-lint half
  instead, as one passenger.
- libviprs-cli does not get it. `run-tests.sh` wires two trees and the
  `Dockerfile` copies two, so a cli push would build an image the cli is not in
  and come back with a verdict independent of the commits going out
  (libviprs/). The cli's differential coverage runs in the
  `cli-differential` CI job, which lays the cli down at `CLI_COUNTERPART_REV`
  and sets `VIPRS_REQUIRE_CLI=1` so a silent skip is a hard failure. Running
  `install-hooks.sh` also clears a pre-push hook an older copy of it left in
  the cli, so the misleading gate goes away in clones that already have it.
- Skips the run when nothing in the push can reach a test. The list of paths
  that count as inert is deliberately short and partly per-repo: `.github/` and
  `.gitignore` are inert for a libviprs push and *not* for a libviprs-tests
  one, whose guards read both. `README.md` and `CHANGELOG.md` are on neither
  list, because the documentation guards read them out of both checkouts. The
  hook names the path that made it run, or the paths that let it skip.
- `LIBVIPRS_PREPUSH_ALL=1 git push` runs the suite whatever the paths say. Use
  this rather than `--no-verify` when you do not trust a skip decision: it is
  the difference between overriding the filter and turning the gate off.

`./tools/run-tests.sh --plan` answers "which trees, which revisions, what budget" in a
second without touching Docker. `run-tests.sh` is the local Docker route and the hooks
do not use it.

The container budget of that route is three environment variables, all read by
`run-tests.sh` (see its `--help`):

| Variable | What it does |
|---|---|
| `RUN_TESTS_MEMORY` | Hard memory ceiling, default `4g`, clamped to what the Docker VM actually has. A ceiling above the VM total never binds, and the kill then lands outside the container where the daemon does not record it. |
| `RUN_TESTS_BUILD_JOBS` | Concurrent `rustc` processes, default derived from the ceiling at ~1.5 GiB each. This is the first lever on an out-of-memory kill. |
| `RUN_TESTS_TEST_THREADS` | `cargo test` thread pool, default cargo's own. The Dockerfile explains why the pdfium suites want the full pool. |

A container killed for memory says so in those words and prints the budget it
used; it is not a test failure, whatever test name printed last.

To bypass in emergencies: `git commit --no-verify` or `git push --no-verify`.
For a pre-push you think is skipping wrongly, reach for `LIBVIPRS_PREPUSH_ALL=1`
first, because `--no-verify` is how the gate stopped protecting anything.

### Changing `ci.yml` anywhere in the org: the pairing rule

Note (2026-10-24): hosted CI is disabled org-wide, so no required check reports any more and a PR
shows BLOCKED until I merge it with `--admin` after posting the local gate evidence
(`tools/gate-fleet.sh local-ci libviprs-tests REF` in the workspace). What follows describes what the
checks do when Actions is on, and the same pairing rule applies to the local gate's replay of `ci.yml`.

`Hook Mirror (every repo in the org)` is a required check on `main` here. That
job lays the seven repos in `REPOS` down beside this one and compares each
repo's installed pre-commit hook against that repo's own CI, so it is the one
place a hook that has drifted from the workflow it stands in for cannot skip.

Its name overpromises as of 2026-09-12: the org is nine repos and this job
covers seven. See the note under Git Hooks.

The consequence people keep getting caught by: **a `ci.yml` change merged in
another repo turns this repo's `main` red the moment it lands.** Four of the
seven carry no pin and are cloned at their default branch, precisely so that
drift is loud:

- `libviprs-bench`
- `libviprs-org`
- `libviprs-dep`
- `pdfium-render` (its workflow is `build_test.yml`, not `ci.yml`)

Whatever is on those repos' `main` right now is what the job reads. So:

1. **Pair every workflow change with a PR here.** A change to
   `.github/workflows/ci.yml` in any repo `REPOS` lists, or to `build_test.yml`
   in pdfium-render, needs a PR here that updates `mirror_jobs`,
   `deferred_jobs`, `exempt_steps` or the step lists in
   `tools/install-hooks.sh` to match.
2. **For the four unpinned repos, merge the other repo first**, then merge the
   pairing PR here immediately. The pairing PR cannot go green before the other
   merge, because this job reads that repo's `main`. That is not a broken PR,
   it is the chicken-and-egg, so admin-merge here if the red blocks it.
3. **For libviprs and libviprs-cli the pairing PR is the pin bump.** Those two
   are cloned at `COUNTERPART_REV` and `CLI_COUNTERPART_REV`, so the PR here
   that bumps the pin is the same PR that updates the hook contract, and the
   two land together.
4. **Never leave the pair half landed.** CI is required on every repo in the
   org, so
   the window between the two merges blocks every unrelated PR here on the
   plain merge path. On 2026-09-12 that window ran from 16:40 to 21:09 UTC
   across three merges.

No arrangement removes the window. Pinning the four would trade a loud red for
silent drift, and running the mirror test inside the other repo's CI hits the
same chicken-and-egg from the other side. Keeping the window to minutes is the
whole of the fix.

## Test Suites

### Core Pipeline

| File | Tests | Description |
|---|---|---|
| `pdf_to_pyramid.rs` | 4 | End-to-end: PDF extract → geo-reference → tile pyramid. Core workflow |
| `pyramid_determinism.rs` | 2 | Output is identical across concurrency levels and tile sizes. Mirrors libvips' `test_threading.sh`. |
| `pyramid_fs_sink.rs` | 5 | Filesystem output: DeepZoom/XYZ layouts, PNG/JPEG/Raw encoding, DZI manifests. |
| `no_temp_files.rs` | 1 | Engine completes without creating temp files (read-only TMPDIR). Mirrors libvips' `test_seq.sh`. |

### PDF

| File | Tests | Description |
|---|---|---|
| `page_size_libvips_pdfium_parity.rs` | 2 | `PageSizing::Exact` equals the width and height libvips `pdfload[dpi=N]` reported for every fixture sheet at every DPI (and rotated pages), read from the committed `tests/fixtures/page_size/libvips/libvips_reference.json`. Needs no libvips; `VIPRS_VERIFY_LIBVIPS_REFERENCE=1` also asks a live `vipsheader`. |
| `page_size_libvips_pixel_parity.rs` | 5 (+1 ignored) | The libviprs raster against the libvips one: size and band count first, then pixels within a `PixelTolerance` (`VIPRS_PIXEL_MAX_DELTA`, `VIPRS_PIXEL_MAX_BAD_FRACTION`, `VIPRS_PIXEL_MAX_MAE`), one-pixel shift and stretch controls that must fall outside it, and landmark positions. Committed references run without libvips. Sheets bigger than Tabloid at 300 dpi are made on demand (see below). |
| `cli_page_size_parity.rs` | 6 (+1 ignored) | The `viprs` CLI through the same page-size matrix, fixtures, libvips manifest, on-demand big sheets and `PixelTolerance` as the library suite (helpers in `tests/common`): `pdf info --dpi`, `plan`, `pyramid --render` and `pdf extract --dpi` give the libvips size, the extracted PNG matches the libvips raster, the default is `--page-sizing exact` and `legacy-truncated` keeps the 0.5.x size (Letter at 300 dpi is 2549x3299). Needs a pdfium-enabled `viprs` (`$VIPRS_BIN`) and `$PDFIUM_PATH`; `VIPRS_REQUIRE_CLI=1` / `VIPRS_REQUIRE_PDFIUM=1` / `VIPRS_REQUIRE_VIPS=1` turn skips into failures. The ignored cell is the CropBox size in `pdf info`/`plan` (libviprs/libviprs#1209). |
| `pdf_ops.rs` | 6 | PDF parsing via lopdf: page count, dimensions, image detection, extraction, error handling. |
| `pdf_cmyk.rs` | 3 | CMYK FlateDecode path: synthetic CMYK PDFs verify the DeviceCMYK → RGB conversion. |

### Observability

| File | Tests | Description |
|---|---|---|
| `observability.rs` | 4 | Progress events match tile counts, level ordering, memory bounds. |

### Stress (ignored by default)

| File | Tests | Description |
|---|---|---|
| `stress.rs` | 3 | 10K×10K image, 4K determinism under high concurrency, 100× rapid-fire small pyramids. |

### libvips references for the page-size tests

libvips does not run in a normal test run. The PDFs under `tests/fixtures/page_size/` and the libvips reference under `tests/fixtures/page_size/libvips/` are generated once and committed; `libvips_reference.json` records, per fixture PDF and DPI, the size and band count libvips reported, the PDF's sha256, the libvips and pdfium versions and the exact invocation, and for each raster the sha256 of its decoded pixels.

- **Committed rasters** (lossless 8-bit RGB PNG, flattened onto white): every sheet at 72 dpi, sheets up to 20M pixels at 150 dpi, Letter, A4 and Tabloid at 300 dpi, and a rotated and a CropBox A3 at 72 and 150.
- **On-demand rasters** (sheets bigger than Tabloid at 300 dpi, and the 150 dpi rasters over the cap): too big to commit. When the file is missing and libvips is on `PATH`, the suite makes it into `tests/fixtures/page_size/libvips/generated/` (git-ignored, written to a temp name and renamed into place), checks the decoded pixels against the recorded hash, and later runs reuse it. With no libvips and no file the entry is skipped with the regen command; `VIPRS_REQUIRE_VIPS=1` makes that a failure. A hash mismatch fails with "libvips output differs from the recorded reference".
- **Regenerate** everything (needs libvips with the pdfium backend, see `tools/Dockerfile.libvips-pdfium`): `REGEN_PAGE_SIZE_LIBVIPS=1 VIPRS_REFERENCE_PDFIUM=pdfium-8085 cargo test --features pdfium --test page_size_libvips_pixel_parity -- --ignored --exact regen_libvips_reference`. Output is deterministic.
- **Verify** that the stored references still match a live libvips: `VIPRS_VERIFY_LIBVIPS_REFERENCE=1` on `page_size_libvips_pixel_parity` and `page_size_libvips_pdfium_parity`.

### PDFium

All PDFium tests require `--features pdfium` and a PDFium shared library installed on the system.

| File | Tests | Description |
|---|---|---|
| `pdfium_integration.rs` | 6 | Library loading, page info, bitmap rendering, `render_page_pdfium` end-to-end, error handling. |
| `pdfium_page_size_exact.rs` | 27 | A PDF page rasterises at the libvips size (`rint(pt * dpi/72)`, ties to even) on every route: render, budgeted, cached and streaming sources, `render_strip`, both budget policies. Drawing-heavy generated sheets (grid, shapes, text, title block, asymmetric landmarks), size table (Letter to A0, ARCH, ANSI, B4/B3, portrait and landscape) times DPI 72 to 600, rotation, MediaBox origin, CropBox, UserUnit, ink on every edge, landmarks within a pixel, and `PageSizing::LegacyTruncated` keeping the 0.5.x sizes (libviprs#1199). The PDFs are generated once and committed under `tests/fixtures/page_size/`; a new spec needs one run with `REGEN_PAGE_SIZE_FIXTURES=1`. |
| `pdfium_system_check.rs` | 2 | **Manual diagnostic** (`--ignored`). Reports library search paths, verifies ABI compatibility, prints install instructions on failure. |

## PDFium Setup

The `pdfium` feature requires the PDFium shared library at runtime. pdfium-render 0.8.x dynamically loads it from system library paths.

### Linux

Pre-compiled binaries built from source are available from [libviprs-dep](https://github.com/libviprs/libviprs-dep/releases):

```bash
# x86_64
curl -L -o pdfium.tgz \
  https://github.com/libviprs/libviprs-dep/releases/download/pdfium-8212/pdfium-linux-x64.tgz

# arm64
curl -L -o pdfium.tgz \
  https://github.com/libviprs/libviprs-dep/releases/download/pdfium-8212/pdfium-linux-arm64.tgz

# Extract and install
tar xzf pdfium.tgz
sudo cp pdfium-linux-*/lib/libpdfium.so /usr/local/lib/
sudo ldconfig
```

See the [libviprs-dep pdfium README](https://github.com/libviprs/libviprs-dep/tree/main/pdfium) for building PDFium from source or finding other versions.

### macOS

Pre-compiled binaries built from source are available from [libviprs-dep](https://github.com/libviprs/libviprs-dep/releases):

```bash
# Apple Silicon
curl -L -o pdfium.tgz \
  https://github.com/libviprs/libviprs-dep/releases/download/pdfium-8212/pdfium-mac-arm64.tgz

# Intel
curl -L -o pdfium.tgz \
  https://github.com/libviprs/libviprs-dep/releases/download/pdfium-8212/pdfium-mac-x64.tgz

# Extract and install
tar xzf pdfium.tgz
sudo cp pdfium-mac-*/lib/libpdfium.dylib /usr/local/lib/
```

### Verify Installation

```bash
cargo test --features pdfium -- --ignored pdfium_system_check
```

This runs a diagnostic that checks library discovery, ABI compatibility, PDF loading, and rendering.

## Test Fixtures

Located in `tests/fixtures/`:

| File | Description |
|---|---|
| `blueprint.pdf` | Real scanned blueprint PDF used by PDF extraction and end-to-end tests. |
| `password.pdf` | AES-256 encrypted single-page PDF. Password: **`secret`** (both user and owner). Used by `ported_foreign::test_pdf_password`. |

## Project Structure

```
libviprs-tests/
├── Cargo.toml
├── Dockerfile
├── README.md
├── tools/
│   ├── hooks/pre-push
│   ├── depot-run.sh
│   ├── depot-suite.sh
│   ├── install-hooks.sh
│   └── run-tests.sh
├── .github/
│   └── workflows/
│       └── ci.yml
├── tests/
│   ├── fixtures/
│   │   ├── blueprint.pdf
│   │   └── password.pdf
│   ├── no_temp_files.rs
│   ├── observability.rs
│   ├── pdf_cmyk.rs
│   ├── pdf_ops.rs
│   ├── pdf_to_pyramid.rs
│   ├── pdfium_integration.rs
│   ├── pdfium_system_check.rs
│   ├── pyramid_determinism.rs
│   ├── pyramid_fs_sink.rs
│   └── stress.rs
└── .gitignore
```

## Dependencies

- **libviprs** — the library under test (path dependency)
- **tempfile** — temporary directories for filesystem sink tests
- **flate2** — zlib compression for synthetic CMYK PDF construction
- **pdfium-render** (optional) — PDFium bindings for pdfium feature tests
