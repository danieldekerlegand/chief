//! Rounds of questions to GitHub, one after the other, against a folder of answers.
//! One test, because it sets PATH for the whole process.

mod common;

use std::fs;

use chief_view::github::Github;
use chief_view::join::Source;
use common::{at, tracker, Lab};
use serde_json::json;

const FILE: &str = "contents/.github/roadmap/roadmap.json?ref=";

/// The branches of each copy and its title, and the note about the repo.
fn told(source: &Source) -> (Vec<(String, String)>, String) {
    let repo = &source.document.as_ref().unwrap().repos[0];
    let copies = repo.copies.iter().map(|c| (c.branches.join(" "), c.tracker["title"].as_str().unwrap().to_string())).collect();
    (copies, source.notes.get("github.com/me/alpha").cloned().unwrap_or_default())
}

#[test]
fn what_github_does_not_answer_hides_only_itself() {
    let lab = Lab::new("rounds");
    std::env::set_var("PATH", lab.root.join("bin"));
    let dir = lab.root.join("dir");
    fs::create_dir(&dir).unwrap();
    fs::write(dir.join("github-token"), "token_abc").unwrap();
    fs::set_permissions(dir.join("github-token"), std::os::unix::fs::PermissionsExt::from_mode(0o600)).unwrap();
    let repos = ["me/alpha".to_string()];
    let branches = |all: &[(&str, &str)]| {
        let all: Vec<_> = all.iter().map(|(name, sha)| json!({ "name": name, "commit": { "sha": sha } })).collect();
        lab.github("repos/me/alpha/branches?per_page=100&page=1", &json!(all));
    };
    let file = |sha: &str| format!("repos/me/alpha/{FILE}{sha}");
    let pair = |a: &str, b: &str| (a.to_string(), b.to_string());
    lab.github("repos/me/alpha", &json!({ "default_branch": "main" }));
    branches(&[("main", "aa"), ("side", "bb")]);
    // More copies than are shown: the newest are, and an older one is once there is room.
    let many: Vec<_> = (0..25).map(|n| (format!("m{n:02}"), format!("c{n:02}"))).collect();
    let mut shas: Vec<(&str, &str)> = many.iter().map(|(b, s)| (&**b, &**s)).collect();
    shas.push(("main", "aa"));
    branches(&shas);
    lab.github(&file("aa"), &tracker(&at(-60), "on main", &[]));
    for n in 0..25 {
        lab.github(&file(&format!("c{n:02}")), &tracker(&at(-1000 - n), &format!("{n}"), &[]));
    }
    let left_out = |s: &Source| s.document.as_ref().unwrap().repos[0].left_out;
    let mut github = Github::default();
    let mut all = github.round(&dir, &repos, Source::default());
    assert_eq!((told(&all).0.len(), left_out(&all)), (21, 5));
    let asked = lab.read("github.log").lines().count();
    all = github.round(&dir, &repos, all);
    assert_eq!((told(&all).0.len(), left_out(&all)), (21, 5));
    assert_eq!(lab.read("github.log").lines().count(), asked + 2, "none of them is asked for again");
    branches(&shas[3..]);
    all = github.round(&dir, &repos, all);
    all = github.round(&dir, &repos, all);
    assert_eq!((told(&all).0.len(), left_out(&all)), (21, 2));
    assert!(told(&all).0.contains(&pair("m22", "22")), "{:?}", told(&all));
    fs::remove_file(lab.root.join("github.asked")).unwrap();
    branches(&[("main", "aa"), ("side", "bb")]);
    lab.github_whole(&file("bb"), "HTTP/2 502 \r\n\r\n");

    // One branch fails at first: the other is shown.
    let mut github = Github::default();
    let first = github.round(&dir, &repos, Source::default());
    assert!(first.live);
    assert_eq!(told(&first), (vec![pair("main", "on main")], "not read on GitHub just now: 1 of its branches".into()));

    // It is asked for again, and what has not changed is not sent again.
    fs::remove_file(lab.root.join("github/repos_me_alpha_contents_.github_roadmap_roadmap.json_ref_bb.whole")).unwrap();
    lab.github(&file("bb"), &tracker(&at(-30), "on side", &[]));
    assert!(!lab.read("github.asked").contains("If-None-Match"));
    let mut github = Github::default();
    let second = github.round(&dir, &repos, first);
    assert_eq!(told(&second), (vec![pair("main", "on main"), pair("side", "on side")], String::new()));
    let asked = lab.read("github.log").lines().count();
    let third = github.round(&dir, &repos, second);
    assert_eq!(lab.read("github.log").lines().count(), asked + 2, "the repo and its branches, and no file");
    assert_eq!(lab.read("github.asked").matches("If-None-Match").count(), 2);
    assert_eq!(told(&third).0.len(), 2);

    // A branch that moved and cannot be read keeps what was last read of it.
    branches(&[("main", "aa"), ("side", "cc")]);
    lab.github_whole(&file("cc"), "HTTP/2 502 \r\n\r\n");
    let mut github = Github::default();
    let moved = github.round(&dir, &repos, third);
    assert_eq!(told(&moved), (vec![pair("main", "on main"), pair("side", "on side")], "not read on GitHub just now: 1 of its branches".into()));

    // Told to wait, in either way, it asks nothing more, and all stays.
    let mut before = moved;
    for limit in ["HTTP/2 429 \r\nretry-after: 120\r\n\r\n", "HTTP/2 403 \r\n\r\n{\"message\":\"You have exceeded a secondary rate limit\"}"] {
        lab.github_whole("repos/me/alpha", limit);
        let mut github = Github::default();
        let limited = github.round(&dir, &repos, before);
        assert!(told(&limited).1.contains("too many requests"), "{limit}");
        let asked = lab.read("github.log").lines().count();
        let waiting = github.round(&dir, &repos, limited);
        assert_eq!(lab.read("github.log").lines().count(), asked, "it waits: {limit}");
        assert!(waiting.problem.as_ref().unwrap().contains("asked to wait"));
        assert_eq!(told(&waiting).0.len(), 2);
        before = waiting;
    }
    // The rest of the repos wait too, and an hour at most whatever GitHub says.
    let both = [repos[0].clone(), "me/beta".to_string()];
    lab.github_whole("repos/me/alpha", "HTTP/2 429 \r\nretry-after: 999999\r\n\r\n");
    let asked = lab.read("github.log").lines().count();
    let mut github = Github::default();
    let limited = github.round(&dir, &both, before.clone());
    assert_eq!(lab.read("github.log").lines().count(), asked + 1, "nothing after the one that was refused");
    assert!(limited.notes["github.com/me/beta"].contains("too many requests"));
    let minutes = github.round(&dir, &both, limited).problem.unwrap();
    assert!(["GitHub asked to wait 60 min", "GitHub asked to wait 61 min"].contains(&&*minutes), "{minutes}");

    // A token runs out one day, and then that is what is wrong, for all repos at once.
    fs::write(dir.join("github-token"), "token_old").unwrap();
    let refused = Github::default().round(&dir, &both, before.clone());
    assert_eq!((refused.problem.as_deref(), told(&refused).0.len()), (Some("it refused the token"), 2));
    fs::write(dir.join("github-token"), "token_abc").unwrap();
    lab.github_whole("repos/me/alpha", "HTTP/2 301 \r\nlocation: https://api.github.com/repositories/1\r\n\r\n");
    let renamed = Github::default().round(&dir, &repos, before);
    assert!(told(&renamed).1.contains("renamed or moved"), "{:?}", told(&renamed));
    assert_eq!(told(&renamed).0.len(), 2);
}
