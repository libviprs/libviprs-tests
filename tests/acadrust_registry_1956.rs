use std::path::{Path, PathBuf};

fn read(path: PathBuf) -> String {
    std::fs::read_to_string(&path).unwrap_or_else(|e| panic!("cannot read {}: {e}", path.display()))
}

fn lock_package_block(name: &str) -> Option<String> {
    read(Path::new(env!("CARGO_MANIFEST_DIR")).join("Cargo.lock"))
        .split("[[package]]")
        .find(|block| {
            block
                .lines()
                .any(|l| l.trim() == format!("name = \"{name}\""))
        })
        .map(str::to_owned)
}

fn quoted_after<'a>(declaration: &'a str, key: &str) -> Option<&'a str> {
    declaration.split(key).nth(1)?.split('"').next()
}

#[test]
fn lock_no_longer_resolves_the_registry_libviprs_acadrust_400() {
    assert!(
        lock_package_block("libviprs-acadrust").is_none(),
        "Cargo.lock still resolves libviprs-acadrust; the core takes acadrust from crates.io under its own name since libviprs#1956"
    );
}

#[test]
fn lock_resolves_acadrust_from_crates_io_at_the_version_the_sibling_core_pins_1956() {
    let core = read(Path::new(env!("CARGO_MANIFEST_DIR")).join("../libviprs/Cargo.toml"));
    let declaration = core
        .lines()
        .find(|l| l.trim_start().starts_with("acadrust = {") && !l.contains("workspace = true"))
        .expect("the core declares no acadrust dependency");
    assert!(
        !declaration.contains("git ="),
        "the core takes acadrust from git: {declaration}"
    );
    let pinned = quoted_after(declaration, "version = \"")
        .unwrap_or_else(|| panic!("the core does not pin acadrust by version: {declaration}"));
    let version = pinned.strip_prefix('=').unwrap_or_else(|| {
        panic!("the core does not pin acadrust to an exact version: {declaration}")
    });
    let block = lock_package_block("acadrust").expect("Cargo.lock has no acadrust package");
    assert!(
        block.contains(&format!("version = \"{version}\"")),
        "Cargo.lock does not lock acadrust to the core's declaration ({declaration}), found: {block}"
    );
    assert!(
        block.contains("source = \"registry+https://github.com/rust-lang/crates.io-index\""),
        "Cargo.lock does not take acadrust from crates.io, found: {block}"
    );
    assert!(
        block.contains("checksum = \""),
        "Cargo.lock holds no checksum for acadrust, found: {block}"
    );
}
