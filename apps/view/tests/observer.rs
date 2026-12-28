//! What of chief's own snapshot reaches the view, and what stays on the machine.

mod common;

use std::fs;
use std::path::Path;

use common::{at, git, repo, tracker, wait_for, Lab, Machine, ALICE_IP, HOST_IP};
use serde_json::{json, Value};

const ALPHA: &str = "github.com/me/alpha";
const SECRET: &str = "SECRET-7f3a";

/// `like` with a secret beside every field and in every list, at every level.
///
/// In the two lists of records the bare one is a record that cannot be read.
fn salted(like: Value) -> Value {
    match like {
        Value::Object(mut o) => {
            o.values_mut().for_each(|v| *v = salted(v.take()));
            for key in ["extra", "source", "prompt"] {
                o.entry(key).or_insert_with(|| json!(SECRET));
            }
            o.insert("nested".into(), json!({ "id": SECRET, "title": [SECRET] }));
            Value::Object(o)
        }
        Value::Array(mut a) => {
            a.iter_mut().for_each(|v| *v = salted(v.take()));
            a.push(json!([SECRET]));
            Value::Array(a)
        }
        plain => plain,
    }
}

fn observation(kind: &str, id: &str, path: Value, more: Value) -> Value {
    let mut o = json!({ "schema": "chief.observation/1", "kind": kind, "id": id, "projectPath": path, "worktreePath": null, "attributes": {} });
    o.as_object_mut().unwrap().extend(more.as_object().unwrap().clone());
    o
}

fn session(id: &str, path: Value) -> Value {
    observation("native-session", id, path, json!({ "provider": "claude-code", "status": "active", "title": id, "startedAt": at(-600), "endedAt": null, "updatedAt": SECRET }))
}

fn run(id: &str, path: &Path) -> Value {
    let attributes = json!({ "pid": 4_242_424, "processAlive": true, "lastEvent": "tasklist.started", "model": "m", "tasklists": ["10-a", "11-b"], "eventsPath": SECRET, "title": SECRET });
    observation("legacy-run", &format!("chief:{id}"), json!(path), json!({ "status": "active", "startedAt": at(-600), "updatedAt": at(-5), "attributes": attributes }))
}

fn event(run: &str, n: usize, name: &str, status: &str) -> Value {
    let attributes = json!({ "runId": run, "event": name, "tasklist": "10-a", "story": "US-1", "refusal": "exhausted", "detail": SECRET, "usage": { "x": SECRET } });
    observation("activity-event", &format!("chief-event:{run}:{n}"), Value::Null, json!({ "status": status, "title": SECRET, "updatedAt": at(-600 + n as i64), "attributes": attributes }))
}

fn loop_run(project: &str, id: &str, observed: &str, title: &str) -> Value {
    json!({
        "schemaVersion": "chief.loop-run/v1", "id": id, "project": project, "title": title, "status": "active",
        "observedAt": observed, "startedAt": at(-900), "startedAtPrecision": "minute", "definitionId": SECRET,
        "runtime": { "activeSeconds": 5, "activeApproximate": true, "pausedSecondsKnown": false, "pauseReasons": ["limit"], "summary": "s" },
        "lanes": [{
            "id": "l1", "title": "Lane", "status": "active", "estimate": "1 d", "dependsOn": [{ "laneId": "l0", "stageId": "s0" }], "summary": "s",
            "progress": { "metric": "passed", "completed": 1, "total": 2, "percent": 50, "passed": 1, "capped": 0 },
            "stages": [{
                "id": "s1", "title": "Stage", "status": "running", "estimate": "1 h", "dependsOn": [], "roundSummary": { "observed": 1, "void": 0, "current": 1, "cap": 5 },
                "result": { "summary": "fine" },
                "rounds": [{ "id": "r1", "number": 1, "status": "running", "phase": "build", "startedAt": at(-60), "completedAt": at(-6), "summary": "s" }],
            }],
        }],
        "findings": [{ "id": "f1", "kind": "defect", "severity": "major", "status": "open", "title": "F", "summary": "s", "links": { "laneId": "l1", "stageId": "s1", "roundId": "r1" } }],
        "operatorDecisions": [{ "id": "d1", "status": "pending", "title": "D", "question": "Q?", "requestedAt": at(-60), "resolvedAt": at(-6), "links": { "laneId": "l1" } }],
    })
}

/// Written the way chief does: beside the file, then renamed.
fn write(machine: &Machine, generated: &str, observations: &[Value], loop_runs: &[Value]) {
    let snapshot = json!({
        "schemaVersion": "chief.portfolio/v1", "generatedAt": generated, "workspace": { "root": SECRET },
        "observations": observations, "loopRuns": loop_runs,
        "projects": [{ "id": "alpha", "title": SECRET }], "ideas": [SECRET], "nativeSessions": [{ "id": SECRET }],
        "events": [{ "id": SECRET }], "runs": [{ "id": SECRET }], "roadmap": [{ "title": SECRET }], "competitors": [SECRET],
    });
    write_raw(machine, salted(snapshot).to_string().replace("\"NOT-A-NUMBER\"", "NaN").as_bytes());
}

