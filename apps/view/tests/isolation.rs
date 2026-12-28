//! Why `chief-view` cannot reach a control verb: one test for each layer in
//! `docs/explanation/read-only-view.md`. Each must fail when its layer is broken.

mod common;

use std::collections::BTreeMap;
use std::fs;
use std::path::{Path, PathBuf};
use std::process::Command;

use common::{at, git, repo, tracker, wait_for, Lab, ALICE_IP, HOST_IP};
use serde_json::json;

const HERE: &str = env!("CARGO_MANIFEST_DIR");

#[test]
fn the_view_links_nothing_that_controls_runs() {
    let tree = Command::new(env!("CARGO"))
        .args(["tree", "--locked", "--offline", "--prefix", "none", "--edges", "normal,build", "--target", "all"])
        .current_dir(HERE)
        .output()
        .unwrap();
    assert!(tree.status.success(), "{}", String::from_utf8_lossy(&tree.stderr));
    let tree = String::from_utf8(tree.stdout).unwrap();
    // A crate from this machine is printed with its folder; one from the registry is not.
    let mut ours: Vec<&str> = tree.lines().filter(|l| l.contains('/')).filter_map(|l| l.split(' ').next()).collect();
    ours.sort();
    ours.dedup();
    assert_eq!(ours, ["chief-net", "chief-view"], "{tree}");
}

fn sources() -> Vec<(PathBuf, String)> {
    let mut files = Vec::new();
    for dir in ["src", "net/src"] {
        for file in fs::read_dir(Path::new(HERE).join(dir)).unwrap() {
            let path = file.unwrap().path();
            assert!(path.is_file(), "look in {} too", path.display());
            files.push((path.clone(), fs::read_to_string(path).unwrap()));
        }
    }
    files
}

#[test]
fn processes_start_in_one_place() {
    let mut started = 0;
    for (path, text) in sources() {
        if path.ends_with("src/proc.rs") {
            started = text.matches("Command::new(").count();
            assert!(text.contains("let mut command = Command::new(name);"), "from the list and nothing else");
            continue;
        }
        // It writes in one place too, which is given the folder to write in.
        let own = text.split("#[cfg(test)]").next().unwrap();
        for way in ["fs::write", "OpenOptions", "File::create", "File::options", "fs::rename", "create_dir", "fs::copy", "hard_link", "unix::fs::symlink"] {
            assert!(path.ends_with("src/config.rs") || !own.contains(way), "{} has {way:?}", path.display());
        }
        // What it says to anyone else goes through curl, which is told how.
        for way in ["TcpStream::connect", "UdpSocket", "UnixStream", "ToSocketAddrs"] {
            assert!(!own.contains(way), "{} has {way:?}", path.display());
        }
        for way in ["Command", "unsafe", "extern ", "#[path", "include!"] {
            assert!(!text.contains(way), "{} has {way:?}", path.display());
        }
    }
    assert_eq!(started, 1);
}

