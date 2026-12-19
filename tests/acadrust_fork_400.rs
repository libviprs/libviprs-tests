use std::path::{Path, PathBuf};

const CORE_REV: &str = "33bf4341ef92caf836e66c8b87a926d74c404825";
const FORK_REV: &str = "4b2fea6a5819fe18eb6d498e2aa0fa0b7d2d3927";
const FORK_SOURCE: &str = "git+https://github.com/libviprs/acadrust?rev=4b2fea6a5819fe18eb6d498e2aa0fa0b7d2d3927#4b2fea6a5819fe18eb6d498e2aa0fa0b7d2d3927";

fn read(rel: &str) -> String {
    let path: PathBuf = Path::new(env!("CARGO_MANIFEST_DIR")).join(rel);
    std::fs::read_to_string(&path).unwrap_or_else(|e| panic!("cannot read {}: {e}", path.display()))
}

fn lock_package_block(name: &str) -> Option<String> {
    read("Cargo.lock")
        .split("[[package]]")
        .find(|block| block.lines().any(|l| l.trim() == format!("name = \"{name}\"")))
        .map(str::to_owned)
}

#[test]
fn counterpart_rev_is_the_core_that_takes_acadrust_from_the_fork_400() {
    let pinned = read("COUNTERPART_REV")
        .lines()
        .map(str::trim)
        .find(|l| !l.is_empty() && !l.starts_with('#'))
        .expect("COUNTERPART_REV must name a revision")
        .to_owned();
    assert_eq!(pinned, CORE_REV, "COUNTERPART_REV still names a core that predates libviprs#1955");
}

#[test]
fn lock_no_longer_resolves_the_registry_libviprs_acadrust_400() {
    assert!(
        lock_package_block("libviprs-acadrust").is_none(),
        "Cargo.lock still resolves libviprs-acadrust from the registry; the core builds against the libviprs/acadrust fork since libviprs#1955"
    );
}

#[test]
fn lock_resolves_acadrust_from_the_fork_at_the_cores_rev_400() {
    let block = lock_package_block("acadrust").expect("Cargo.lock has no acadrust package");
    assert!(
        block.contains(&format!("source = \"{FORK_SOURCE}\"")),
        "acadrust is not locked to the fork at {FORK_REV}: {block}"
    );
}

#[test]
fn the_sibling_core_declares_the_same_fork_rev_400() {
    let core = std::fs::read_to_string(Path::new(env!("CARGO_MANIFEST_DIR")).join("../libviprs/Cargo.toml"))
        .expect("cannot read the sibling core manifest");
    let declaration = core
        .lines()
        .find(|l| l.trim_start().starts_with("acadrust = {"))
        .expect("the core declares no acadrust dependency");
    assert!(
        declaration.contains("git = \"https://github.com/libviprs/acadrust\"") && declaration.contains(FORK_REV),
        "the sibling core's acadrust declaration is not the fork at {FORK_REV}: {declaration}"
    );
}
