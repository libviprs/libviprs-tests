use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

mod common;
use common::hooks::{Workspace, git, make_executable};

struct Depot {
    ws: Workspace,
    dir: PathBuf,
    bin: PathBuf,
}

impl Depot {
    fn new() -> Depot {
        let ws = Workspace::new();
        let dir = ws.root.join("fake-depot");
        let bin = dir.join("bin");
        std::fs::create_dir_all(&bin).expect("create the stand-in bin dir");
        let busfactory = bin.join("busfactory");
        std::fs::write(&busfactory, common::hooks::FAKE_BUSFACTORY)
            .expect("write the stand-in busfactory");
        make_executable(&busfactory);
        let host_tools = [
            "cargo",
            "rustc",
            "rustfmt",
            "cargo-clippy",
            "clippy-driver",
            "docker",
            "shellcheck",
            "ssh",
            "scp",
            "rsync",
        ];
        for tool in host_tools {
            let path = bin.join(tool);
            std::fs::write(
                &path,
                "#!/bin/sh\necho \"$0 $*\" >> \"$FAKE_DIR/host.log\"\nexit 255\n",
            )
            .expect("write a host-tool recorder");
            make_executable(&path);
        }
        Depot { ws, dir, bin }
    }

    fn path(&self) -> String {
        format!(
            "{}:{}",
            self.bin.display(),
            std::env::var("PATH").unwrap_or_default()
        )
    }

    fn hook_command(&self, hook: &Path, from: &Path, env: &[(&str, &str)]) -> Command {
        let mut cmd = Command::new("bash");
        cmd.arg(hook)
            .current_dir(from)
            .env("PATH", self.path())
            .env("FAKE_DIR", &self.dir)
            .env_remove("LIBVIPRS_IN_DEPOT")
            .env_remove("LIBVIPRS_HOOKS_SKIP_MARS")
            .env_remove("LIBVIPRS_HOOKS_MARS_RUN")
            .env_remove("LIBVIPRS_HOOKS_DEPOT_RUN")
            .env_remove("LIBVIPRS_HOOK_TREEISH")
            .env_remove("LIBVIPRS_PREPUSH_ALL")
            .env_remove("GIT_SSH_COMMAND")
            .env_remove("GIT_DIR")
            .env_remove("GIT_INDEX_FILE");
        for (k, v) in env {
            cmd.env(k, v);
        }
        cmd
    }

    fn commit_hook(&self, repo: &str, env: &[(&str, &str)]) -> (bool, String) {
        let root = self.ws.repo(repo);
        let out = self
            .hook_command(&root.join(".git/hooks/pre-commit"), &root, env)
            .output()
            .expect("run the installed pre-commit hook");
        (out.status.success(), text(&out))
    }

    fn push_from(
        &self,
        repo: &str,
        from: &Path,
        before: &str,
        after: &str,
        env: &[(&str, &str)],
    ) -> (bool, String) {
        let hook = self.ws.repo(repo).join(".git/hooks/pre-push");
        let mut cmd = self.hook_command(&hook, from, env);
        cmd.arg("origin")
            .arg("git@example.invalid:libviprs/x.git")
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped());
        let mut child = cmd.spawn().expect("run the installed pre-push hook");
        {
            use std::io::Write;
            let stdin = child.stdin.as_mut().expect("hook stdin");
            writeln!(stdin, "refs/heads/main {after} refs/heads/main {before}")
                .expect("feed the ref update");
        }
        let out = child.wait_with_output().expect("collect the push verdict");
        (out.status.success(), text(&out))
    }

    fn push(&self, repo: &str, before: &str, after: &str, env: &[(&str, &str)]) -> (bool, String) {
        self.push_from(repo, &self.ws.repo(repo), before, after, env)
    }

    fn read(&self, name: &str) -> String {
        std::fs::read_to_string(self.dir.join(name)).unwrap_or_default()
    }

    fn runs(&self) -> usize {
        std::fs::read_dir(&self.dir)
            .map(|rd| {
                rd.filter_map(Result::ok)
                    .filter(|e| e.file_name().to_string_lossy().ends_with(".argv"))
                    .count()
            })
            .unwrap_or(0)
    }

    fn argv(&self, n: usize) -> Vec<String> {
        let raw = std::fs::read(self.dir.join(format!("run-{n}.argv"))).unwrap_or_default();
        raw.split(|b| *b == 0)
            .filter(|part| !part.is_empty())
            .map(|part| String::from_utf8_lossy(part).into_owned())
            .collect()
    }

    fn luggage(&self, n: usize, rel: &str) -> String {
        std::fs::read_to_string(self.dir.join(format!("luggage-{n}")).join(rel)).unwrap_or_default()
    }

    fn luggage_has(&self, n: usize, rel: &str) -> bool {
        self.dir.join(format!("luggage-{n}")).join(rel).exists()
    }
}