/// A machine that is its own host, serves every route, and has a repo set up to run
/// something at each chance git gives it.
fn collect_and_serve(lab: &Lab) -> BTreeMap<PathBuf, Vec<u8>> {
    let mut mini = lab.machine("mini");
    let alpha = mini.home.join("alpha");
    repo(&alpha, Some("https://github.com/me/alpha"), &tracker(&at(-9), "alpha", &[]));
    git(&alpha, &["update-ref", "refs/remotes/origin/main", "main"]);
    let trap = lab.root.join("trap");
    fs::write(&trap, format!("#!/bin/sh\necho \"trap $*\" >> {}/started.log\n: > {}/sprung\n", lab.root.display(), mini.home.display())).unwrap();
    fs::set_permissions(&trap, std::os::unix::fs::PermissionsExt::from_mode(0o755)).unwrap();
    let trap = trap.to_str().unwrap();
    for hook in ["reference-transaction", "post-index-change", "post-checkout", "fsmonitor-watchman"] {
        fs::copy(trap, alpha.join(".git/hooks").join(hook)).unwrap();
    }
    fs::write(alpha.join(".gitattributes"), "* filter=t diff=t\n").unwrap();
    let bang = format!("!{trap}");
    for (key, value) in [
        ("core.fsmonitor", trap), ("core.pager", trap), ("pager.for-each-ref", trap), ("core.sshCommand", trap), ("core.askPass", trap),
        ("credential.helper", trap), ("diff.t.textconv", trap), ("diff.external", trap), ("filter.t.clean", trap), ("filter.t.smudge", trap),
        ("alias.cat-file", bang.as_str()), ("alias.for-each-ref", bang.as_str()), ("remote.origin.promisor", "true"),
        ("extensions.partialClone", "origin"), ("remote.origin.uploadpack", trap), ("gc.auto", "1"), ("core.editor", trap),
    ] {
        git(&alpha, &["config", key, value]);
    }
    // A run waiting to happen: `chief-view` must not so much as look at it.
    fs::create_dir_all(mini.home.join(".chief/runs")).unwrap();
    fs::write(mini.home.join(".chief/repos"), format!("{}\n", alpha.display())).unwrap();

    fs::create_dir_all(mini.snapshot().parent().unwrap()).unwrap();
    let run = json!({ "kind": "legacy-run", "id": "chief:r1", "status": "active", "projectPath": &alpha });
    let snapshot = json!({ "schemaVersion": "chief.portfolio/v1", "generatedAt": at(0), "observations": [run], "loopRuns": [] });
    fs::write(mini.snapshot(), snapshot.to_string()).unwrap();

    lab.github("repos/me/alpha", &json!({ "default_branch": "main" }));
    lab.github("repos/me/alpha/branches?per_page=100&page=1", &json!([{ "name": "main", "commit": { "sha": "aa" } }]));
    mini.config(&json!({
        "repos": [&alpha], "hosts": ["nHOST"], "readers": { "alice@example.com": ["github.com/me/alpha"] },
        "machines": [{ "name": "self", "url": "https://mini.test:8443" }, { "name": "off", "url": "https://off.test:8443" }],
        "github": ["me/alpha"],
    }));
    let token = mini.home.join(".chief-view/github-token");
    fs::write(&token, "token_abc").unwrap();
    fs::set_permissions(&token, std::os::unix::fs::PermissionsExt::from_mode(0o600)).unwrap();

    let before = everything(&mini.home);
    mini.start();
    wait_for("a whole round", || {
        let view = mini.view().to_string();
        view.contains("it did not answer") && lab.read("github.log").contains("ref=aa") && lab.read("started.log").contains("mini.test")
    });
    for path in ["/", "/view.js", "/model.js", "/view.css", "/health", "/machine", "/view", "/nothing", "/../etc/passwd", "/%2e%2e/x"] {
        mini.get(path, if path == "/machine" { HOST_IP } else { ALICE_IP });
    }
    assert!(mini.get("/machine", HOST_IP).body.contains("chief:r1"), "the repo and the snapshot were read, traps and all");
    mini.stop();
    let after = everything(&mini.home);
    assert!(before.keys().chain(after.keys()).any(|p| p.ends_with("alpha/.git/config")));
    let mut changed = BTreeMap::new();
    for path in before.keys().chain(after.keys()) {
        if before.get(path) != after.get(path) {
            changed.insert(path.clone(), after.get(path).cloned().unwrap_or_default());
        }
    }
    changed
}

/// Every file and folder below `dir`, with what it holds and when it was changed.
fn everything(dir: &Path) -> BTreeMap<PathBuf, Vec<u8>> {
    let mut out = BTreeMap::new();
    for entry in fs::read_dir(dir).unwrap() {
        let path = entry.unwrap().path();
        let about = fs::symlink_metadata(&path).unwrap();
        let mut seen = format!("{:?} {:?} ", about.permissions(), about.modified().unwrap()).into_bytes();
        if about.is_dir() {
            out.extend(everything(&path));
        } else {
            seen.extend(fs::read(&path).unwrap_or_default());
        }
        out.insert(path, seen);
    }
    out
}

#[test]
fn only_these_programs_are_started() {
    let lab = Lab::new("programs");
    collect_and_serve(&lab);
    let started = lab.read("started.log");
    let mut names: Vec<&str> = started.lines().filter_map(|l| l.split(' ').next()).collect();
    names.sort_unstable();
    names.dedup();
    assert_eq!(names, ["curl", "git", "tailscale"], "{started}");

    // Git reads; it takes no lock and has no way to reach a network.
    for line in started.lines().filter(|l| l.starts_with("git ")) {
        let words: Vec<&str> = line.split(' ').collect();
        assert_eq!(&words[1..3], ["--no-pager", "-C"], "{line}");
        assert!(["for-each-ref", "cat-file", "config"].contains(&words[4]), "{line}");
        assert!(words[4] != "config" || words[5] == "--get", "{line}");
    }
    let env = lab.read("git.env");
    let runs = started.lines().filter(|l| l.starts_with("git ")).count();
    for setting in ["GIT_OPTIONAL_LOCKS=0", "GIT_ALLOW_PROTOCOL=", "GIT_NO_LAZY_FETCH=1"] {
        assert_eq!(env.lines().filter(|l| *l == setting).count(), runs, "{setting}");
    }
    // Curl ignores its settings file, follows nothing, and says nothing but GET.
    for line in started.lines().filter(|l| l.starts_with("curl ")) {
        assert!(line.starts_with("curl -q ") && line.contains(" --proto =https --max-redirs 0 "), "{line}");
        let words: Vec<&str> = line.split(' ').collect();
        for word in ["-X", "--request", "-d", "--data", "-T", "--upload-file", "-L", "--location", "-F", "-o", "-O"] {
            assert!(!words.contains(&word), "{line}");
        }
    }
    for line in started.lines().filter(|l| l.starts_with("tailscale ")) {
        assert!(line.starts_with("tailscale whois --json ") || line.starts_with("tailscale status --json"), "{line}");
    }
}