fn write_raw(machine: &Machine, bytes: &[u8]) {
    let path = machine.snapshot();
    fs::create_dir_all(path.parent().unwrap()).unwrap();
    fs::write(path.with_extension("tmp"), bytes).unwrap();
    fs::rename(path.with_extension("tmp"), path).unwrap();
}

fn mini(lab: &Lab) -> Machine {
    let mini = lab.machine("mini");
    repo(&mini.home.join("alpha"), Some("git@github.com:me/alpha"), &tracker(&at(-9), "alpha", &[]));
    mini.config(&json!({ "repos": [mini.home.join("alpha")], "hosts": ["nHOST"], "readers": { "alice@example.com": [ALPHA] } }));
    mini
}

/// This machine's document, read afresh.
fn document(machine: &mut Machine) -> Value {
    machine.start();
    serde_json::from_str(&machine.get("/machine", HOST_IP).body).unwrap()
}

fn ids(records: &Value) -> Vec<&str> {
    records.as_array().unwrap().iter().map(|r| r["id"].as_str().unwrap()).collect()
}

#[test]
fn the_named_fields_of_a_listed_repo_leave_and_nothing_else() {
    let lab = Lab::new("fields");
    let mut mini = mini(&lab);
    let alpha = mini.home.join("alpha");
    let (worktree, other) = (mini.home.join("wt/alpha-1"), mini.home.join("other"));
    fs::create_dir_all(alpha.join("src")).unwrap();
    let manifest = loop_run("alpha", "loop:1", &at(-5), "L");
    let mut by_path = session("claude:/a/path", json!(alpha));
    by_path["title"] = json!("a title is text, and is carried as written");
    write(&mini, &at(-1), &[
        observation("repository", "git-repo:alpha", json!(alpha), json!({})),
        observation("worktree", "git-worktree:1", json!(alpha), json!({ "worktreePath": worktree })),
        observation("repository", "git-repo:nested", json!(alpha.join("vendor/x")), json!({})),
        observation("worktree", "git-worktree:2", json!(other), json!({ "worktreePath": alpha.join(".wt/other") })),
        session("claude:in", json!(alpha)),
        session("claude:below", json!(alpha.join("src"))),
        session("claude:worktree", json!(worktree.join("src"))),
        by_path,
        session("claude:other", json!(other)),
        session("claude:alphabet", json!(mini.home.join("alphabet"))),
        session("claude:nested", json!(alpha.join("vendor/x/src"))),
        session("claude:others-worktree", json!(alpha.join(".wt/other"))),
        session("claude:dots", json!(alpha.join("../other"))),
        session("codex:nowhere", Value::Null),
        run("r1", &worktree),
        run("r2", &other),
        event("r1", 1, "story.done", "complete"),
        event("r2", 1, "story.done", "complete"),
        event("r3", 1, "run.finished", "complete"),
        observation("something-new", "x", json!(alpha), json!({ "title": SECRET })),
    ], &[manifest.clone(), loop_run("other", "loop:2", &at(-5), "O")]);
    let doc = document(&mut mini);
    let shown = &doc["repos"][0];

    assert_eq!(ids(&shown["sessions"])[..3], ["claude:in", "claude:below", "claude:worktree"]);
    assert_eq!(shown["sessions"].as_array().unwrap().len(), 4);
    let mut first = shown["sessions"][0].clone();
    assert!(first.as_object_mut().unwrap().remove("startedAt").is_some());
    assert_eq!(first, json!({ "id": "claude:in", "provider": "claude-code", "status": "active", "title": "claude:in" }));
    let keys = |v: &Value| v.as_object().unwrap().keys().cloned().collect::<Vec<_>>().join(" ");
    assert_eq!(ids(&shown["runs"]), ["chief:r1"]);
    assert_eq!(keys(&shown["runs"][0]), "id lastEvent model processAlive startedAt status tasklists updatedAt");
    assert_eq!(shown["runs"][0]["tasklists"], json!(["10-a", "11-b"]));
    assert_eq!(ids(&shown["events"]), ["chief-event:r1:1"]);
    assert_eq!(keys(&shown["events"][0]), "event id refusal runId status story tasklist updatedAt");
    // Every field of a loop run that the design names, whole.
    let mut wanted = manifest;
    for unnamed in ["schemaVersion", "project", "definitionId"] {
        wanted.as_object_mut().unwrap().remove(unnamed);
    }
    assert_eq!(shown["loopRuns"], json!([wanted]));
    assert_eq!(doc["observer"], json!({ "problem": null, "leftOut": { "sessions": 6, "runs": 1, "events": 2, "loopRuns": 1, "unreadable": 2 } }));

    let sent = doc.to_string();
    assert!(!sent.contains(SECRET), "{sent}");
    assert!(!sent.contains(mini.home.to_str().unwrap()) && !sent.contains("/a/path"), "{sent}");
    let view = mini.get("/view", ALICE_IP).body;
    assert!(view.contains("claude:in") && !view.contains(SECRET), "{view}");
}

