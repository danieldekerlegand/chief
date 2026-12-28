//! The document a machine publishes about itself, `chief.machine/v1`.

use std::collections::{BTreeSet, HashSet};
use std::path::{Path, PathBuf};
use std::sync::{mpsc, Arc, Mutex, TryLockError};
use std::thread;
use std::time::{Duration, Instant};

use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};

use crate::config::Config;
use crate::snapshot::{self, Listed, Observer, Reader, Runs};
use crate::{clock, pick, trackers};

pub const VERSION: &str = "chief.machine/v1";
/// How many seconds ago chief wrote its snapshot, by the clock of the machine it is on.
pub const AGE_HEADER: &str = "chief-snapshot-age";
/// The host refuses a longer one.
pub const MAX_BYTES: usize = 4 << 20;
/// How long reading all of its repos may take.
const READING: Duration = Duration::from_secs(6);
/// How long all of it may take. The host gives up after 10 s.
const ANSWERING: Duration = Duration::from_millis(8500);
/// Repos taken from one document.
const REPOS: usize = 200;
/// The most that a machine sends, and that its host reads. The weight is the memory that
/// reading it takes: small values take far more of that than they take to send.
const LIMIT: Size = Size { bytes: MAX_BYTES, weight: 48 << 20 };

#[derive(Clone, Debug, Default, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct Document {
    pub schema_version: String,
    /// The `chief-view` that wrote it.
    pub program: String,
    pub repos: Vec<Repo>,
    /// What this machine could not show, in words.
    pub problems: Vec<String>,
    /// chief's observer here. `None` for GitHub, which has none.
    pub observer: Option<Observer>,
    /// When chief last wrote its snapshot. It does so every 30 seconds whether or not
    /// anything happened, so it is sent beside the document and not in it.
    #[serde(skip)]
    pub snapshot_at: Option<i64>,
}

#[derive(Clone, Debug, Default, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase", default)]
pub struct Repo {
    /// `host/owner/name`, the same on every machine. `None` for a repo with no origin.
    pub origin: Option<String>,
    pub folder: String,
    pub default_branch: Option<String>,
    pub copies: Vec<Copy>,
    /// How many branch copies were not sent.
    pub left_out: usize,
    /// The branches whose tracker this build could not read.
    pub unreadable: Vec<String>,
    /// From chief's snapshot, each as `pick` allows it.
    pub sessions: Vec<Map<String, Value>>,
    pub runs: Vec<Map<String, Value>>,
    pub events: Vec<Map<String, Value>>,
    /// How many older ones of these, and of the loop runs, were not sent.
    pub records_left_out: usize,
    pub loop_runs: Vec<Map<String, Value>>,
}

/// One version of a repo's tracker, with every branch that holds it.
#[derive(Clone, Debug, Default, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase", default)]
pub struct Copy {
    pub branches: Vec<String>,
    /// One of them is the repo's default branch.
    pub default: bool,
    /// It is, or is also, the file as it stands in the folder, committed or not.
    pub working_tree: bool,
    pub committed_at: Option<i64>,
    pub tracker: Map<String, Value>,
}

/// What is remembered about chief's runs, and the last snapshot read. Shared, because a
/// reading that hangs is left behind with it.
pub type Observed = Arc<Mutex<(Runs, Reader)>>;

