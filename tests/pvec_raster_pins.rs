//! The pins the raster suites stand on (libviprs-tests#305).
//!
//! The sink takes a `PvecWriter`, so the `pvec` facade this crate builds the writer with has to be
//! the version the core's `pvec-raster` feature pins: another version is another crate, and the
//! types would not meet. This compares the two manifests instead of leaving the mismatch to a
//! compile error that names no version. Since libviprs#1825 both take PVec from crates.io, so the
//! pin is a registry version, not a git revision.

use std::path::Path;

/// The registry version `krate` is pinned to in `manifest`, and a refusal if it still names a git
/// source.
fn version_of(manifest: &str, krate: &str) -> String {
    let line = manifest
        .lines()
        .find(|l| l.trim_start().starts_with(&format!("{krate} = {{")))
        .unwrap_or_else(|| panic!("no `{krate}` line"));
    assert!(
        !line.contains("git ="),
        "`{krate}` still comes from git: {line}"
    );
    let tail = line.split("version = \"").nth(1).expect("a version");
    tail.split('"').next().unwrap().to_string()
}

#[test]
fn the_facade_and_geometry_versions_are_the_ones_the_core_pins() {
    let ours =
        std::fs::read_to_string(Path::new(env!("CARGO_MANIFEST_DIR")).join("Cargo.toml")).unwrap();
    let core = std::fs::read_to_string(
        Path::new(env!("CARGO_MANIFEST_DIR")).join("../libviprs/Cargo.toml"),
    )
    .expect("the core checkout beside this one");
    for krate in ["pvec-facade", "pvec-geometry"] {
        let (mine, theirs) = (version_of(&ours, krate), version_of(&core, krate));
        assert_eq!(
            mine, theirs,
            "`{krate}`: libviprs-tests/Cargo.toml pins {mine} but libviprs/Cargo.toml pins {theirs}; \
             bump the `pvec-facade` and `pvec-geometry` lines here (and Cargo.lock) to {theirs}"
        );
    }
}

/// Every registry pvec crate this manifest names sits on one version, so a bump that moves only the
/// two the core check reads still fails here (libviprs-tests#381). `pvec-interchange` is not on
/// crates.io and stays a git dev-dependency; its PVec dependencies go to the registry by [patch].
#[test]
fn every_pvec_crate_here_is_on_the_core_version() {
    let ours =
        std::fs::read_to_string(Path::new(env!("CARGO_MANIFEST_DIR")).join("Cargo.toml")).unwrap();
    let core = std::fs::read_to_string(
        Path::new(env!("CARGO_MANIFEST_DIR")).join("../libviprs/Cargo.toml"),
    )
    .expect("the core checkout beside this one");
    let theirs = version_of(&core, "pvec-facade");
    for krate in [
        "pvec-facade",
        "pvec-geometry",
        "pvec-container",
        "pvec-capabilities",
    ] {
        assert_eq!(
            version_of(&ours, krate),
            theirs,
            "`{krate}` is not on the core's pvec version"
        );
    }
}

#[test]
fn both_counterpart_pins_are_full_shas() {
    for name in ["COUNTERPART_REV", "CLI_COUNTERPART_REV"] {
        let text =
            std::fs::read_to_string(Path::new(env!("CARGO_MANIFEST_DIR")).join(name)).unwrap();
        let sha = text
            .lines()
            .find(|l| !l.trim().is_empty() && !l.starts_with('#'))
            .unwrap()
            .trim();
        assert_eq!(sha.len(), 40, "{name}: {sha}");
        assert!(sha.bytes().all(|b| b.is_ascii_hexdigit()), "{name}: {sha}");
    }
}