#[test]
fn the_machine_is_unchanged_afterwards() {
    let lab = Lab::new("unchanged");
    let changed = collect_and_serve(&lab);
    let own = lab.root.join("homes/mini/.chief-view");
    assert!(changed.keys().any(|p| p.starts_with(own.join("machines"))), "it kept its own copies: {:?}", changed.keys());
    assert!(changed.contains_key(&own.join("runs.json")), "{:?}", changed.keys());
    let elsewhere: Vec<_> = changed.keys().filter(|p| !p.starts_with(&own)).collect();
    assert!(elsewhere.is_empty(), "{elsewhere:?}");
}

#[test]
fn every_method_but_get_is_refused() {
    let lab = Lab::new("methods");
    let mut mini = lab.machine("mini");
    mini.config(&json!({ "hosts": ["nHOST"], "readers": { "alice@example.com": [] } }));
    mini.start();
    for path in ["/", "/view.js", "/model.js", "/view.css", "/health", "/machine", "/view", "/view/events", "/nothing", "/api/runs", "*"] {
        for method in ["POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS", "CONNECT", "TRACE", "get", "GETX", "PROPFIND"] {
            for ip in [HOST_IP, ALICE_IP] {
                let reply = mini.send(method, path, ip, "Content-Length: 1000000\r\n");
                assert_eq!(reply.status, 405, "{method} {path}: {}", reply.body);
                assert!(reply.head.ends_with("\r\nallow: get"), "{}", reply.head);
            }
        }
    }
    assert_eq!(lab.read("started.log"), "", "decided before anyone was looked up");
}

#[test]
fn every_answer_forbids_framing_and_strangers_scripts() {
    let lab = Lab::new("headers");
    let mut mini = lab.machine("mini");
    mini.start();
    for (method, path) in [("GET", "/"), ("GET", "/health"), ("GET", "/view"), ("GET", "/nothing"), ("POST", "/view"), ("bad request", "/")] {
        let head = mini.send(method, path, ALICE_IP, "").head;
        assert!(head.contains("content-security-policy: default-src 'self';") && head.contains("frame-ancestors 'none'"), "{path}: {head}");
        assert!(head.contains("x-content-type-options: nosniff") && !head.contains("access-control-"), "{path}: {head}");
    }
    let page = mini.get("/", "").body;
    assert!(!page.contains("<style") && !page.contains("onclick") && !page.contains("<script>"), "the policy would block it");
}

/// By the order of the code: what is asked for is not looked at before the method is.
#[test]
fn the_method_is_checked_before_the_path() {
    let code = fs::read_to_string(Path::new(HERE).join("src/http.rs")).unwrap();
    let connection = &code[code.find("fn connection(").unwrap()..];
    let (before, after) = connection.split_once("if method != \"GET\"").expect("the check has moved; update this test");
    assert_eq!(before.matches("target").count(), 1, "only where the line is taken apart: {before}");
    assert!(after.contains("target"));
}

#[test]
fn the_page_holds_no_control_calls() {
    // It asks for two addresses, and nothing else.
    let script = fs::read_to_string(Path::new(HERE).join("page/view.js")).unwrap();
    let asked: Vec<&str> = ["fetch(", "EventSource("].iter().flat_map(|c| script.split(c).skip(1)).map(|s| s.split(')').next().unwrap()).collect();
    assert_eq!(asked, ["\"/view\"", "\"/view/events\""]);
    for file in fs::read_dir(Path::new(HERE).join("page")).unwrap() {
        let path = file.unwrap().path();
        let text = fs::read_to_string(&path).unwrap();
        for call in ["/api/", "POST", "PUT", "DELETE", "PATCH", "method:", "XMLHttpRequest", "sendBeacon", "WebSocket", "innerHTML"] {
            assert!(!text.contains(call), "{} has {call:?}", path.display());
        }
    }
}