#[test]
fn a_finished_run_still_shows_its_end() {
    let lab = Lab::new("finished");
    let mut mini = mini(&lab);
    let alpha = mini.home.join("alpha");
    write(&mini, &at(-1), &[run("r1", &alpha), event("r1", 1, "run.started", "active")], &[]);
    assert_eq!(ids(&document(&mut mini)["repos"][0]["events"]).len(), 1);

    // The runner deletes a run's own file when it ends. A restart changes nothing.
    let ended = [event("r1", 1, "run.started", "active"), event("r1", 2, "run.finished", "complete")];
    write(&mini, &at(0), &ended, &[]);
    let doc = document(&mut mini);
    assert_eq!(doc["repos"][0]["runs"], json!([]));
    assert_eq!((&doc["repos"][0]["events"][1]["event"], &doc["repos"][0]["events"][1]["runId"]), (&json!("run.finished"), &json!("r1")));

    let memory = mini.home.join(".chief-view/runs.json");
    assert!(!fs::read_to_string(&memory).unwrap().contains("missing"), "its events still name it");

    // A snapshot that cannot be read makes it forget nothing, and one without the run not for a day.
    write_raw(&mini, b"{");
    let doc = document(&mut mini);
    assert!(doc["observer"]["problem"].is_string() && fs::read_to_string(&memory).unwrap().contains("r1"));
    write(&mini, &at(0), &[], &[]);
    document(&mut mini);
    assert!(fs::read_to_string(&memory).unwrap().contains("missing"), "it is on its way out");
    write(&mini, &at(0), &ended, &[]);
    let doc = document(&mut mini);
    assert_eq!((ids(&doc["repos"][0]["events"]).len(), &doc["observer"]["leftOut"]["events"]), (2, &json!(0)));
}

#[test]
fn a_run_is_remembered_though_nobody_asked_while_it_ran() {
    let lab = Lab::new("unasked");
    let mut mini = mini(&lab);
    let alpha = mini.home.join("alpha");
    write(&mini, &at(-1), &[run("r1", &alpha)], &[]);
    mini.start();
    let memory = mini.home.join(".chief-view/runs.json");
    wait_for("the run to be noted", || fs::read_to_string(&memory).is_ok_and(|m| m.contains("r1")));
    // Its repo is on a disk that is not there for a while, and the run goes on.
    fs::rename(&alpha, mini.home.join("away")).unwrap();
    assert_eq!(document(&mut mini)["repos"], json!([]));
    fs::rename(mini.home.join("away"), &alpha).unwrap();
    write(&mini, &at(0), &[event("r1", 2, "run.finished", "complete")], &[]);
    assert_eq!(document(&mut mini)["repos"][0]["events"][0]["event"], "run.finished");
}

#[test]
fn a_repo_that_is_not_listed_keeps_its_records_wherever_it_is() {
    let lab = Lab::new("borders");
    let mut mini = mini(&lab);
    let home = mini.home.clone();
    let alpha = home.join("alpha");
    let own = |p: &Path| observation("repository", &format!("git-repo:{}", p.display()), json!(p), json!({}));
    let tree = |p: &Path| observation("worktree", &format!("git-worktree:{}", p.display()), json!(alpha), json!({ "worktreePath": p }));

    // A worktree of alpha, and a folder that was one until another repo took its place.
    let (wt, reused) = (home.join("wt"), home.join("reused"));
    git(&alpha, &["worktree", "add", "-q", wt.to_str().unwrap(), "-b", "wt"]);
    git(&alpha, &["worktree", "add", "-q", reused.to_str().unwrap(), "-b", "reused"]);
    fs::remove_dir_all(&reused).unwrap();
    repo(&reused, None, &tracker(&at(-9), "reused", &[]));
    fs::create_dir_all(wt.join("src")).unwrap();
    // A repo inside alpha that chief has not seen: it looks only one folder deep.
    let nested = alpha.join("clients/acme");
    repo(&nested, None, &tracker(&at(-9), "acme", &[]));
    fs::create_dir_all(nested.join("src")).unwrap();
    // A bare copy of another repo.
    let bare = alpha.join("mirror.git");
    git(&nested, &["clone", "-q", "--bare", ".", bare.to_str().unwrap()]);
    // One that is on a disk that is away, through a link.
    std::os::unix::fs::symlink(home.join("unplugged"), alpha.join("away")).unwrap();
    // A link inside alpha to another repo.
    let other = home.join("other");
    repo(&other, None, &tracker(&at(-9), "other", &[]));
    std::os::unix::fs::symlink(&other, alpha.join("link")).unwrap();
    // A listed folder inside alpha that is there and cannot be read as a repo.
    let inner = alpha.join("vendor/x");
    fs::create_dir_all(inner.join("src")).unwrap();
    // A worktree of alpha that is listed by itself, and has records of its own.
    mini.config(&json!({ "repos": [alpha, inner, home.join("linked-alpha")], "hosts": ["nHOST"], "readers": { "alice@example.com": [ALPHA] } }));

    let sessions = [
        session("claude:wt", json!(wt.join("src"))),
        session("claude:reused", json!(reused)),
        session("claude:link", json!(alpha.join("link/src"))),
        session("claude:inner", json!(inner.join("src"))),
        session("claude:nested", json!(nested.join("src"))),
        session("claude:away", json!(alpha.join("away"))),
        session("claude:deleted", json!(alpha.join("deleted"))),
        session("claude:bare", json!(bare.join("refs"))),
        session("claude:dots", json!(format!("{}/src/../src", wt.display()))),
    ];
    let observations = [&[own(&alpha), tree(&wt), tree(&reused), own(&reused), own(&other)][..], &sessions[..]].concat();
    write(&mini, &at(-1), &observations, &[]);
    let doc = document(&mut mini);
    assert_eq!(ids(&doc["repos"][0]["sessions"]), ["claude:wt"], "{doc}");
    assert_eq!(doc["observer"]["leftOut"]["sessions"], 8);

    // The same listed through a link; and a worktree that is listed keeps its own.
    std::os::unix::fs::symlink(&alpha, home.join("by-link")).unwrap();
    git(&alpha, &["remote", "remove", "origin"]);
    mini.config(&json!({ "repos": [home.join("by-link"), wt], "hosts": ["nHOST"] }));
    write(&mini, &at(0), &[own(&alpha), tree(&wt), session("claude:alpha", json!(alpha)), session("claude:wt", json!(wt))], &[]);
    let doc = document(&mut mini);
    assert_eq!((ids(&doc["repos"][0]["sessions"]), ids(&doc["repos"][1]["sessions"])), (vec!["claude:alpha"], vec!["claude:wt"]), "{doc}");
}