fn text(out: &std::process::Output) -> String {
    format!(
        "{}{}",
        String::from_utf8_lossy(&out.stdout),
        String::from_utf8_lossy(&out.stderr)
    )
}

fn before_the_command(argv: &[String]) -> &[String] {
    let at = argv
        .iter()
        .position(|a| a == "--")
        .expect("a command after --");
    &argv[..at]
}

fn flag(argv: &[String], name: &str) -> Option<String> {
    let flags = before_the_command(argv);
    flags
        .iter()
        .position(|a| a == name)
        .and_then(|i| flags.get(i + 1).cloned())
}

fn stage(repo: &Path, rel: &str, contents: &str) {
    let path = repo.join(rel);
    std::fs::create_dir_all(path.parent().expect("parent")).expect("mkdir");
    std::fs::write(&path, contents).expect("write");
    git(repo, &["add", rel]);
}

#[test]
fn a_commit_is_one_depot_passenger_on_amd64_and_nothing_runs_on_this_machine() {
    let d = Depot::new();
    stage(&d.ws.repo("libviprs"), "src/lib.rs", "// staged\n");

    let (ok, out) = d.commit_hook("libviprs", &[]);
    assert!(
        ok,
        "the hook failed although the depot stand-in passed:\n{out}"
    );

    assert_eq!(d.read("host.log"), "", "a tool ran on this machine:\n{out}");
    assert_eq!(
        d.runs(),
        1,
        "the commit is not exactly one passenger:\n{out}"
    );
    let argv = d.argv(0);
    assert_eq!(
        flag(&argv, "--platform").as_deref(),
        Some("amd64"),
        "{argv:?}"
    );
    assert!(flag(&argv, "--cache-key").is_some(), "{argv:?}");
    assert!(
        !argv
            .iter()
            .any(|a| a.contains("ssh ") || a.contains("docker run")),
        "the passenger command still reaches for ssh or docker: {argv:?}"
    );
}

#[test]
fn the_run_starts_inside_its_luggage_and_names_no_workspace() {
    let d = Depot::new();
    let repo = d.ws.repo("libviprs");
    stage(&repo, "src/lib.rs", "// staged\n");

    let (ok, out) = d.commit_hook("libviprs", &[]);
    assert!(ok, "{out}");

    let argv = d.argv(0);
    assert!(
        flag(&argv, "--workspace").is_none(),
        "--workspace outside the depot's roots is refused: {argv:?}"
    );
    let cwd = PathBuf::from(d.read("run-0.cwd").trim());
    assert!(
        !cwd.starts_with(&repo),
        "the run started inside the checkout, which carries more than the staged tree: {cwd:?}"
    );
    assert!(d.luggage_has(0, "libviprs/src/lib.rs"), "{out}");
}

#[test]
fn the_depot_is_started_without_the_git_environment_a_hook_inherits() {
    let d = Depot::new();
    let repo = d.ws.repo("libviprs");
    stage(&repo, "src/lib.rs", "// staged\n");
    let gitdir = repo.join(".git");

    let (ok, out) = d.commit_hook(
        "libviprs",
        &[
            ("GIT_DIR", gitdir.to_str().expect("utf-8 path")),
            (
                "GIT_INDEX_FILE",
                gitdir.join("index").to_str().expect("utf-8 path"),
            ),
        ],
    );
    assert!(ok, "{out}");
    assert_eq!(d.luggage(0, "libviprs/src/lib.rs"), "// staged\n");
}

#[test]
fn what_ships_is_the_staged_tree_not_the_working_tree() {
    let d = Depot::new();
    let repo = d.ws.repo("libviprs");
    stage(&repo, "src/lib.rs", "// staged version\n");
    std::fs::write(repo.join("src/lib.rs"), "// edited after staging\n").unwrap();
    std::fs::write(repo.join("untracked.txt"), "never added\n").unwrap();

    let (ok, out) = d.commit_hook("libviprs", &[]);
    assert!(ok, "{out}");

    assert_eq!(d.luggage(0, "libviprs/src/lib.rs"), "// staged version\n");
    assert!(
        !d.luggage_has(0, "libviprs/untracked.txt"),
        "an untracked file rode along"
    );
}