/// What this machine shows. The runs are remembered in `dir`.
pub fn collect(config: &Config, observed: &Observed, dir: Option<&Path>) -> Document {
    let until = Instant::now() + ANSWERING;
    let mut doc = Document {
        schema_version: VERSION.into(),
        program: crate::VERSION.into(),
        ..Document::default()
    };
    let mut listed = Vec::new();
    let mut once = HashSet::new();
    let repos: Vec<PathBuf> = config.repos.iter().filter(|p| once.insert(*p)).cloned().collect();
    for (path, (folder, real, read)) in repos.iter().zip(read_all(&repos)) {
        listed.push(Listed { path: path.clone(), real, repo: None });
        match read {
            // Two of these under one name could not be told apart.
            Ok(repo) if repo.origin.is_none() && doc.repos.iter().any(|r| r.origin.is_none() && r.folder.to_lowercase() == folder.to_lowercase()) => {
                doc.problems.push(format!("two listed repos without an origin are called {folder}; only the first is shown"));
            }
            Ok(repo) => {
                listed.last_mut().expect("just added").repo = Some(doc.repos.len());
                doc.repos.push(repo);
            }
            Err(e) => doc.problems.push(format!("{folder}: {e}")),
        }
    }
    if !config.repos.is_empty() {
        let (mut repos, path) = (doc.repos.clone(), config.snapshot.clone().or_else(snapshot::default_path));
        let (observed, dir) = (Arc::clone(observed), dir.map(Path::to_path_buf));
        let (done, answer) = mpsc::channel();
        // On its own thread: a record can name a folder on any disk, also one that hangs.
        thread::spawn(move || {
            let mut held = match observed.try_lock() {
                Ok(held) => held,
                Err(TryLockError::Poisoned(e)) => e.into_inner(),
                // The one before this still hangs.
                Err(TryLockError::WouldBlock) => return,
            };
            let (runs, reader) = &mut *held;
            let (observer, at) = snapshot::add(reader.read(path.as_deref()), &listed, &mut repos, runs, clock::now());
            dir.iter().for_each(|dir| runs.save(dir));
            drop(held);
            let _ = done.send((observer, at, repos));
        });
        match answer.recv_timeout(until.saturating_duration_since(Instant::now())) {
            Ok((observer, at, repos)) => (doc.observer, doc.snapshot_at, doc.repos) = (Some(observer), at, repos),
            Err(_) => {
                let problem = "chief's records on this machine took too long to read, or name a folder on a disk that hangs".to_string();
                doc.observer = Some(Observer { problem: Some(problem), ..Observer::default() });
            }
        }
    }
    doc.repos.iter_mut().for_each(keep_events);
    fit(&mut doc, LIMIT);
    doc
}

/// A repo's folder's name, where it really is unless it hangs, and what it holds.
type Read = (String, Option<PathBuf>, Result<Repo, String>);

/// Read every repo at once, each on a thread that is not waited for longer than
/// [`READING`]: one on a disk that hangs must not keep the others from the host, which
/// gives up after 10 s. One that still hangs the next time is not asked again.
fn read_all(repos: &[PathBuf]) -> Vec<Read> {
    static STUCK: Mutex<BTreeSet<PathBuf>> = Mutex::new(BTreeSet::new());
    let stuck = || STUCK.lock().unwrap_or_else(|e| e.into_inner());
    let (done, read) = mpsc::channel();
    let mut answers = Vec::new();
    for (n, path) in repos.iter().enumerate() {
        // Only the folder's name: a path stays on the machine.
        let folder = path.file_name().map_or_else(|| "/".to_string(), |n| n.to_string_lossy().into_owned());
        answers.push((folder.clone(), None, Err(format!("it could not be read in {} s", READING.as_secs()))));
        if stuck().insert(path.clone()) {
            let (done, path) = (done.clone(), path.clone());
            thread::spawn(move || {
                let (repo, real) = (trackers::collect(&path, &folder), snapshot::resolved(&path));
                stuck().remove(&path);
                let _ = done.send((n, real, repo));
            });
        }
    }
    drop(done);
    let until = Instant::now() + READING;
    while let Ok((n, real, repo)) = read.recv_timeout(until.saturating_duration_since(Instant::now())) {
        (answers[n].1, answers[n].2) = (Some(real), repo);
    }
    answers
}

/// Events of one repo that are sent. The page shows the ends of runs, so those go last.
const EVENTS: usize = 500;

