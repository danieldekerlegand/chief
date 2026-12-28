//! What the design promises of the host, against real processes and real repos.

mod common;

use std::fs;

use common::{at, commit, git, repo, tracker, wait_for, write_tracker, script, which, Lab, Machine, ALICE_IP, BOB_IP, HOST_IP, TAGGED_IP};
use serde_json::{json, Value};

const ALPHA: &str = "github.com/me/alpha";

/// A laptop with `alpha` on `main`, and the host with it on `work`, both listed.
fn two(lab: &Lab, on_laptop: &Value, on_host: &Value) -> (Machine, Machine) {
    let (mut laptop, host) = (lab.machine("laptop"), lab.machine("mini"));
    repo(&laptop.home.join("alpha"), Some("git@github.com:Me/Alpha.git"), on_laptop);
    repo(&host.home.join("src/alpha"), Some("https://user:secret@github.com/me/alpha"), &tracker(&at(-115_000), "base", &[]));
    git(&host.home.join("src/alpha"), &["checkout", "-qb", "work"]);
    commit(&host.home.join("src/alpha"), on_host);
    laptop.config(&json!({ "repos": [laptop.home.join("alpha")], "hosts": ["nHOST"] }));
    host.config(&json!({
        "repos": [host.home.join("src/alpha")],
        "readers": { "alice@example.com": [ALPHA] },
        "machines": [{ "name": "laptop", "url": "https://laptop.test:8443" }],
    }));
    laptop.start();
    (laptop, host)
}

fn heard(host: &Machine, name: &str) -> Value {
    let view = host.view();
    view["machines"].as_array().unwrap().iter().find(|m| m["name"] == name).cloned().unwrap_or_default()
}

#[test]
fn two_machines_with_one_repo_show_it_once() {
    let lab = Lab::new("two");
    let (mut laptop, mut host) = two(
        &lab,
        &tracker(&at(-600), "from-main", &[("a", &at(-600), "a-old"), ("b", &at(-30), "b-new")]),
        &tracker(&at(-60), "from-work", &[("a", &at(-60), "a-new"), ("b", &at(-900), "b-old")]),
    );
    host.start();
    wait_for("the laptop to be heard", || heard(&host, "laptop")["live"] == true);

    let view = host.view();
    assert_eq!(view["repos"].as_array().unwrap().len(), 1, "{view}");
    let alpha = &view["repos"][0];
    assert_eq!(alpha["key"], ALPHA);
    assert_eq!(alpha["tracker"]["items"][0]["title"], "from-work");
    assert_eq!(alpha["source"], json!({ "machine": "mini", "branches": ["work"], "workingTree": true }));
    assert_eq!(alpha["defaultDiffers"], true);
    let lanes: Vec<_> = (alpha["loops"].as_array().unwrap().iter())
        .map(|l| (l["stage"].as_str().unwrap(), l["source"]["machine"].as_str().unwrap(), l["source"]["branches"][0].as_str().unwrap()))
        .collect();
    assert_eq!(lanes, [("a-new", "mini", "work"), ("b-new", "laptop", "main")]);

    // Switched off: what it had stays, with when it was last heard from. The host is
    // started again too, so this is what it kept on disk.
    laptop.stop();
    host.stop();
    host.start();
    wait_for("the laptop to be missed", || heard(&host, "laptop")["problem"] == "it did not answer");
    let off = heard(&host, "laptop");
    assert_eq!(off["live"], false);
    let ago = chief_view::clock::now() - off["heardAt"].as_i64().unwrap();
    assert!((0..60).contains(&ago), "{off}");
    assert_eq!(host.view()["repos"][0]["loops"][1]["stage"], "b-new");

    // And back again, with news.
    write_tracker(&laptop.home.join("alpha"), &tracker(&at(0), "newest", &[]));
    laptop.start();
    host.start();
    wait_for("the news", || host.view()["repos"][0]["tracker"]["title"] == "newest");
    let alpha = &host.view()["repos"][0];
    assert_eq!(alpha["source"], json!({ "machine": "laptop", "branches": ["main"], "workingTree": true }));

    // Taken off the list, it takes its copy with it.
    let machines = host.home.join(".chief-view/machines");
    let kept = || fs::read_dir(&machines).unwrap().count();
    assert_eq!(kept(), 1);
    host.config(&json!({ "repos": [host.home.join("src/alpha")], "readers": { "alice@example.com": [ALPHA] } }));
    host.start();
    wait_for("the copy to go", || kept() == 0);
    assert!(!host.view().to_string().contains("laptop"));
}