#[test]
fn a_tracked_file_the_ignore_rules_cover_still_rides() {
    let d = Depot::new();
    let repo = d.ws.repo("libviprs");
    stage(&repo, ".gitignore", "kept.lock\n");
    std::fs::write(repo.join("kept.lock"), "pinned\n").unwrap();
    git(&repo, &["add", "-f", "kept.lock"]);

    let (ok, out) = d.commit_hook("libviprs", &[]);
    assert!(ok, "{out}");
    assert_eq!(d.luggage(0, "libviprs/kept.lock"), "pinned\n");
}

#[test]
fn the_text_that_runs_in_the_depot_is_the_installed_hook() {
    let d = Depot::new();
    let (ok, out) = d.commit_hook("libviprs", &[]);
    assert!(ok, "{out}");

    let installed =
        std::fs::read_to_string(d.ws.repo("libviprs").join(".git/hooks/pre-commit")).unwrap();
    assert_eq!(d.luggage(0, "hook.sh"), installed);
}

#[test]
fn an_unreachable_depot_stops_the_commit_loudly_and_names_no_skip_switch() {
    let d = Depot::new();
    let (ok, out) = d.commit_hook("libviprs-tests", &[("FAKE_DEPOT_MODE", "down")]);
    assert!(!ok, "the hook passed with the depot unreachable:\n{out}");
    assert!(
        out.contains("depot"),
        "it did not say the depot was the problem:\n{out}"
    );
    assert!(
        !out.to_uppercase().contains("SKIP") && !out.contains("--no-verify"),
        "the failure names a way around itself:\n{out}"
    );
    assert_eq!(
        d.read("host.log"),
        "",
        "it fell back to a tool here:\n{out}"
    );
    assert_eq!(d.runs(), 0, "{out}");
}

#[test]
fn a_missing_busfactory_stops_the_commit_loudly() {
    let d = Depot::new();
    std::fs::remove_file(d.bin.join("busfactory")).unwrap();
    let hook = d.ws.repo("libviprs").join(".git/hooks/pre-commit");
    let out = d
        .hook_command(&hook, &d.ws.repo("libviprs"), &[])
        .env("PATH", format!("{}:/usr/bin:/bin", d.bin.display()))
        .output()
        .expect("run the hook without busfactory");
    let shown = text(&out);
    assert!(!out.status.success(), "{shown}");
    assert!(shown.contains("busfactory"), "{shown}");
    assert!(!shown.to_uppercase().contains("SKIP"), "{shown}");
    assert_eq!(d.read("host.log"), "", "{shown}");
}

#[test]
fn the_existing_override_still_skips_loudly_and_runs_nothing() {
    let d = Depot::new();
    let (ok, out) = d.commit_hook(
        "libviprs-bench",
        &[
            ("FAKE_DEPOT_MODE", "down"),
            ("LIBVIPRS_HOOKS_SKIP_MARS", "1"),
        ],
    );
    assert!(ok, "{out}");
    assert!(out.contains("SKIPPED"), "the skip was quiet:\n{out}");
    assert_eq!(d.runs(), 0, "{out}");
    assert_eq!(d.read("host.log"), "", "{out}");
}

#[test]
fn a_failure_in_the_depot_fails_the_commit() {
    let d = Depot::new();
    let (ok, out) = d.commit_hook("libviprs", &[("FAKE_DEPOT_RUN_RC", "1")]);
    assert!(!ok, "a red passenger let the commit through:\n{out}");
}

#[test]
fn a_commit_that_waited_out_a_crowded_queue_says_so_and_how_to_wait_longer() {
    let d = Depot::new();
    let (ok, out) = d.commit_hook("libviprs", &[("FAKE_DEPOT_MODE", "queue")]);
    assert!(
        !ok,
        "a passenger that never left the queue let the commit through:\n{out}"
    );
    assert_eq!(
        flag(&d.argv(0), "--queue-timeout").as_deref(),
        Some("1800s"),
        "{out}"
    );
    assert!(
        out.contains("queue") && out.contains("LIBVIPRS_HOOKS_WAIT"),
        "the failure does not say it was the queue, or how to wait longer:\n{out}"
    );
    assert!(
        !out.to_uppercase().contains("SKIP") && !out.contains("--no-verify"),
        "the failure names a way around itself:\n{out}"
    );

    let d = Depot::new();
    let (ok, out) = d.commit_hook(
        "libviprs",
        &[
            ("FAKE_DEPOT_MODE", "queue"),
            ("LIBVIPRS_HOOKS_WAIT", "3600"),
        ],
    );
    assert!(!ok, "{out}");
    assert_eq!(
        flag(&d.argv(0), "--queue-timeout").as_deref(),
        Some("3600s"),
        "{out}"
    );
}