/// chief finds a repo in each worktree too, and from each of them names every worktree.
#[test]
fn a_repos_worktrees_are_its_own_in_whatever_order_chief_names_them() {
    let lab = Lab::new("worktrees");
    let mut mini = mini(&lab);
    let home = mini.home.clone();
    let folders = ["a-fix", "alpha", "z-fix"].map(|n| home.join(n));
    for n in [0, 2] {
        git(&folders[1], &["worktree", "add", "-q", folders[n].to_str().unwrap(), "-b", &format!("b{n}")]);
    }
    let gone = home.join("gone");
    // chief names the one that is gone through one link, and its session through another.
    std::os::unix::fs::symlink(&home, home.join("link")).unwrap();
    let by_link = home.join("link/gone");
    let mut observations = Vec::new();
    for at in &folders {
        observations.push(observation("repository", &format!("git-repo:{}", at.display()), json!(at), json!({})));
        for tree in folders.iter().chain([&gone]) {
            observations.push(observation("worktree", &format!("git-worktree:{}", tree.display()), json!(at), json!({ "worktreePath": if *tree == gone { &by_link } else { tree } })));
        }
    }
    let names = ["claude:a", "claude:alpha", "claude:z", "claude:gone"];
    // The one that is gone is named through a link, as a Mac's temporary folder is.
    std::os::unix::fs::symlink(&home, home.join("by-link")).unwrap();
    let linked = home.join("by-link/gone");
    observations.extend(folders.iter().chain([&linked]).zip(names).map(|(at, name)| session(name, json!(at))));
    observations.extend([run("r1", &folders[0]), event("r1", 1, "run.started", "active")]);
    for _ in 0..2 {
        write(&mini, &at(-1), &observations, &[loop_run("alpha", "x", &at(-9), "x"), loop_run("a-fix", "y", &at(-9), "y")]);
        let doc = document(&mut mini);
        let shown = &doc["repos"][0];
        assert_eq!(doc["observer"]["leftOut"]["sessions"], 0, "{doc}");
        assert_eq!((ids(&shown["runs"]), ids(&shown["events"]), ids(&shown["loopRuns"])), (vec!["chief:r1"], vec!["chief-event:r1:1"], vec!["x", "y"]));
        observations.reverse();
    }
}

#[test]
fn a_running_service_reads_each_new_snapshot() {
    let lab = Lab::new("reread");
    let mut mini = mini(&lab);
    let alpha = json!(mini.home.join("alpha"));
    write(&mini, &at(-1), &[session("claude:one", alpha.clone())], &[]);
    mini.start();
    let shown = |mini: &Machine| mini.view()["repos"][0]["sessions"][0]["id"].clone();
    assert_eq!(shown(&mini), "claude:one");
    write(&mini, &at(0), &[session("claude:two", alpha)], &[]);
    wait_for("the new snapshot", || shown(&mini) == "claude:two");
}

/// Each repo has its own runs, and one taken off the list is gone at once.
#[test]
fn what_is_listed_decides_what_is_sent() {
    let lab = Lab::new("two-repos");
    let mut mini = mini(&lab);
    let (alpha, beta) = (mini.home.join("alpha"), mini.home.join("beta"));
    repo(&beta, Some("git@github.com:me/beta"), &tracker(&at(-9), "beta", &[]));
    let listing = |repos: Value| json!({ "repos": repos, "hosts": ["nHOST"] });
    mini.config(&listing(json!([alpha, beta])));
    write(&mini, &at(0), &[run("r1", &alpha), run("r2", &beta), event("r1", 1, "run.started", "active"), event("r2", 1, "run.started", "active")], &[]);
    let doc = document(&mut mini);
    for (n, id) in [(0, "r1"), (1, "r2")] {
        let repo = &doc["repos"][n];
        assert_eq!((ids(&repo["runs"]), ids(&repo["events"])), (vec![&*format!("chief:{id}")], vec![&*format!("chief-event:{id}:1")]));
    }
    mini.config(&listing(json!([beta])));
    let body = mini.get("/machine", HOST_IP).body;
    assert!(body.contains("me/beta") && !body.contains("alpha") && !body.contains("r1"), "{body}");
}