#[test]
fn a_copy_dated_in_the_future_does_not_win() {
    let lab = Lab::new("future");
    let (_laptop, mut host) = two(
        &lab,
        &tracker(&at(86_400), "wrong-clock", &[("a", &at(86_400), "wrong-clock")]),
        &tracker(&at(-60), "honest", &[("a", &at(-60), "honest")]),
    );
    host.start();
    wait_for("the laptop to be heard", || heard(&host, "laptop")["live"] == true);
    let alpha = &host.view()["repos"][0];
    assert_eq!((&alpha["tracker"]["title"], &alpha["loops"][0]["stage"]), (&json!("honest"), &json!("honest")));
}

#[test]
fn each_branch_and_the_folder_itself_are_read() {
    let lab = Lab::new("branches");
    let mut mini = lab.machine("mini");
    let alpha = mini.home.join("alpha");
    repo(&alpha, None, &tracker(&at(-900), "main", &[]));
    for n in 0..25 {
        git(&alpha, &["checkout", "-qb", &format!("b{n:02}"), "main"]);
        commit(&alpha, &tracker(&at(-800 + n), &format!("b{n:02}"), &[]));
    }
    git(&alpha, &["checkout", "-qb", "same", "main"]);
    git(&alpha, &["update-ref", "refs/remotes/origin/far", "b07"]);
    git(&alpha, &["checkout", "-qb", "broken", "main"]);
    fs::write(alpha.join(".github/roadmap/roadmap.json"), "{\"schemaVersion\":\"chief.readme-tracker/v9\"}").unwrap();
    git(&alpha, &["commit", "-qam", "newer"]);
    git(&alpha, &["checkout", "-q", "same"]);
    write_tracker(&alpha, &tracker(&at(-1), "not committed", &[]));
    fs::create_dir_all(mini.home.join("empty")).unwrap();
    mini.config(&json!({ "repos": [&alpha, mini.home.join("empty"), "/nowhere"], "hosts": ["nHOST"], "readers": { "alice@example.com": ["mini/alpha"] } }));
    mini.start();

    let doc: Value = serde_json::from_str(&mini.get("/machine", HOST_IP).body).unwrap();
    let copies = doc["repos"][0]["copies"].as_array().unwrap();
    let find = |title: &str| copies.iter().find(|c| c["tracker"]["title"] == title);
    // The default branch and the folder, then the 20 others with the newest commits.
    assert_eq!((copies.len(), &doc["repos"][0]["leftOut"]), (22, &json!(5)));
    assert_eq!(find("main").unwrap()["branches"], json!(["main", "same"]));
    assert_eq!(find("not committed").unwrap(), &json!({
        "branches": ["same"], "default": false, "workingTree": true, "committedAt": null, "tracker": find("not committed").unwrap()["tracker"],
    }));
    assert_eq!(find("b07").unwrap()["branches"], json!(["b07", "origin/far"]));
    assert_eq!(doc["repos"][0]["unreadable"], json!(["broken"]));
    assert_eq!(doc["repos"][0]["origin"], Value::Null);
    let problems = doc["problems"].to_string();
    assert!(problems.contains("empty: git failed") && problems.contains("nowhere: there is no such folder"), "{problems}");
    assert!(!doc.to_string().contains(lab.root.to_str().unwrap()), "no path leaves the machine");
    let view = mini.view();
    assert_eq!((&view["repos"][0]["tracker"]["title"], &view["machines"][0]["unreadRepos"]), (&json!("not committed"), &json!(2)));
}