/// Keep the newest events of a long history. The whole of it would be sent again with
/// every new one.
fn keep_events(repo: &mut Repo) {
    let Some(over) = repo.events.len().checked_sub(EVENTS).filter(|over| *over > 0) else { return };
    let mut order: Vec<(bool, i64, usize)> = (repo.events.iter().enumerate())
        .map(|(n, e)| (pick::text(e, "event") == Some("run.finished"), time(e, "updatedAt"), n))
        .collect();
    order.sort_unstable();
    let gone: HashSet<usize> = order[..over].iter().map(|(.., n)| *n).collect();
    let mut n = 0..;
    repo.events.retain(|_| !gone.contains(&n.next().unwrap_or(0)));
    repo.records_left_out += over;
}

fn time(record: &Map<String, Value>, field: &str) -> i64 {
    pick::text(record, field).and_then(clock::parse).unwrap_or(0)
}

/// How much a document or a part of it is, to send and to read.
#[derive(Clone, Copy, Default)]
struct Size {
    bytes: usize,
    weight: usize,
}

impl Size {
    fn of(part: &impl Serialize) -> Size {
        let bytes = serde_json::to_vec(part).unwrap_or_default();
        Size { bytes: bytes.len(), weight: pick::weight(&bytes) }
    }

    fn without(self, part: Size) -> Size {
        Size { bytes: self.bytes.saturating_sub(part.bytes), weight: self.weight.saturating_sub(part.weight) }
    }

    fn is_over(self, limit: Size) -> bool {
        self.bytes > limit.bytes || self.weight > limit.weight
    }
}

/// Leave out the oldest events, then the oldest sessions, runs and loop runs, then the
/// oldest branch copies, until the document is short enough to be read. Roadmaps go last.
fn fit(doc: &mut Document, limit: Size) {
    let mut total = Size::of(doc);
    if total.is_over(limit) {
        type Of = fn(&mut Repo) -> &mut Vec<Map<String, Value>>;
        let kinds: [(Of, &str); 4] = [(|r| &mut r.events, "updatedAt"), (|r| &mut r.sessions, "startedAt"), (|r| &mut r.runs, "updatedAt"), (|r| &mut r.loop_runs, "observedAt")];
        let mut all = Vec::new();
        for (r, repo) in doc.repos.iter_mut().enumerate() {
            for (k, (of, at)) in kinds.iter().enumerate() {
                for (n, record) in of(repo).iter().enumerate() {
                    all.push((k > 0, time(record, at), r, k, n));
                }
            }
        }
        all.sort_unstable();
        let mut gone = HashSet::new();
        for (_, _, r, k, n) in all {
            // The counts below grow by a few digits.
            if !(Size { bytes: total.bytes + 1000, ..total }).is_over(limit) {
                break;
            }
            total = total.without(Size::of(&kinds[k].0(&mut doc.repos[r])[n]));
            gone.insert((r, k, n));
        }
        for (r, repo) in doc.repos.iter_mut().enumerate() {
            for (k, (of, _)) in kinds.iter().enumerate() {
                let mut n = 0..;
                of(repo).retain(|_| !gone.contains(&(r, k, n.next().unwrap_or(0))));
            }
            repo.records_left_out += gone.iter().filter(|(of, ..)| *of == r).count();
        }
        total = Size::of(doc);
    }
    while total.is_over(limit) {
        let oldest = (doc.repos.iter().enumerate())
            .flat_map(|(r, repo)| repo.copies.iter().enumerate().map(move |(c, copy)| (r, c, copy)))
            .filter(|(_, _, copy)| !copy.default && !copy.working_tree)
            .min_by_key(|(_, _, copy)| copy.committed_at)
            .map(|(r, c, _)| (r, c));
        // Nothing but default branches and folders is left; drop whole repos, last first.
        let Some((r, c)) = oldest else {
            let Some(repo) = doc.repos.pop() else { return };
            doc.problems.push(format!("{}: there is too much of it to send", repo.folder));
            total = Size::of(doc);
            continue;
        };
        let copy = doc.repos[r].copies.remove(c);
        doc.repos[r].left_out += 1;
        total = total.without(Size::of(&copy));
    }
}

