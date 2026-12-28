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
        "Cargo.lock still resolves libviprs-acadrust from the registry; the core takes acadrust from the libviprs/acadrust fork since libviprs#1955"
    );
}

#[test]
fn lock_resolves_acadrust_from_the_fork_the_sibling_core_declares_400() {
    let core = read(Path::new(env!("CARGO_MANIFEST_DIR")).join("../libviprs/Cargo.toml"));
    let declaration = core
        .lines()
        .find(|l| l.trim_start().starts_with("acadrust = {"))
        .expect("the core declares no acadrust dependency");
    let url = quoted_after(declaration, "git = \"")
        .unwrap_or_else(|| panic!("the core does not take acadrust from git: {declaration}"));
    let rev = quoted_after(declaration, "rev = \"")
        .unwrap_or_else(|| panic!("the core does not pin acadrust by rev: {declaration}"));
    let block = lock_package_block("acadrust").expect("Cargo.lock has no acadrust package");
    let source = format!("source = \"git+{url}?rev={rev}#{rev}\"");
    assert!(
        block.contains(&source),
        "Cargo.lock does not lock acadrust to the core's declaration ({declaration}), expected {source}, found: {block}"
    );
}