#[test]
fn only_listed_devices_and_people_are_answered() {
    let lab = Lab::new("who");
    let mut mini = lab.machine("mini");
    repo(&mini.home.join("alpha"), Some("git@github.com:me/alpha"), &tracker(&at(-9), "alpha", &[]));
    repo(&mini.home.join("beta"), Some("git@github.com:me/beta"), &tracker(&at(-9), "beta", &[]));

    // With no config nobody is told anything.
    mini.start();
    for (path, ip) in [("/machine", HOST_IP), ("/view", ALICE_IP), ("/view/events", ALICE_IP)] {
        assert_eq!(mini.get(path, ip).status, 403, "{path}");
    }
    mini.config(&json!({
        "repos": [mini.home.join("alpha"), mini.home.join("beta")],
        "hosts": ["nHOST", "nTAG", ""],
        "readers": { "alice@example.com": [ALPHA], "bob@example.com": [] },
    }));
    // A device is listed by its id; whether a person is signed in on it does not matter.
    assert_eq!(mini.get("/machine", HOST_IP).status, 200);
    assert_eq!(mini.get("/machine", TAGGED_IP).status, 200);
    assert_eq!(mini.get("/machine", ALICE_IP).status, 403, "the same person's phone is not the host");
    lab.device("100.64.0.5", "", "odd", "alice@example.com", false);
    assert_eq!(mini.get("/machine", "100.64.0.5").status, 403, "a device without an id is not the \"\" in the list");
    assert_eq!(mini.get("/view", TAGGED_IP).status, 403, "nobody is signed in on it");
    let alice = mini.get("/view", ALICE_IP).body;
    assert!(alice.contains("alpha") && !alice.contains("beta"), "{alice}");
    let bob = mini.get("/view", BOB_IP).body;
    assert!(!bob.contains("alpha") && !bob.contains("beta") && !bob.contains("mini"), "{bob}");

    // Unknown callers, forged ones, other names for this machine, and a broken config.
    for ip in ["", "100.64.9.9", "127.0.0.1", "8.8.8.8"] {
        assert_eq!(mini.get("/view", ip).status, 401, "{ip}");
        assert_eq!(mini.get("/machine", ip).status, 401, "{ip}");
    }
    assert_eq!(mini.send("GET", "/view", ALICE_IP, "Tailscale-User-Login: bob@example.com\r\n").status, 403);
    assert_eq!(mini.send("GET", "/view", ALICE_IP, "Tailscale-Funnel-Request: ?1\r\n").status, 401);
    for (host, status) in [("evil.example", 403), ("mini.tail1.ts.net:8443", 200), ("laptop.tail1.ts.net", 403)] {
        assert_eq!(mini.send("GET", "/view", ALICE_IP, &format!("Host: {host}\r\n")).status, status, "{host}");
        assert_eq!(mini.send("GET", "/health", "", &format!("Host: {host}\r\n")).status, status, "{host}");
    }
    fs::write(mini.home.join(".chief-view/config.json"), "{\"repos\": [\"/secret/place\"], \"oops\": 1}").unwrap();
    let broken = mini.get("/view", ALICE_IP);
    assert!(broken.status == 503 && !broken.body.contains("secret"), "{}", broken.body);
}

#[test]
fn nothing_new_is_answered_with_304() {
    let lab = Lab::new("etag");
    let (laptop, mut host) = two(&lab, &tracker(&at(-9), "a", &[]), &tracker(&at(-60), "b", &[]));
    host.start();
    wait_for("the laptop to be heard", || heard(&host, "laptop")["live"] == true);
    for (machine, path, ip) in [(&laptop, "/machine", HOST_IP), (&host, "/view", ALICE_IP)] {
        let first = machine.get(path, ip);
        let etag = first.head.lines().find_map(|l| l.strip_prefix("etag: ")).unwrap().to_string();
        let again = machine.send("GET", path, ip, &format!("If-None-Match: {etag}\r\n"));
        assert_eq!((again.status, again.body.as_str()), (304, ""), "{path}");
        assert!(!again.head.contains("access-control"), "no other page may read it");
    }
    write_tracker(&laptop.home.join("alpha"), &tracker(&at(0), "news", &[]));
    wait_for("the news", || laptop.get("/machine", HOST_IP).body.contains("news"));
}