#[test]
fn the_harness_is_checked_against_the_pinned_core_not_the_sibling_checkout() {
    let d = Depot::new();
    let core = d.ws.repo("libviprs");
    let pinned =
        d.ws.commit("libviprs", "pinned core", &[("src/lib.rs", "// pinned\n")]);
    d.ws.commit("libviprs", "later core", &[("src/lib.rs", "// later\n")]);
    std::fs::write(core.join("src/lib.rs"), "// dirty\n").unwrap();
    stage(
        &d.ws.repo("libviprs-tests"),
        "COUNTERPART_REV",
        &format!("# pin\n{pinned}\n"),
    );

    let (ok, out) = d.commit_hook("libviprs-tests", &[]);
    assert!(ok, "{out}");
    assert_eq!(d.luggage(0, "libviprs/src/lib.rs"), "// pinned\n");
    assert!(d.luggage_has(0, "libviprs-tests/COUNTERPART_REV"), "{out}");
}

#[test]
fn the_bench_is_checked_against_the_libviprs_rev_its_ci_pins() {
    let d = Depot::new();
    let core = d.ws.repo("libviprs");
    let pinned =
        d.ws.commit("libviprs", "pinned core", &[("src/lib.rs", "pinned\n")]);
    d.ws.commit("libviprs", "later core", &[("src/lib.rs", "later\n")]);
    git(&core, &["update-ref", "refs/remotes/origin/main", "HEAD"]);
    stage(
        &d.ws.repo("libviprs-bench"),
        ".github/workflows/ci.yml",
        &format!("env:\n  CARGO_TERM_COLOR: always\n  LIBVIPRS_REV: {pinned}\n"),
    );

    let (ok, out) = d.commit_hook("libviprs-bench", &[]);
    assert!(ok, "{out}");
    assert_eq!(d.luggage(0, "libviprs/src/lib.rs"), "pinned\n");
}

#[test]
fn the_bench_is_refused_when_its_ci_pins_no_libviprs_rev() {
    let d = Depot::new();
    stage(
        &d.ws.repo("libviprs-bench"),
        ".github/workflows/ci.yml",
        "env:\n  CARGO_TERM_COLOR: always\n",
    );
    let (ok, out) = d.commit_hook("libviprs-bench", &[]);
    assert!(!ok, "{out}");
    assert!(out.contains("LIBVIPRS_REV"), "{out}");
    assert_eq!(d.runs(), 0, "{out}");
}

#[test]
fn the_installer_names_the_repos_that_run_in_the_depot() {
    let out = Command::new("bash")
        .arg(common::hooks::repo_root().join("tools/install-hooks.sh"))
        .arg("--describe")
        .output()
        .expect("run the installer");
    let described = String::from_utf8_lossy(&out.stdout);
    for repo in ["libviprs", "libviprs-tests", "libviprs-bench"] {
        assert!(
            described
                .lines()
                .any(|l| l == format!("depot\t{repo}\tyes")),
            "{repo} is not marked as running in the depot:\n{described}"
        );
    }
    assert!(
        described.lines().any(|l| l == "depot\tlibviprs-cli\tno"),
        "libviprs-cli is another change's and must not be switched here:\n{described}"
    );
    assert!(
        !described.lines().any(|l| l.starts_with("mars\t")),
        "the installer still describes MARS:\n{described}"
    );
}

#[test]
fn the_ssh_runner_is_gone() {
    let tools = common::hooks::repo_root().join("tools");
    assert!(
        !tools.join("mars-run.sh").exists(),
        "tools/mars-run.sh is still here"
    );
    assert!(
        tools.join("depot-run.sh").exists(),
        "tools/depot-run.sh is missing"
    );
    assert!(
        tools.join("depot-suite.sh").exists(),
        "tools/depot-suite.sh is missing"
    );
}