/// How a listed folder is spelled is not which repo it is.
#[test]
fn a_finished_run_outlives_a_new_spelling_of_its_folder() {
    let lab = Lab::new("spelling");
    let mut mini = mini(&lab);
    let (alpha, link) = (mini.home.join("alpha"), mini.home.join("by-link"));
    std::os::unix::fs::symlink(&alpha, &link).unwrap();
    let listing = |repos: Value| json!({ "repos": repos, "hosts": ["nHOST"] });
    let live = [run("r1", &alpha), event("r1", 1, "run.started", "active")];
    mini.config(&listing(json!([link])));
    write(&mini, &at(-1), &live, &[]);
    document(&mut mini);
    // While the run goes on its disk is away for a moment, and then it is not listed.
    let away = mini.home.join("away");
    fs::rename(&alpha, &away).unwrap();
    document(&mut mini);
    fs::rename(&away, &alpha).unwrap();
    repo(&mini.home.join("other"), None, &tracker(&at(-9), "other", &[]));
    mini.config(&listing(json!([mini.home.join("other")])));
    let doc = document(&mut mini);
    assert_eq!((&doc["repos"][0]["events"], &doc["observer"]["leftOut"]["events"]), (&json!([]), &json!(1)));
    mini.config(&listing(json!([alpha])));
    write(&mini, &at(0), &[event("r1", 2, "run.finished", "complete")], &[]);
    assert_eq!(ids(&document(&mut mini)["repos"][0]["events"]), ["chief-event:r1:2"]);
}

#[test]
fn a_loop_run_of_a_name_that_two_repos_have_is_nobodys() {
    let lab = Lab::new("names");
    let mut mini = mini(&lab);
    let runs = [loop_run("alpha", "x", &at(-9), "x")];
    let own = |p: &str| observation("repository", p, json!(mini.home.join(p)), json!({}));
    let (alpha, other) = (own("alpha"), own("elsewhere/alpha"));
    write(&mini, &at(-1), std::slice::from_ref(&alpha), &runs);
    assert_eq!(document(&mut mini)["repos"][0]["loopRuns"].as_array().unwrap().len(), 1);
    write(&mini, &at(0), &[alpha.clone(), other], &runs);
    let doc = document(&mut mini);
    assert_eq!((&doc["repos"][0]["loopRuns"], &doc["observer"]["leftOut"]["loopRuns"]), (&json!([]), &json!(1)));
    // chief found it, and git's records do not name it.
    let mut snapshot = json!({ "schemaVersion": "chief.portfolio/v1", "generatedAt": at(0), "observations": [alpha], "loopRuns": runs });
    snapshot["projects"] = json!([{ "id": "alpha", "path": mini.home.join("elsewhere/alpha") }]);
    write_raw(&mini, snapshot.to_string().as_bytes());
    let doc = document(&mut mini);
    assert_eq!((&doc["repos"][0]["loopRuns"], &doc["observer"]["leftOut"]["loopRuns"]), (&json!([]), &json!(1)));
}

#[test]
fn a_broken_character_hides_one_record_and_not_the_rest() {
    let lab = Lab::new("surrogate");
    let mut mini = mini(&lab);
    let alpha = json!(mini.home.join("alpha"));
    write(&mini, &at(-1), &[session("claude:good", alpha.clone()), session("claude:BROKEN", alpha)], &[]);
    let file = mini.snapshot();
    let text = fs::read_to_string(&file).unwrap().replace("claude:BROKEN", "\\ud83d");
    write_raw(&mini, text.as_bytes());
    let doc = document(&mut mini);
    assert_eq!(ids(&doc["repos"][0]["sessions"]), ["claude:good"], "{doc}");
    assert_eq!(doc["observer"]["leftOut"]["unreadable"], 3);
}

#[test]
fn a_number_that_python_writes_hides_nothing() {
    let lab = Lab::new("nan");
    let mut mini = mini(&lab);
    let mut one = session("claude:a", json!(mini.home.join("alpha")));
    one["attributes"]["cost"] = json!("NOT-A-NUMBER");
    write(&mini, &at(-1), &[one], &[]);
    assert_eq!(ids(&document(&mut mini)["repos"][0]["sessions"]), ["claude:a"]);
}

/// A worktree of a submodule is the submodule's, though git keeps it with the repo around.
#[test]
fn a_submodule_has_its_worktrees() {
    let lab = Lab::new("submodule");
    let mut mini = mini(&lab);
    let (alpha, part, tree) = (mini.home.join("alpha"), mini.home.join("alpha/part"), mini.home.join("part-fix"));
    repo(&mini.home.join("part"), None, &tracker(&at(-9), "part", &[]));
    git(&alpha, &["-c", "protocol.file.allow=always", "submodule", "add", "-q", mini.home.join("part").to_str().unwrap(), "part"]);
    git(&part, &["worktree", "add", "-q", tree.to_str().unwrap(), "-b", "fix"]);
    mini.config(&json!({ "repos": [part], "hosts": ["nHOST"] }));
    write(&mini, &at(-1), &[session("claude:in", json!(part)), session("claude:tree", json!(tree)), session("claude:around", json!(alpha))], &[]);
    let doc = document(&mut mini);
    assert_eq!((ids(&doc["repos"][0]["sessions"]), &doc["observer"]["leftOut"]["sessions"]), (vec!["claude:in", "claude:tree"], &json!(1)));
}