#[test]
fn a_machine_that_answers_nonsense_keeps_its_last_copy() {
    let lab = Lab::new("nonsense");
    let (_laptop, mut host) = two(&lab, &tracker(&at(-9), "good", &[]), &tracker(&at(-60), "b", &[]));
    host.start();
    wait_for("the laptop to be heard", || heard(&host, "laptop")["live"] == true);
    let big = format!("HTTP/2 200 \r\n\r\n{}", "x".repeat(5 << 20));
    for (answer, says) in [
        ("HTTP/2 200 \r\n\r\n{\"schemaVersion\":\"chief.machine/v1\",\"repos\":[", "not a chief-view document"),
        ("HTTP/2 200 \r\n\r\n{\"schemaVersion\":\"chief.machine/v7\"}", "another version"),
        ("HTTP/2 302 \r\nlocation: https://evil.example/\r\n\r\n", "it answered 302"),
        ("HTTP/2 403 \r\n\r\n", "it refused this host"),
        ("HTTP/2 304 \r\n\r\n", ""),
        (&big, "its answer was longer than this build reads"),
        ("", "it did not answer"),
    ] {
        fs::write(lab.root.join("answer.laptop"), answer).unwrap();
        host.start();
        wait_for(says, || heard(&host, "laptop")["problem"].as_str().unwrap_or_default().contains(says) && heard(&host, "laptop")["live"] == says.is_empty());
        assert_eq!(host.view()["repos"][0]["tracker"]["title"], "good", "{says}");
    }
}

#[test]
fn a_hostile_answer_does_not_fill_the_hosts_memory() {
    let lab = Lab::new("huge");
    let (laptop, mut host) = two(&lab, &tracker(&at(-9), "good", &[]), &tracker(&at(-60), "b", &[]));
    let names: Vec<String> = (0..150_000).map(|n| format!("b{n}")).collect();
    let rows: Vec<Value> = (0..2_100).map(|n| json!({ "id": format!("{n}") })).collect();
    let copy = json!({ "branches": names, "default": true, "workingTree": false, "committedAt": null, "tracker": { "updated": at(-1), "items": rows, "loops": rows } });
    let mut doc: Value = serde_json::from_str(&laptop.get("/machine", HOST_IP).body).unwrap();
    doc["repos"][0]["copies"] = json!([copy]);
    fs::write(lab.root.join("answer.laptop"), format!("HTTP/2 200 \r\n\r\n{doc}")).unwrap();
    host.start();
    wait_for("the answer to be read", || heard(&host, "laptop")["live"] == true);
    let view = host.view();
    let repo = &view["repos"][0];
    assert_eq!(repo["tracker"]["items"].as_array().unwrap().len(), 2000);
    assert_eq!((repo["loops"].as_array().unwrap().len(), &repo["loopsLeftOut"]), (200, &json!(1_800)));
    assert_eq!(repo["source"]["branches"].as_array().unwrap().len(), 5);
    assert!(host.get("/view", ALICE_IP).body.len() < 2 << 20);
}

/// What `check` says of names that match nothing, or that would be two repos in one.
#[test]
fn check_names_what_a_reader_cannot_see() {
    let lab = Lab::new("check");
    let host = lab.machine("mini");
    let (notes, other) = (host.home.join("a/Notes"), host.home.join("b/notes"));
    repo(&notes, None, &tracker(&at(-9), "one", &[]));
    repo(&other, None, &tracker(&at(-9), "two", &[]));
    host.config(&json!({ "repos": [notes, other], "readers": { "alice@example.com": ["mini/notes", "laptop/notes"] } }));
    let out = std::process::Command::new(env!("CARGO_BIN_EXE_chief-view"))
        .arg("check")
        .env_clear()
        .env("HOME", &host.home)
        .env("PATH", lab.root.join("bin"))
        .output()
        .unwrap();
    let said = String::from_utf8(out.stdout).unwrap();
    assert!(said.contains("called notes; only the first is shown"), "{said}");
    assert!(said.contains("nothing read so far is called laptop/notes"), "{said}");
    assert!(!said.contains("is called mini/notes"), "{said}");
    assert!(said.contains("another host calls it <the name it gives this machine>/notes"), "{said}");
}