#[test]
fn a_push_is_one_depot_passenger_on_amd64_that_carries_the_pushed_tree() {
    let d = Depot::new();
    let before = d.ws.commit("libviprs", "base", &[("src/a.rs", "// a\n")]);
    let after = d.ws.commit("libviprs", "change", &[("src/a.rs", "// b\n")]);

    let (ok, out) = d.push("libviprs", &before, &after, &[]);
    assert!(
        ok,
        "the push was refused although the depot stand-in passed:\n{out}"
    );
    assert_eq!(
        d.read("host.log"),
        "",
        "something ran on this machine:\n{out}"
    );
    assert_eq!(d.runs(), 1, "{out}");

    let argv = d.argv(0);
    assert_eq!(
        flag(&argv, "--platform").as_deref(),
        Some("amd64"),
        "{argv:?}"
    );
    assert!(flag(&argv, "--workspace").is_none(), "{argv:?}");
    assert!(
        !argv
            .iter()
            .any(|a| a.contains("docker.sock") || a.contains("run-tests.sh")),
        "the passenger still asks for the docker socket or the image build: {argv:?}"
    );
    assert_eq!(d.luggage(0, "libviprs/src/a.rs"), "// b\n");
    assert!(d.luggage_has(0, "libviprs-tests/tools/gate-scope.sh"));
    assert!(d.luggage_has(0, "depot-suite.sh"));
}

#[test]
fn a_push_from_a_linked_worktree_carries_that_worktrees_tree() {
    let d = Depot::new();
    let tree = d.ws.worktree("libviprs", "lane-879");
    let before = d.ws.commit_in(&tree, "base", &[("src/a.rs", "// base\n")]);
    let after =
        d.ws.commit_in(&tree, "lane change", &[("src/a.rs", "// lane\n")]);
    d.ws.commit("libviprs", "main moves", &[("src/a.rs", "// main\n")]);

    let (ok, out) = d.push_from("libviprs", &tree, &before, &after, &[]);
    assert!(ok, "{out}");
    assert_eq!(d.luggage(0, "libviprs/src/a.rs"), "// lane\n");
}

#[test]
fn a_scoped_push_carries_its_plan_to_the_passenger_and_prepush_all_carries_none() {
    fn env_value(argv: &[String], name: &str) -> Option<String> {
        let prefix = format!("{name}=");
        before_the_command(argv)
            .windows(2)
            .find(|w| w[0] == "--env" && w[1].starts_with(&prefix))
            .map(|w| w[1][prefix.len()..].to_string())
    }

    let d = Depot::new();
    let before = d.ws.commit(
        "libviprs",
        "base",
        &[
            ("src/foo.rs", "// a\n"),
            ("src/lib.rs", "pub mod foo;\n"),
            ("tests/names_foo.rs", "use libviprs::foo::go;\n"),
        ],
    );
    let after =
        d.ws.commit("libviprs", "change", &[("src/foo.rs", "// b\n")]);

    let (ok, out) = d.push("libviprs", &before, &after, &[]);
    assert!(ok, "{out}");
    let plan = env_value(&d.argv(0), "LIBVIPRS_GATE_SCOPE")
        .unwrap_or_else(|| panic!("the passenger got no plan:\n{:?}", d.argv(0)));
    let decoded = Command::new("sh")
        .arg("-c")
        .arg(format!("printf %s '{plan}' | base64 -d"))
        .output()
        .expect("decode the plan");
    let decoded = String::from_utf8_lossy(&decoded.stdout);
    assert!(decoded.contains("core|test|names_foo"), "{decoded}");

    let first = d.runs();
    let (ok, out) = d.push(
        "libviprs",
        &before,
        &after,
        &[("LIBVIPRS_PREPUSH_ALL", "1")],
    );
    assert!(ok, "{out}");
    assert!(d.runs() > first, "{out}");
    for n in first..d.runs() {
        assert!(
            env_value(&d.argv(n), "LIBVIPRS_GATE_SCOPE").is_none(),
            "LIBVIPRS_PREPUSH_ALL=1 still scoped the run: {:?}",
            d.argv(n)
        );
    }
}

#[test]
fn a_tip_with_red_tests_runs_the_compile_and_lint_half_and_not_the_suite() {
    let d = Depot::new();
    let before = d.ws.commit("libviprs", "base", &[("src/a.rs", "// a\n")]);
    let after = d.ws.commit(
        "libviprs",
        "tests first\n\nRed-tests: #879",
        &[("tests/red.rs", "// red\n")],
    );

    let (ok, out) = d.push("libviprs", &before, &after, &[]);
    assert!(ok, "{out}");
    assert_eq!(d.runs(), 1, "{out}");
    assert_eq!(d.read("host.log"), "", "{out}");
    assert!(
        d.luggage_has(0, "hook.sh"),
        "the lint half did not ride:\n{out}"
    );
    assert!(
        !d.luggage_has(0, "depot-suite.sh"),
        "the suite rode as well:\n{out}"
    );
    assert_eq!(d.luggage(0, "libviprs/tests/red.rs"), "// red\n");
}