/// Two repos that both say a worktree which is gone was theirs, and a folder whose `.git`
/// points into a listed repo that knows nothing of it.
#[test]
fn a_claim_that_git_does_not_confirm_gives_nothing() {
    let lab = Lab::new("claims");
    let mut mini = mini(&lab);
    let (alpha, other, gone, fake) = (mini.home.join("alpha"), mini.home.join("other"), mini.home.join("gone"), mini.home.join("fake"));
    repo(&other, None, &tracker(&at(-9), "other", &[]));
    git(&alpha, &["worktree", "add", "-q", mini.home.join("real").to_str().unwrap(), "-b", "real"]);
    fs::create_dir(&fake).unwrap();
    fs::copy(mini.home.join("real/.git"), fake.join(".git")).unwrap();
    let tree = |of: &Path| observation("worktree", &format!("w:{}", of.display()), json!(of), json!({ "worktreePath": gone }));
    write(&mini, &at(-1), &[tree(&alpha), tree(&other), session("claude:gone", json!(gone)), session("claude:fake", json!(fake)), session("claude:real", json!(mini.home.join("real")))], &[]);
    let doc = document(&mut mini);
    assert_eq!((ids(&doc["repos"][0]["sessions"]), &doc["observer"]["leftOut"]["sessions"]), (vec!["claude:real"], &json!(2)));
}