/// Whoever may push to a branch of a listed repo can write a tracker.
#[test]
#[cfg(target_os = "linux")]
fn hostile_branches_do_not_fill_the_memory() {
    // Small to send and large to hold: 500 times as much, and just as much as is read.
    let hostile = |n: usize, rounds: usize| {
        let mut t = tracker(&at(-(n as i64)), &format!("hostile {n}"), &[]);
        let rounds: Vec<Value> = (0..rounds / 5).map(|i| json!({ "at": i % 10 })).collect();
        t["items"] = (0..5).map(|i| json!({ "id": format!("{n} {i}"), "rounds": rounds })).collect();
        t
    };
    let lab = Lab::new("hostile");
    let file = |sha: &str| format!("repos/me/alpha/contents/.github/roadmap/roadmap.json?ref={sha}");
    lab.github("repos/me/alpha", &json!({ "default_branch": "main" }));
    let sha = |n: usize| format!("{n:040x}");
    let branches: Vec<Value> = (0..50).map(|n| json!({ "name": if n == 0 { "main".into() } else { format!("b{n:02}") }, "commit": { "sha": sha(n) } })).collect();
    lab.github("repos/me/alpha/branches?per_page=100&page=1", &json!(branches));
    lab.github(&file(&sha(0)), &tracker(&at(-9_000), "the real one", &[]));
    for n in 1..50 {
        lab.github(&file(&sha(n)), &hostile(n, if n % 2 == 0 { 115_000 } else { 5_500 }));
    }
    let mut host = lab.machine("mini");
    let beta = host.home.join("beta");
    repo(&beta, Some("git@github.com:me/beta"), &tracker(&at(-9), "beta", &[]));
    for n in 1..12 {
        git(&beta, &["checkout", "-q", "-b", &format!("b{n}"), "main"]);
        commit(&beta, &hostile(n, if n % 2 == 0 { 115_000 } else { 5_500 }));
    }
    git(&beta, &["checkout", "-q", "main"]);
    host.config(&json!({ "repos": [beta], "github": ["me/alpha"], "readers": { "alice@example.com": [ALPHA, "github.com/me/beta"] } }));
    let token = host.home.join(".chief-view/github-token");
    fs::write(&token, "token_abc").unwrap();
    fs::set_permissions(&token, std::os::unix::fs::PermissionsExt::from_mode(0o600)).unwrap();
    host.start();
    wait_for("both to be read", || heard(&host, "GitHub")["live"] == true && host.view()["repos"].as_array().unwrap().len() == 2);
    let view = host.view().to_string();
    assert!(view.contains("\"unreadable\":[") && view.contains("\"main\""), "{view:.2000}");
    let peak = host.peak();
    // 104 to 146 as the two reads overlap or not; 265 and more with either limit gone.
    assert!(peak < 200, "{peak} MB");
}

/// As when two loops of one repo each have a clone.
#[test]
fn two_clones_on_one_machine_are_both_read() {
    let lab = Lab::new("clones");
    let (mut laptop, mut host) = two(&lab, &tracker(&at(-60), "one", &[("a", &at(-60), "x")]), &tracker(&at(-90), "the host's", &[]));
    let (one, second) = (laptop.home.join("alpha"), laptop.home.join("alpha-2"));
    assert!(one.is_dir());
    repo(&second, Some("git@github.com:me/alpha.git"), &tracker(&at(-5), "two", &[("b", &at(-5), "x")]));
    laptop.config(&json!({ "repos": [one, second], "hosts": ["nHOST"] }));
    laptop.start();
    host.start();
    wait_for("the laptop to be heard", || heard(&host, "laptop")["live"] == true);
    let shown = &host.view()["repos"][0];
    assert_eq!((&shown["tracker"]["title"], shown["loops"].as_array().unwrap().len()), (&json!("two"), 2), "{shown}");
}