/// Read another machine's document. Everything in it is rebuilt from the fields this
/// build knows, so a machine cannot make the host carry anything else.
pub fn receive(bytes: &[u8]) -> Result<Document, String> {
    let unread = |_| "it answered something that is not a chief-view document".to_string();
    // Weighed before it is parsed, when it takes no more memory than it took to send.
    if pick::weight(bytes) > LIMIT.weight {
        return Err("it sent more records than this build reads".into());
    }
    let value: Value = serde_json::from_slice(bytes).map_err(unread)?;
    if value.get("schemaVersion").and_then(Value::as_str) != Some(VERSION) {
        return Err("it runs another version of chief-view; update the older of the two".into());
    }
    Ok(rebuilt(serde_json::from_value(value).map_err(unread)?))
}

/// `doc` from the fields this build knows, and no longer than an honest one. Names are
/// made plain first.
pub fn rebuilt(mut doc: Document) -> Document {
    for repo in &mut doc.repos {
        repo.origin = repo.origin.take().and_then(|o| trackers::repo_key(&format!("https://{o}")));
        repo.folder = repo.folder.replace(['/', '\\'], "_").to_lowercase();
    }
    let mut seen = HashSet::new();
    // A machine can hold one repo in several folders. Without an origin they are not one.
    doc.repos.retain(|r| r.origin.is_some() || seen.insert(r.folder.clone()));
    doc.problems.truncate(REPOS);
    doc.repos.truncate(REPOS);
    for repo in &mut doc.repos {
        repo.copies.truncate(2 * trackers::OTHER_COPIES);
        for copy in &mut repo.copies {
            copy.branches.truncate(trackers::BRANCHES);
            copy.branches.retain(|b| b.len() < 256);
        }
        repo.unreadable.truncate(trackers::OTHER_COPIES);
        repo.copies.iter_mut().for_each(|c| c.tracker = pick::pick(&c.tracker, pick::TRACKER));
        repo.sessions.iter_mut().for_each(|s| *s = pick::pick(s, pick::SESSION));
        repo.runs.iter_mut().for_each(|r| *r = pick::observed(r, &pick::RUN));
        repo.events.iter_mut().for_each(|e| *e = pick::observed(e, &pick::EVENT));
        repo.loop_runs.iter_mut().for_each(|l| *l = pick::pick(l, pick::LOOP_RUN));
    }
    doc
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn copy(name: &str, committed_at: i64, default: bool) -> Copy {
        let tracker = json!({ "title": "x".repeat(1000) }).as_object().unwrap().clone();
        Copy { branches: vec![name.into()], default, committed_at: Some(committed_at), tracker, ..Copy::default() }
    }

    /// Each is small to send, and would be large to hold or to show.
    #[test]
    fn a_hostile_document_stays_small() {
        let copy = json!({ "branches": (0..5).map(|n| n.to_string().repeat(255)).collect::<Vec<_>>(), "default": false, "workingTree": false, "committedAt": null, "tracker": {} });
        let repos = |n: usize, copies: usize, rows: usize, name: &dyn Fn(usize) -> String| -> Document {
            let mut copy = copy.clone();
            copy["tracker"]["loops"] = (0..rows).map(|n| json!({ "id": n })).collect();
            let repos: Vec<Value> = (0..n).map(|r| json!({ "origin": name(r), "folder": "x", "copies": vec![copy.clone(); copies] })).collect();
            receive(json!({ "schemaVersion": VERSION, "program": "x", "repos": repos, "problems": [] }).to_string().as_bytes()).unwrap()
        };
        let shown = |doc: Document, may_read: &[String]| {
            let source = crate::join::Source { name: "laptop".into(), document: Some(doc), ..Default::default() };
            crate::join::view(&[source], may_read, 0).to_string().len()
        };
        let alpha = "github.com/me/alpha".to_string();
        let one = repos(3, 45, 210, &|r| format!("{alpha}?{r}"));
        assert!(one.repos.iter().all(|r| r.origin.as_ref() == Some(&alpha) && r.copies.len() == 2 * trackers::OTHER_COPIES), "one repo under three names");
        assert!(shown(one, std::slice::from_ref(&alpha)) < 200_000);
        let many = repos(210, 1, 135, &|r| format!("{alpha}{r}"));
        assert_eq!(many.repos.len(), REPOS);
        let all: Vec<String> = (0..210).map(|r| format!("{alpha}{r}")).collect();
        assert!(shown(many, &all) < 20_000_000);
    }

    /// `mine`, as it leaves a machine that has too much to show, is read by a host.
    #[test]
    fn a_machine_sends_no_more_than_a_host_reads() {
        let tracker = json!({ "items": vec![json!({ "id": "a", "title": "b", "status": "todo" }); 125] }).as_object().unwrap().clone();
        let copy = |n: i64| Copy { branches: vec![format!("b{n}")], default: n == 0, committed_at: Some(n), tracker: tracker.clone(), ..Copy::default() };
        let events = vec![json!({ "id": "e" }).as_object().unwrap().clone(); 100];
        let repo = |r: i64| Repo { origin: Some(format!("github.com/me/r{r}")), copies: (0..21).map(copy).collect(), events: events.clone(), ..Repo::default() };
        let mut doc = Document { schema_version: VERSION.into(), repos: (0..40).map(repo).collect(), ..Document::default() };
        assert!(receive(&serde_json::to_vec(&doc).unwrap()).is_err());
        fit(&mut doc, LIMIT);
        let read = receive(&serde_json::to_vec(&doc).unwrap()).unwrap();
        assert!(read.repos.len() == 40 && read.repos.iter().all(|r| r.copies.iter().any(|c| c.default)), "the oldest copies went");
        assert!(Size::of(&doc).weight > LIMIT.weight * 9 / 10, "and no more than needed");
    }

    #[test]
    fn too_many_records_are_not_read() {
        let of = |repo: Value| receive(json!({ "schemaVersion": VERSION, "program": "x", "repos": [repo], "problems": [] }).to_string().as_bytes());
        let many = |n: usize| vec![json!({ "id": "{{" }); n];
        assert!(of(json!({ "events": many(29_000) })).is_ok(), "one in text is none");
        let rounds: Vec<Value> = (0..60).map(|_| json!({ "rounds": vec![json!({ "at": 1 }); 700] })).collect();
        let lists = |of: Value| json!({ "x": vec![of; 400_000] });
        for repo in [json!({ "events": many(45_000) }), json!({ "sessions": many(45_000) }), lists(json!([])), lists(json!([0])), json!({ "runs": [{ "tasklists": vec![""; 900_000] }] }), json!({ "copies": [{ "tracker": { "items": rounds } }] })] {
            assert_eq!(of(repo).unwrap_err(), "it sent more records than this build reads");
        }
        assert_eq!(pick::weight(br#"{"a\\":{},"\"{":"{,["}"#), 2460);
        let nested = format!("{}{}", "[".repeat(2 << 20), "]".repeat(2 << 20));
        assert!(receive(nested.as_bytes()).unwrap_err().contains("more records"));
    }

    #[test]
    fn the_oldest_records_give_way_one_by_one() {
        let of = |field: &str, n: i64| json!({ "id": n, field: format!("2026-01-01T00:00:{n:02}Z"), "title": "x".repeat(1000) }).as_object().unwrap().clone();
        let all = |field: &str| (0..10).map(|n| of(field, n)).collect::<Vec<_>>();
        let repo = Repo { events: all("updatedAt"), sessions: all("startedAt"), loop_runs: all("observedAt"), ..Repo::default() };
        let mut doc = Document { repos: vec![repo], ..Document::default() };
        fit(&mut doc, Size { bytes: 16_000, ..LIMIT });
        let repo = &doc.repos[0];
        assert!(serde_json::to_vec(&doc).unwrap().len() <= 16_000);
        let ids = |of: &[Map<String, Value>]| of.iter().map(|r| r["id"].as_i64().unwrap()).collect::<Vec<_>>();
        assert_eq!((ids(&repo.events), ids(&repo.sessions), ids(&repo.loop_runs), repo.records_left_out), (vec![], (4..10).collect(), (3..10).collect(), 17));
    }

    /// The reading before this one hangs.
    #[test]
    fn a_snapshot_that_hangs_is_named_and_hides_no_roadmap() {
        let observed = Observed::default();
        let held = observed.lock().unwrap();
        let config = Config { repos: vec!["/nonexistent/alpha".into()], ..Config::default() };
        let doc = collect(&config, &observed, None);
        drop(held);
        assert!(doc.observer.unwrap().problem.unwrap().contains("too long"));
        assert_eq!(doc.problems, ["alpha: there is no such folder on this machine"]);
    }

    #[test]
    fn the_oldest_branch_copies_give_way_first() {
        let repo = |copies| Repo { folder: "r".into(), copies, ..Repo::default() };
        let mut doc = Document {
            repos: vec![
                repo(vec![copy("main", 1, true), copy("old", 2, false), copy("new", 9, false)]),
                repo(vec![copy("main", 1, true), copy("mid", 5, false)]),
            ],
            ..Document::default()
        };
        let whole = doc.clone();
        fit(&mut doc, Size { bytes: 1 << 20, ..LIMIT });
        assert_eq!(doc, whole);
        fit(&mut doc, Size { bytes: 4000, ..LIMIT });
        let left = |doc: &Document| -> Vec<Vec<String>> {
            doc.repos.iter().map(|r| r.copies.iter().map(|c| c.branches[0].clone()).collect()).collect()
        };
        assert_eq!(left(&doc), [vec!["main", "new"], vec!["main"]]);
        assert_eq!(doc.repos.iter().map(|r| r.left_out).collect::<Vec<_>>(), [1, 1]);
        fit(&mut doc, Size { bytes: 1500, ..LIMIT });
        assert_eq!(left(&doc), [["main"]]);
        assert!(doc.problems[0].contains("too much"), "{:?}", doc.problems);
        assert!(serde_json::to_vec(&doc).unwrap().len() <= 1500);
    }

    #[test]
    fn a_received_document_is_rebuilt_from_the_known_fields() {
        let sent = json!({
            "schemaVersion": VERSION, "program": "9", "problems": [], "extra": "SECRET",
            "repos": [{
                "origin": "GitHub.com/Me/Alpha.git", "folder": "../x", "defaultBranch": "main", "leftOut": 0,
                "unreadable": [], "extra": "SECRET", "eventsLeftOut": 0,
                "sessions": [{ "id": "claude:1", "projectPath": "SECRET" }], "runs": [{ "id": "chief:/a", "pid": "SECRET" }],
                "events": [{ "id": "e", "runId": "/a", "detail": "SECRET" }], "loopRuns": [{ "id": "l", "sources": ["SECRET"] }],
                "copies": [{
                    "branches": ["main"], "default": true, "workingTree": false, "committedAt": 1,
                    "tracker": { "title": "T", "prompt": "SECRET", "items": [{ "id": "/a", "prompt": "SECRET" }] },
                }],
            }],
        });
        let doc = receive(sent.to_string().as_bytes()).unwrap();
        let repo = &doc.repos[0];
        assert_eq!((repo.origin.as_deref(), repo.folder.as_str()), (Some("github.com/me/alpha"), ".._x"));
        assert_eq!(repo.copies[0].tracker["title"], "T");
        let kept = serde_json::to_string(&doc).unwrap();
        assert!(!kept.contains("SECRET") && !kept.contains("/a\""), "{kept}");
        assert_eq!(receive(kept.as_bytes()).unwrap(), doc);
    }

    #[test]
    fn a_document_that_cannot_be_used_says_why() {
        for (sent, says) in [
            ("", "not a chief-view document"),
            ("<html>", "not a chief-view document"),
            ("{}", "another version"),
            (r#"{"schemaVersion":"chief.machine/v2"}"#, "another version"),
            (r#"{"schemaVersion":"chief.machine/v1","repos":7}"#, "not a chief-view document"),
        ] {
            let e = receive(sent.as_bytes()).unwrap_err();
            assert!(e.contains(says), "{sent}: {e}");
        }
    }
}