#[test]
fn an_unreachable_depot_refuses_the_push_loudly_and_names_no_skip_switch() {
    let d = Depot::new();
    let before = d.ws.commit("libviprs", "base", &[("src/a.rs", "// a\n")]);
    let after = d.ws.commit("libviprs", "change", &[("src/a.rs", "// b\n")]);

    let (ok, out) = d.push("libviprs", &before, &after, &[("FAKE_DEPOT_MODE", "down")]);
    assert!(
        !ok,
        "the push went through with the depot unreachable:\n{out}"
    );
    assert!(out.contains("depot"), "{out}");
    assert!(
        !out.to_uppercase().contains("SKIP") && !out.contains("--no-verify"),
        "the refusal names a way around itself:\n{out}"
    );
    assert_eq!(d.read("host.log"), "", "{out}");
}

#[test]
fn a_red_passenger_refuses_the_push() {
    let d = Depot::new();
    let before = d.ws.commit("libviprs", "base", &[("src/a.rs", "// a\n")]);
    let after = d.ws.commit("libviprs", "change", &[("src/a.rs", "// b\n")]);
    let (ok, out) = d.push("libviprs", &before, &after, &[("FAKE_DEPOT_RUN_RC", "1")]);
    assert!(!ok, "{out}");
}

#[test]
fn the_gate_with_no_arguments_does_not_trip_set_u() {
    let d = Depot::new();
    let core = d.ws.repo("libviprs");
    let tests = d.ws.repo("libviprs-tests");
    d.ws.commit("libviprs", "c", &[("src/a.rs", "// a\n")]);
    let script = tests.join("tools/depot-run.sh");

    for shell in ["bash", "/bin/bash"] {
        let out = Command::new(shell)
            .arg(&script)
            .arg("gate")
            .env("PATH", d.path())
            .env("FAKE_DIR", &d.dir)
            .env("LIBVIPRS_DIR", &core)
            .env("LIBVIPRS_TESTS_DIR", &tests)
            .env_remove("LIBVIPRS_HOOKS_SKIP_MARS")
            .output()
            .expect("run depot-run.sh gate");
        let err = String::from_utf8_lossy(&out.stderr);
        assert!(!err.contains("unbound variable"), "{shell}: {err}");
        assert!(out.status.success(), "{shell}: {err}");
    }
}

#[test]
fn two_worktrees_never_share_a_cache_key() {
    let d = Depot::new();
    let root = d.ws.repo("libviprs");
    let mut keys = Vec::new();
    for (i, name) in ["lane-349a", "lane-349b"].iter().enumerate() {
        let tree = d.ws.worktree("libviprs", name);
        stage(&tree, "src/lib.rs", "// staged\n");
        let out = d
            .hook_command(&root.join(".git/hooks/pre-commit"), &tree, &[])
            .output()
            .expect("run the hook from the worktree");
        assert!(out.status.success(), "{}", text(&out));
        keys.push(flag(&d.argv(i), "--cache-key").expect("a cache key"));
    }
    assert_ne!(
        keys[0], keys[1],
        "two worktrees share the cache key {}",
        keys[0]
    );
    assert!(keys[0].contains("lane-349a"), "{keys:?}");
    for key in &keys {
        assert!(
            key.chars()
                .all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || "._-".contains(c)),
            "{key} is not a key the depot accepts"
        );
    }
}

#[test]
fn clean_drops_the_caches_of_this_worktree_and_nothing_else() {
    let d = Depot::new();
    let tests = d.ws.repo("libviprs-tests");
    let out = d
        .hook_command(
            &tests.join("tools/depot-run.sh"),
            &d.ws.repo("libviprs"),
            &[],
        )
        .arg("clean")
        .output()
        .expect("run depot-run.sh clean");
    let shown = text(&out);
    assert!(out.status.success(), "{shown}");
    let log = d.read("busfactory.log");
    let drops: Vec<&str> = log.lines().filter(|l| l.contains("cache drop")).collect();
    assert!(!drops.is_empty(), "nothing was dropped:\n{log}");
    for line in drops {
        assert!(line.contains("libviprs-"), "{line}");
    }
    assert_eq!(d.runs(), 0, "{shown}");
    assert_eq!(d.read("host.log"), "", "{shown}");
}