#[test]
fn a_repo_with_no_origin_joins_no_other() {
    // mini:gamma.git is a remote on a box called mini; mini/gamma is mini's own folder.
    let lab = Lab::new("gamma");
    let (mut laptop, mut host) = (lab.machine("laptop"), lab.machine("mini"));
    let (a, b) = (lab.root.join("a/gamma"), lab.root.join("b/gamma"));
    repo(&a, Some("mini:gamma.git"), &tracker(&at(-1), "the laptop's", &[]));
    repo(&b, None, &tracker(&at(-60), "mini's own", &[]));
    laptop.config(&json!({ "repos": [a], "hosts": ["nHOST"] }));
    host.config(&json!({ "repos": [b], "machines": [{ "name": "laptop", "url": "https://laptop.test:8443" }], "readers": { "alice@example.com": ["mini/gamma"] } }));
    laptop.start();
    host.start();
    // Its reader may see nothing of the laptop, so the page does not name it.
    wait_for("the laptop to be heard", || fs::read_dir(host.home.join(".chief-view/machines")).is_ok_and(|d| d.count() == 1));
    let view = host.view();
    assert_eq!(view["repos"].as_array().unwrap().len(), 1, "{view}");
    assert_eq!(view["repos"][0]["tracker"]["title"], "mini's own");
}

#[test]
fn what_cannot_be_read_hides_only_itself() {
    let lab = Lab::new("partial");
    let mut host = lab.machine("mini");
    let (full, partial) = (lab.root.join("full"), lab.root.join("partial"));
    repo(&full, None, &tracker(&at(-60), "on main", &[]));
    git(&full, &["checkout", "-qb", "side"]);
    commit(&full, &tracker(&at(-30), "on side", &[]));
    git(&full, &["checkout", "-q", "main"]);
    // This branch has no tracker, which is not the same as one that was never fetched.
    git(&full, &["checkout", "-qb", "bare"]);
    git(&full, &["rm", "-q", ".github/roadmap/roadmap.json"]);
    git(&full, &["commit", "-qm", "no tracker"]);
    git(&full, &["checkout", "-q", "main"]);
    git(&full, &["config", "uploadpack.allowFilter", "true"]);
    git(&lab.root, &["clone", "-q", "--filter=blob:none", &format!("file://{}", full.display()), "partial"]);
    // In this one the folders were not fetched either.
    git(&lab.root, &["clone", "-q", "--filter=tree:0", &format!("file://{}", full.display()), "treeless"]);
    // A tracker that is a pipe never ends.
    let piped = lab.root.join("piped");
    repo(&piped, None, &tracker(&at(-60), "committed", &[]));
    let file = piped.join(".github/roadmap/roadmap.json");
    fs::remove_file(&file).unwrap();
    assert!(std::process::Command::new("mkfifo").arg(&file).status().unwrap().success());
    // A tracker that is a link could be any file on the machine.
    let linked = lab.root.join("linked");
    repo(&linked, None, &tracker(&at(-60), "committed", &[]));
    fs::write(lab.root.join("elsewhere.json"), tracker(&at(-1), "SECRET", &[]).to_string()).unwrap();
    let link = linked.join(".github/roadmap/roadmap.json");
    fs::remove_file(&link).unwrap();
    std::os::unix::fs::symlink(lab.root.join("elsewhere.json"), &link).unwrap();
    // A folder that is no repo is not the one around it.
    let plain = piped.join("plain");
    fs::create_dir(&plain).unwrap();
    host.config(&json!({ "repos": [partial, lab.root.join("treeless"), piped, linked, plain, linked], "readers": { "alice@example.com": ["mini/partial", "mini/treeless", "mini/piped", "mini/linked", "mini/plain"] } }));
    host.start();
    let view = host.view();
    let of = |key: &str| view["repos"].as_array().unwrap().iter().find(|r| r["key"] == key).unwrap_or_else(|| panic!("{view}")).clone();
    assert_eq!(of("mini/partial")["tracker"]["title"], "on main", "{view}");
    assert_eq!(of("mini/partial")["unreadable"][0]["branches"], json!(["origin/side"]));
    assert_eq!(of("mini/treeless")["tracker"]["title"], "on main", "{view}");
    assert!(of("mini/treeless")["unreadable"][0]["branches"].as_array().unwrap().contains(&json!("origin/side")), "{view}");
    assert_eq!(of("mini/piped")["tracker"]["title"], "committed");
    assert_eq!(of("mini/piped")["unreadable"][0]["branches"], json!(["the folder itself"]));
    assert_eq!(of("mini/linked")["tracker"]["title"], "committed");
    assert_eq!(of("mini/linked")["unreadable"][0]["branches"], json!(["the folder itself"]));
    assert!(view["repos"].as_array().unwrap().iter().all(|r| r["key"] != "mini/plain"), "{view}");
    assert_eq!(view["machines"][0]["unreadRepos"], 1);
}