/// As a network disk does when its other end sleeps.
#[cfg(target_os = "linux")]
#[test]
fn a_folder_that_hangs_hides_only_itself() {
    let lab = Lab::new("dead-disk");
    let mut mini = mini(&lab);
    let (code, lib) = (lab.root.join("hang.c"), lab.root.join("hang.so"));
    fs::write(&code, r#"
#define _GNU_SOURCE
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
static void hang(const char *p) {
  if (!p || !strstr(p, "/dead-disk/")) return;
  int f = open(getenv("HUNG"), O_CREAT | O_WRONLY | O_APPEND, 0600);
  write(f, p, strlen(p)); write(f, "\n", 1); close(f);
  for (;;) pause();
}
char *realpath(const char *p, char *to) { hang(p); return ((char *(*)(const char *, char *))dlsym(RTLD_NEXT, "realpath"))(p, to); }
int statx(int d, const char *p, int f, unsigned m, void *b) { hang(p); if (p && strstr(p, "/no-entry/.git")) { errno = EACCES; return -1; } return ((int (*)(int, const char *, int, unsigned, void *))dlsym(RTLD_NEXT, "statx"))(d, p, f, m, b); }
"#).unwrap();
    assert!(std::process::Command::new("cc").args(["-w", "-shared", "-fPIC", "-o"]).args([&lib, &code]).arg("-ldl").status().unwrap().success());
    mini.env.push(("LD_PRELOAD", lib.display().to_string()));
    mini.env.push(("HUNG", lab.root.join("hung").display().to_string()));
    let (alpha, dead) = (mini.home.join("alpha"), mini.home.join("dead-disk"));
    // On a disk that is well, a worktree of a repo on the one that hangs; and a folder in
    // alpha that does not say whether it is a repo.
    let far = mini.home.join("far");
    repo(&dead.join("main"), None, &tracker(&at(-9), "main", &[]));
    git(&dead.join("main"), &["worktree", "add", "-q", far.to_str().unwrap(), "-b", "far"]);
    fs::create_dir(far.join("src")).unwrap();
    fs::create_dir(alpha.join("no-entry")).unwrap();
    write(&mini, &at(-1), &[
        session("claude:far", json!(far.join("src"))), session("claude:no-entry", json!(alpha.join("no-entry"))),
        session("claude:in", json!(alpha)), session("claude:dead", json!(dead.join("x"))), session("claude:listed", json!(dead.join("beta/src"))),
        observation("worktree", "w", json!(alpha), json!({ "worktreePath": dead.join("tree") })), observation("repository", "r", json!(dead.join("y")), json!({})),
    ], &[]);
    mini.config(&json!({ "repos": [&alpha, dead.join("beta")], "hosts": ["nHOST"] }));
    mini.start();
    let ask = |mini: &Machine| {
        let began = std::time::Instant::now();
        let doc: Value = serde_json::from_str(&mini.get("/machine", HOST_IP).body).unwrap();
        // The host waits for 10 s.
        assert!(began.elapsed().as_millis() < 9_500, "{:?}", began.elapsed());
        doc
    };
    ask(&mini);
    // What hangs is known by now, so all that does not is shown.
    std::thread::sleep(std::time::Duration::from_secs(16));
    let doc = ask(&mini);
    assert_eq!((ids(&doc["repos"][0]["sessions"]), &doc["observer"]["problem"], &doc["observer"]["leftOut"]["sessions"]), (vec!["claude:in"], &Value::Null, &json!(4)), "{doc}");
    assert_eq!(doc["problems"], json!(["beta: it could not be read in 6 s"]));
    // Each is asked once. Asking again would leave one more waiting every round.
    let hung = lab.read("hung");
    let once: std::collections::BTreeSet<&str> = hung.lines().collect();
    assert_eq!(hung.lines().count(), once.len(), "{hung}");
}

#[test]
fn a_new_snapshot_with_nothing_new_is_a_304() {
    let lab = Lab::new("same");
    let mut mini = mini(&lab);
    let alpha = json!(mini.home.join("alpha"));
    let one = |generated: i64, looked: &str| {
        let mut s = session("claude:a", alpha.clone());
        s["startedAt"] = json!("2026-12-25T00:00:00Z");
        (s["updatedAt"], s["observedAt"]) = (json!(looked), json!(looked));
        (at(generated), [s])
    };
    let (generated, observations) = one(-600, "then");
    write(&mini, &generated, &observations, &[]);
    mini.start();
    let first = mini.get("/machine", HOST_IP);
    let etag = first.head.lines().find_map(|l| l.strip_prefix("etag: ")).unwrap().to_string();
    let age = |head: &str| head.lines().find_map(|l| l.strip_prefix("chief-snapshot-age: ")).map(|a| a.parse::<i64>().unwrap());
    assert!((600..620).contains(&age(&first.head).unwrap()), "{}", first.head);

    let (generated, observations) = one(0, "now");
    write(&mini, &generated, &observations, &[]);
    mini.start();
    let again = mini.send("GET", "/machine", HOST_IP, &format!("If-None-Match: {etag}\r\n"));
    assert_eq!(again.status, 304);
    assert!((0..20).contains(&age(&again.head).unwrap()), "how fresh it is travels beside it: {}", again.head);

    // Work in a repo that is not listed is not news either.
    let busy: Vec<Value> = observations.iter().cloned().chain((0..5).map(|n| event("r9", n, "story.done", "active"))).collect();
    write(&mini, &generated, &busy, &[]);
    mini.start();
    assert_eq!(mini.send("GET", "/machine", HOST_IP, &format!("If-None-Match: {etag}\r\n")).status, 304);
    // Nor does an open page load the whole view for it.
    let held = |mini: &Machine| mini.get("/view", ALICE_IP).head.lines().find_map(|l| l.strip_prefix("etag: ")).unwrap().to_string();
    let etag = held(&mini);
    let busier: Vec<Value> = busy.iter().cloned().chain([event("r9", 9, "story.done", "active")]).collect();
    write(&mini, &generated, &busier, &[]);
    mini.start();
    assert_eq!((held(&mini), &mini.view()["machines"][0]["observer"]["leftOut"]["events"]), (etag, &json!(6)));

    // One dated in the future was written by another clock, and says nothing.
    let (generated, observations) = one(86_400, "later");
    write(&mini, &generated, &observations, &[]);
    mini.start();
    assert_eq!(age(&mini.get("/machine", HOST_IP).head), None);
    assert_eq!(mini.view()["machines"][0]["observer"]["current"], false);

    // That it broke is news, and that it is whole again, though it shows nothing.
    write(&mini, &at(0), &[], &[]);
    mini.start();
    let mut held = mini.get("/machine", HOST_IP).head.lines().find_map(|l| l.strip_prefix("etag: ")).unwrap().to_string();
    for whole in [false, true] {
        if whole { write(&mini, &at(0), &[], &[]) } else { write_raw(&mini, b"{") }
        mini.start();
        let now = mini.send("GET", "/machine", HOST_IP, &format!("If-None-Match: {held}\r\n"));
        assert_eq!(now.status, 200, "{}", now.head);
        held = now.head.lines().find_map(|l| l.strip_prefix("etag: ")).unwrap().to_string();
    }
}

#[test]
fn a_snapshot_that_cannot_be_used_is_named_and_hides_nothing_else() {
    let lab = Lab::new("unusable");
    let mut mini = mini(&lab);
    let file = mini.snapshot();
    let good = |s: &str| format!(r#"{{"schemaVersion":"chief.portfolio/{s}"#);
    for (bytes, says) in [
        (None, "is not running"),
        (Some(String::new()), "half written"),
        (Some(good(r#"v1","observations":[{"kind":"#)), "half written"),
        (Some(good(r#"v1","observations":7}"#)), "half written"),
        (Some(good(r#"v2","observations":7}"#)), "not supported"),
        (Some("[]".into()), "half written"),
    ] {
        if let Some(bytes) = &bytes {
            write_raw(&mini, bytes.as_bytes());
        }
        let doc = document(&mut mini);
        assert!(doc["observer"]["problem"].as_str().unwrap_or_default().contains(says), "{bytes:?}: {doc}");
        let view = mini.view();
        assert_eq!(view["repos"][0]["tracker"]["title"], "alpha", "{bytes:?}");
        assert!(view["machines"][0]["observer"]["problem"].is_string() && view["machines"][0]["observer"]["current"] == false);
    }
    // A pipe would never end, and a folder is no file.
    fs::remove_file(&file).unwrap();
    assert!(std::process::Command::new("mkfifo").arg(&file).status().unwrap().success());
    assert!(document(&mut mini)["observer"]["problem"].as_str().unwrap().contains("not a file"));
    // One too long to hold, which is not read to find that out.
    fs::remove_file(&file).unwrap();
    fs::File::create(&file).unwrap().set_len((256 << 20) + 1).unwrap();
    assert!(document(&mut mini)["observer"]["problem"].as_str().unwrap().contains("longer than 256 MB"));
    // Records of a shape nobody expects are not records.
    fs::remove_file(&file).unwrap();
    let odd = json!({ "schemaVersion": "chief.portfolio/v1", "observations": [7, null, "x", { "kind": 7 }, { "kind": "legacy-run" }, { "kind": "activity-event", "attributes": 7 }], "loopRuns": [7, {}] });
    write_raw(&mini, odd.to_string().as_bytes());
    assert_eq!(document(&mut mini)["observer"], json!({ "problem": null, "leftOut": { "sessions": 0, "runs": 1, "events": 1, "loopRuns": 1, "unreadable": 4 } }));
}

#[test]
fn two_machines_are_joined_and_only_a_fresh_snapshot_is_current() {
    let lab = Lab::new("joined");
    let (mut laptop, mut host) = (lab.machine("laptop"), lab.machine("mini"));
    for m in [&laptop, &host] {
        repo(&m.home.join("alpha"), Some("git@github.com:me/alpha"), &tracker(&at(-9), "alpha", &[]));
    }
    laptop.config(&json!({ "repos": [laptop.home.join("alpha")], "hosts": ["nHOST"] }));
    host.config(&json!({
        "repos": [host.home.join("alpha")], "readers": { "alice@example.com": [ALPHA], "bob@example.com": [] },
        "machines": [{ "name": "laptop", "url": "https://laptop.test:8443" }],
    }));
    let s = |m: &Machine, id: &str| session(id, json!(m.home.join("alpha")));
    write(&laptop, &at(0), &[s(&laptop, "claude:laptop")], &[loop_run("alpha", "x", &at(-9), "newest"), loop_run("alpha", "y", &at(90_000), "wrong clock")]);
    write(&host, &at(-300), &[s(&host, "claude:host")], &[loop_run("alpha", "x", &at(-99), "older"), loop_run("alpha", "y", &at(-99), "honest")]);
    laptop.start();
    host.start();
    let observer = |view: &Value, name: &str| view["machines"].as_array().unwrap().iter().find(|m| m["name"] == name).unwrap()["observer"].clone();
    wait_for("the laptop", || observer(&host.view(), "laptop")["current"] == true);

    let view = host.view();
    let alpha = &view["repos"][0];
    let from = |records: &Value, field: &str| -> Vec<(String, String)> {
        let text = |r: &Value, f: &str| r[f].as_str().unwrap().to_string();
        records.as_array().unwrap().iter().map(|r| (text(r, field), text(r, "machine"))).collect()
    };
    let pairs = |p: &[(&str, &str)]| p.iter().map(|(a, b)| (a.to_string(), b.to_string())).collect::<Vec<_>>();
    assert_eq!(from(&alpha["sessions"], "id"), pairs(&[("claude:host", "mini"), ("claude:laptop", "laptop")]));
    assert_eq!(from(&alpha["loopRuns"], "title"), pairs(&[("newest", "laptop"), ("honest", "mini")]));
    // The host's own snapshot is five minutes old: what it says is active may not be.
    let old = observer(&view, "mini");
    assert_eq!(old["current"], false);
    assert!((290..330).contains(&(chief_view::clock::now() - old["writtenAt"].as_i64().unwrap())), "{old}");
    assert_eq!(observer(&view, "laptop")["writtenAt"], Value::Null);

    // A machine where nothing happens answers 304, and is as fresh as it says.
    let current = |host: &Machine| observer(&host.view(), "laptop")["current"] == true;
    let same = [s(&laptop, "claude:laptop")].map(|mut s| { s["startedAt"] = json!("2026-12-25T00:00:00Z"); s });
    for (age, fresh) in [(-150, false), (0, true)] {
        write(&laptop, &at(age), &same, &[]);
        laptop.start();
        host.start();
        wait_for("how fresh the laptop is", || current(&host) == fresh);
    }

    // The laptop goes to sleep: its sessions stay, and are not called current.
    laptop.stop();
    host.stop();
    host.start();
    wait_for("the laptop to be missed", || !host.view()["machines"][1]["problem"].is_null());
    let view = host.view();
    assert_eq!(observer(&view, "laptop")["current"], false);
    assert_eq!(view["repos"][0]["sessions"].as_array().unwrap().len(), 2);
}

#[test]
fn a_long_history_gives_way_oldest_first() {
    let lab = Lab::new("long");
    let mut mini = mini(&lab);
    let alpha = mini.home.join("alpha");
    let mut observations = vec![run("r1", &alpha), session("claude:a", json!(alpha))];
    for n in 0..9_000 {
        // Its end, by a clock that is behind.
        let mut e = event("r1", n, if n == 3 { "run.finished" } else { "story.progress" }, "active");
        (e["updatedAt"], e["attributes"]["story"]) = (json!(at(n as i64 - 90_000)), json!("s".repeat(500)));
        observations.push(e);
    }
    write(&mini, &at(0), &observations, &[]);
    mini.start();
    let body = mini.get("/machine", HOST_IP).body;
    let doc: Value = serde_json::from_str(&body).unwrap();
    let shown = &doc["repos"][0];
    let events = ids(&shown["events"]);
    assert_eq!((events.len(), &shown["recordsLeftOut"], events[0]), (500, &json!(8_500), "chief-event:r1:3"));
    assert_eq!((events.last(), shown["sessions"].as_array().unwrap().len(), shown["copies"].as_array().unwrap().len()), (Some(&"chief-event:r1:8999"), 1, 1));
}