#[test]
fn repos_that_hang_do_not_hide_the_others() {
    let lab = Lab::new("hang");
    let mut mini = lab.machine("mini");
    let names = ["good", "hang-1", "hang-2", "hang-3"].map(|n| lab.root.join(n));
    names.iter().for_each(|at| repo(at, None, &tracker(&common::at(-9), "t", &[])));
    let real = fs::read_to_string(lab.root.join("bin/git")).unwrap();
    script(&lab.root.join("bin/git"), &format!("case \"$*\" in */hang-*) exec {} 60 ;; esac\n{real}", which("sleep")));
    mini.config(&json!({ "repos": names, "hosts": ["nHOST"] }));
    mini.start();
    let began = std::time::Instant::now();
    let doc: Value = serde_json::from_str(&mini.get("/machine", HOST_IP).body).unwrap();
    // The host waits for 10 s.
    assert!(began.elapsed().as_secs() < 9, "{:?}", began.elapsed());
    assert_eq!((doc["repos"].as_array().unwrap().len(), &doc["repos"][0]["folder"]), (1, &json!("good")));
    assert_eq!(doc["problems"].as_array().unwrap().len(), 3, "{doc}");
}

/// Three branches on GitHub: one with a loop on it, one that shares main's commit.
fn on_github(lab: &Lab) {
    lab.github("repos/me/alpha", &json!({ "default_branch": "main" }));
    lab.github("repos/me/alpha/branches?per_page=100&page=1", &json!([
        { "name": "claude/loop", "commit": { "sha": "aa11" } },
        { "name": "main", "commit": { "sha": "bb22" } },
        { "name": "no-tracker", "commit": { "sha": "cc33" } },
        { "name": "same", "commit": { "sha": "bb22" } },
    ]));
    let file = |sha: &str| format!("repos/me/alpha/contents/.github/roadmap/roadmap.json?ref={sha}");
    lab.github(&file("aa11"), &tracker(&at(-5), "from-the-cloud", &[("cloud", &at(-5), "building")]));
    lab.github(&file("bb22"), &tracker(&at(-9_000), "main", &[]));
}

#[test]
fn a_cloud_session_is_seen_through_github() {
    let lab = Lab::new("github");
    on_github(&lab);
    let mut host = lab.machine("mini");
    host.config(&json!({ "github": ["Me/Alpha", "me/gone"], "readers": { "alice@example.com": [ALPHA, "github.com/me/gone"] } }));
    let gh = |host: &Machine| heard(host, "GitHub");

    // The token is needed, and must not be readable by others.
    host.start();
    wait_for("the missing token", || gh(&host)["problem"].as_str().unwrap_or_default().contains("no github-token"));
    let token = host.home.join(".chief-view/github-token");
    fs::write(&token, "token_abc\n").unwrap();
    host.config(&json!({ "github": ["me/alpha", "me/gone"], "readers": { "alice@example.com": [ALPHA, "github.com/me/gone"] } }));
    fs::set_permissions(&token, std::os::unix::fs::PermissionsExt::from_mode(0o644)).unwrap();
    host.start();
    wait_for("the open token", || gh(&host)["problem"].as_str().unwrap_or_default().contains("chmod 600"));
    assert_eq!(lab.read("github.log"), "", "nothing is asked with it");
    fs::set_permissions(&token, std::os::unix::fs::PermissionsExt::from_mode(0o600)).unwrap();
    host.start();
    wait_for("GitHub to be read", || gh(&host)["live"] == true);

    let view = host.view();
    let alpha = &view["repos"][0];
    assert_eq!(alpha["tracker"]["title"], "from-the-cloud");
    assert_eq!(alpha["source"], json!({ "machine": "GitHub", "branches": ["claude/loop"], "workingTree": false }));
    assert_eq!((&alpha["loops"][0]["stage"], &alpha["defaultBranch"], &alpha["defaultDiffers"]), (&json!("building"), &json!("main"), &json!(true)));
    assert_eq!(view["repos"][1]["notes"], json!(["GitHub: it shows no such repo to this token"]));
    assert_eq!(lab.read("github.log").matches("ref=bb22").count(), 1, "one commit is read once");
    let started = lab.read("started.log");
    assert!(started.contains("api.github.com") && !started.contains("token_abc"), "the token is on no command line");
    assert!(!view.to_string().contains("token_abc") && !fs::read_to_string(host.home.with_extension("log")).unwrap().contains("token_abc"));

    // One that is off the list is not kept.
    host.config(&json!({ "github": [], "readers": { "alice@example.com": [ALPHA] } }));
    let kept = host.home.join(".chief-view/github.json");
    assert!(kept.is_file());
    host.start();
    wait_for("the copy to go", || !kept.exists());
    host.config(&json!({ "github": ["me/alpha", "me/gone"], "readers": { "alice@example.com": [ALPHA, "github.com/me/gone"] } }));
    host.start();
    wait_for("it to be read again", || kept.exists());

    // GitHub goes away: what was read stays, across a restart.
    fs::remove_dir_all(lab.root.join("github")).unwrap();
    host.start();
    wait_for("GitHub to be missed", || gh(&host)["live"] == false && gh(&host)["problem"] != Value::Null);
    assert_eq!(host.view()["repos"][0]["tracker"]["title"], "from-the-cloud");
}

#[test]
fn an_open_page_is_told_of_news() {
    use std::io::{BufRead, BufReader, Write};
    let lab = Lab::new("events");
    let mut mini = lab.machine("mini");
    let alpha = mini.home.join("alpha");
    repo(&alpha, Some("git@github.com:me/alpha"), &tracker(&at(-9), "a", &[]));
    let config = |readers: Value| json!({ "repos": [&alpha], "readers": readers });
    mini.config(&config(json!({ "alice@example.com": [ALPHA] })));
    mini.start();
    let mut stream = std::net::TcpStream::connect(("127.0.0.1", mini.port)).unwrap();
    stream.set_read_timeout(Some(std::time::Duration::from_secs(20))).unwrap();
    write!(stream, "GET /view/events HTTP/1.1\r\nHost: localhost\r\nX-Forwarded-For: {ALICE_IP}\r\n\r\n").unwrap();
    let mut lines = BufReader::new(stream).lines().map_while(Result::ok);
    assert!(lines.any(|l| l == "event: changed"), "once at the start");
    write_tracker(&alpha, &tracker(&at(0), "news", &[]));
    assert!(lines.any(|l| l == "event: changed"), "again when it changes");
    mini.config(&config(json!({})));
    assert!(!lines.any(|l| l == "event: changed"), "someone taken off the list hears nothing more");
}
