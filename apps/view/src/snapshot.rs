//! chief's own `snapshot.json` (`chief.portfolio/v1`): the sessions, runs, events and
//! loop runs that belong to a listed repo. Everything else in it stays where it is.

use std::collections::{BTreeMap, BTreeSet, HashMap};
use std::fs;
use std::io::{ErrorKind, Read};
use std::path::{Component, Path, PathBuf};
use std::sync::{mpsc, Mutex};
use std::thread;
use std::time::{Duration, SystemTime};

use serde::{Deserialize, Serialize};
use serde_json::value::RawValue;
use serde_json::{Map, Value};

use crate::machine::Repo;
use crate::pick::{self, text};
use crate::{clock, config, trackers};

const VERSION: &str = "chief.portfolio/v1";
/// It repeats every event twice and holds research besides, so it can be long.
const MAX_BYTES: u64 = 256 << 20;

/// What this machine says about chief's observer.
#[derive(Clone, Debug, Default, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase", default)]
pub struct Observer {
    /// Why nothing of it is shown.
    pub problem: Option<String>,
    /// The records that belong to no listed repo, or to none that could be told.
    pub left_out: LeftOut,
}

#[derive(Clone, Debug, Default, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase", default)]
pub struct LeftOut {
    pub sessions: usize,
    pub runs: usize,
    pub events: usize,
    pub loop_runs: usize,
    /// Records of any repo that could not be read.
    pub unreadable: usize,
}

/// Which repo each run belongs to, kept in `~/.chief-view/runs.json`. chief forgets a
/// run's folder when the run ends, and its events do not name one.
#[derive(Default)]
pub struct Runs {
    repos: BTreeMap<String, Held>,
    changed: bool,
}

#[derive(Serialize, Deserialize)]
struct Held {
    folder: PathBuf,
    /// Since when no snapshot has named the run.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    missing: Option<i64>,
}

/// chief leaves a run out of one snapshot when it cannot read its files for a moment.
const FORGET: i64 = 86_400;

impl Runs {
    fn note(&mut self, id: &str, folder: PathBuf) {
        if self.repos.get(id).is_none_or(|held| held.folder != folder) {
            self.repos.insert(id.into(), Held { folder, missing: None });
            self.changed = true;
        }
    }

    /// Forget those that no snapshot has named for a day. It writes when one goes missing
    /// or comes back, and not in between.
    fn forget(&mut self, named: &BTreeSet<&String>, now: i64) {
        let had = self.repos.len();
        for (id, held) in &mut self.repos {
            let missing = if named.contains(id) { None } else { held.missing.filter(|at| *at <= now).or(Some(now)) };
            self.changed |= held.missing != missing;
            held.missing = missing;
        }
        self.repos.retain(|_, held| held.missing.is_none_or(|at| now - at < FORGET));
        self.changed |= self.repos.len() != had;
    }

    pub fn load(dir: &Path) -> Runs {
        let held = fs::read(dir.join("runs.json")).ok().and_then(|b| serde_json::from_slice(&b).ok());
        Runs { repos: held.unwrap_or_default(), changed: false }
    }

    pub fn save(&mut self, dir: &Path) {
        if std::mem::take(&mut self.changed) {
            let bytes = serde_json::to_vec(&self.repos).unwrap_or_default();
            if let Err(e) = config::write_private(&dir.join("runs.json"), &bytes) {
                eprintln!("chief-view: could not keep which repo each run belongs to: {e}");
                self.changed = true;
            }
        }
    }
}

/// What was read, once: the records of the kinds that are used, and of each only what is
/// published and what says whose it is. A long history is held in memory between reads.
#[derive(Default)]
pub struct Snapshot {
    /// The folders that chief found a repo in.
    repositories: Vec<PathBuf>,
    /// A repo's folder, and one of its worktrees.
    worktrees: Vec<(PathBuf, PathBuf)>,
    sessions: Vec<Record>,
    /// The first of each pair is the run's id, as an event writes it.
    runs: Vec<(Option<String>, Record)>,
    events: Vec<(Option<String>, Map<String, Value>)>,
    loop_runs: Vec<(Option<String>, Map<String, Value>)>,
    unreadable: usize,
    written_at: Option<i64>,
}

/// Where it happened, and what is published of it.
type Record = (Option<PathBuf>, Map<String, Value>);

impl Snapshot {
    fn hold(&mut self, record: &Map<String, Value>) {
        let string = |field| text(record, field).map(str::to_string);
        let path = |field| text(record, field).map(PathBuf::from);
        match text(record, "kind") {
            Some("repository") => self.repositories.extend(path("projectPath")),
            Some("worktree") => self.worktrees.extend(path("projectPath").zip(path("worktreePath"))),
            Some("native-session") => self.sessions.push((path("projectPath"), pick::pick(record, pick::SESSION))),
            Some("legacy-run") => {
                let id = string("id").map(|id| id.strip_prefix("chief:").unwrap_or(&id).to_string());
                self.runs.push((id, (path("projectPath"), pick::observed(record, &pick::RUN))));
            }
            Some("activity-event") => {
                let run = record.get("attributes").and_then(Value::as_object).and_then(|a| text(a, "runId"));
                self.events.push((run.map(str::to_string), pick::observed(record, &pick::EVENT)));
            }
            _ => {}
        }
    }
}

/// The last one read. chief writes it every 30 s, and it is asked for more often.
#[derive(Default)]
pub struct Reader {
    was: Option<(PathBuf, u64, SystemTime)>,
    read: Option<Result<Snapshot, String>>,
}

impl Reader {
    pub fn read(&mut self, path: Option<&Path>) -> &Result<Snapshot, String> {
        let is = path.and_then(|p| fs::metadata(p).ok().and_then(|m| Some((p.to_path_buf(), m.len(), m.modified().ok()?))));
        if is.is_none() || is != self.was || self.read.is_none() {
            self.read = Some(path.ok_or_else(|| "this machine has no home folder".to_string()).and_then(read));
            self.was = is;
        }
        self.read.as_ref().expect("just read")
    }
}

/// Where chief's desktop app writes it.
pub fn default_path() -> Option<PathBuf> {
    let absolute = |name| std::env::var_os(name).map(PathBuf::from).filter(|p| p.is_absolute());
    if cfg!(target_os = "macos") {
        return Some(absolute("HOME")?.join("Library/Application Support/Chief Observatory/snapshot.json"));
    }
    let data = absolute("XDG_DATA_HOME").or_else(|| Some(absolute("HOME")?.join(".local/share")))?;
    Some(data.join("chief-observatory/snapshot.json"))
}

fn read(path: &Path) -> Result<Snapshot, String> {
    let bad = |_| "chief's snapshot on this machine could not be read".to_string();
    let about = match fs::metadata(path) {
        Err(e) if e.kind() == ErrorKind::NotFound => return Err("chief's observer is not running on this machine".into()),
        other => other.map_err(bad)?,
    };
    if !about.is_file() {
        return Err("chief's snapshot on this machine is not a file".into());
    }
    if about.len() > MAX_BYTES {
        return Err(format!("chief's snapshot on this machine is longer than {} MB; clear old runs out of ~/.chief/runs", MAX_BYTES >> 20));
    }
    let mut bytes = Vec::new();
    fs::File::open(path).and_then(|f| f.take(MAX_BYTES).read_to_end(&mut bytes)).map_err(bad)?;
    const HALF: &str = "chief's snapshot on this machine is not one, or is half written";
    // Each record is read by itself: one with a broken character in a title, as Python
    // writes them, does not hide the others.
    #[derive(Deserialize)]
    #[serde(rename_all = "camelCase")]
    struct Outline<'a> {
        #[serde(borrow)]
        schema_version: &'a RawValue,
        #[serde(borrow)]
        generated_at: Option<&'a RawValue>,
        #[serde(borrow)]
        projects: Option<&'a RawValue>,
        #[serde(borrow)]
        observations: Option<&'a RawValue>,
        #[serde(borrow)]
        loop_runs: Option<&'a RawValue>,
    }
    if serde_json::from_slice::<Outline>(&bytes).is_err() {
        bytes = without_nan(&bytes);
    }
    let outline: Outline = serde_json::from_slice(&bytes).map_err(|_| HALF)?;
    let string = |raw: &RawValue| serde_json::from_str::<String>(raw.get()).ok();
    if string(outline.schema_version).as_deref() != Some(VERSION) {
        return Err("this version of chief's snapshot is not supported by this chief-view".into());
    }
    let mut snapshot = Snapshot { written_at: outline.generated_at.and_then(string).and_then(|t: String| clock::parse(&t)), ..Snapshot::default() };
    let mut unreadable = 0;
    let mut each = |list: Option<&RawValue>, hold: &mut dyn FnMut(Map<String, Value>)| -> Result<(), String> {
        let Some(list) = list else { return Ok(()) };
        for record in serde_json::from_str::<Vec<&RawValue>>(list.get()).map_err(|_| HALF)? {
            match serde_json::from_str(record.get()) {
                Ok(record) => hold(record),
                Err(_) => unreadable += 1,
            }
        }
        Ok(())
    };
    each(outline.observations, &mut |o| snapshot.hold(&o))?;
    each(outline.loop_runs, &mut |r| snapshot.loop_runs.push((text(&r, "project").map(str::to_string), pick::pick(&r, pick::LOOP_RUN))))?;
    snapshot.unreadable = unreadable;
    // These say only which folders have a name.
    let projects = outline.projects.and_then(|p| serde_json::from_str::<Vec<&RawValue>>(p.get()).ok()).unwrap_or_default();
    let projects = projects.iter().filter_map(|p| serde_json::from_str::<Map<String, Value>>(p.get()).ok());
    snapshot.repositories.extend(projects.filter_map(|p| text(&p, "path").map(PathBuf::from)));
    Ok(snapshot)
}

/// Python writes a number that is none as `NaN` or `Infinity`, which no JSON has. Each
/// becomes `null`, outside of text.
fn without_nan(bytes: &[u8]) -> Vec<u8> {
    let (mut out, mut at, mut in_text) = (Vec::with_capacity(bytes.len()), 0, false);
    while at < bytes.len() {
        let rest = &bytes[at..];
        let word = [&b"NaN"[..], b"-Infinity", b"Infinity"].into_iter().find(|w| !in_text && rest.starts_with(w));
        let (new, long) = match word {
            Some(word) => (&b"null"[..], word.len()),
            None if in_text && rest[0] == b'\\' => (&rest[..rest.len().min(2)], 2),
            None => (&rest[..1], 1),
        };
        in_text ^= rest[0] == b'"';
        out.extend_from_slice(new);
        at += long;
    }
    out
}

/// Whose folder is this? The disk says, and not chief, which knows few of the repos that
/// are inside others.
struct Folders {
    /// The listed repos whose git folder is somewhere else, as a submodule's is.
    git: BTreeMap<PathBuf, PathBuf>,
    /// Folders on a disk that hangs. Nothing in them is looked at.
    stuck: Vec<PathBuf>,
    /// Each listed repo by its real folder, with its place, or `None` if it was not read.
    listed: BTreeMap<PathBuf, Option<usize>>,
    /// Worktrees that chief knows and that are not there any more.
    gone: BTreeMap<PathBuf, Option<usize>>,
    /// Those asked about before: many records name the same few folders.
    known: HashMap<PathBuf, Option<usize>>,
}

impl Folders {
    fn owner(&mut self, path: Option<&Path>) -> Option<usize> {
        let path = path.filter(|p| p.is_absolute() && !p.components().any(|c| c == Component::ParentDir))?;
        if let Some(owner) = self.known.get(path) {
            return *owner;
        }
        let owner = self.look_up(path);
        self.known.insert(path.into(), owner);
        owner
    }

    fn look_up(&self, path: &Path) -> Option<usize> {
        if self.stuck.iter().any(|stuck| path.starts_with(stuck)) {
            return None;
        }
        match fs::canonicalize(path) {
            Ok(real) => real.ancestors().find_map(|p| self.repo_at(p)).flatten(),
            // Nothing is left to say whose it was, unless git still knows it as a worktree.
            Err(_) => resolved(path).ancestors().find_map(|p| self.gone.get(p).copied()).flatten(),
        }
    }

    /// `None` when `folder` is not a repo's own. `Some(None)` when it is that of a repo
    /// which is not listed, or was not read: nothing further up may claim it.
    fn repo_at(&self, folder: &Path) -> Option<Option<usize>> {
        if let Some(listed) = self.listed.get(folder) {
            return Some(*listed);
        }
        match fs::symlink_metadata(folder.join(".git")) {
            Err(e) if matches!(e.kind(), ErrorKind::NotFound | ErrorKind::NotADirectory) => {
                // One without a folder to work in is a repo as well.
                let bare = folder.file_name() != Some(".git".as_ref()) && folder.join("HEAD").is_file() && folder.join("objects").is_dir() && folder.join("refs").is_dir();
                bare.then_some(None)
            }
            Err(_) => Some(None),
            Ok(_) => Some(self.main_of(folder).and_then(|repo| self.listed.get(&repo).copied().flatten())),
        }
    }

    /// The folder that stands for the repo at `folder`: for a worktree, its repo's.
    fn repo_of(&self, folder: &Path) -> PathBuf {
        if self.stuck.iter().any(|stuck| folder.starts_with(stuck)) {
            return folder.into();
        }
        let folder = resolved(folder);
        if self.listed.contains_key(&folder) {
            return folder;
        }
        self.main_of(&folder).unwrap_or(folder)
    }

    /// The folder of the repo that `folder` is a worktree of.
    fn main_of(&self, folder: &Path) -> Option<PathBuf> {
        trackers::worktree_of(folder).map(|repo| self.git.get(&repo).cloned().unwrap_or(repo))
    }
}

/// Ask the disk all that finding the owner of `path` asks. A worktree can be on one disk
/// and its repo on another.
fn touch(path: &Path) {
    let real = resolved(path);
    let _ = real.ancestors().find(|p| fs::symlink_metadata(p.join(".git")).is_ok_and(|_| {
        let _ = trackers::worktree_of(p);
        true
    }));
}

/// Those of `paths` that do not answer, besides the ones `known` to. Each may take a
/// second, once: it is asked on a thread, and left alone until that thread comes back.
fn that_hang(paths: BTreeSet<&PathBuf>, known: Vec<PathBuf>) -> Vec<PathBuf> {
    static HANGING: Mutex<BTreeSet<PathBuf>> = Mutex::new(BTreeSet::new());
    let hanging = || HANGING.lock().unwrap_or_else(|e| e.into_inner());
    let mut stuck = known;
    stuck.extend(hanging().iter().cloned());
    let mut rest: Vec<PathBuf> = paths.into_iter().cloned().collect();
    loop {
        rest.retain(|path| !stuck.iter().any(|s| path.starts_with(s)));
        if rest.is_empty() {
            return stuck;
        }
        let (done, answered) = mpsc::channel();
        let asked = rest.clone();
        thread::spawn(move || {
            for path in asked {
                touch(&path);
                let mut hanging = hanging();
                if done.send(()).is_err() {
                    hanging.remove(&path);
                    return;
                }
            }
        });
        let mut n = 0;
        while n < rest.len() && answered.recv_timeout(Duration::from_secs(1)).is_ok() {
            n += 1;
        }
        // It may answer just now. While this is held it cannot find nobody listening.
        let mut hanging = hanging();
        n += answered.try_iter().count();
        if n < rest.len() {
            hanging.insert(rest[n].clone());
            stuck.push(rest[n].clone());
        }
        drop(answered);
        rest.drain(..n);
    }
}

/// `path` with links resolved, as far as it still exists.
pub fn resolved(path: &Path) -> PathBuf {
    let real = path.ancestors().find_map(|p| Some(fs::canonicalize(p).ok()?.join(path.strip_prefix(p).ok()?)));
    // Joining nothing leaves a slash behind.
    real.map_or_else(|| path.into(), |p| p.components().collect())
}

/// A folder in the config.
pub struct Listed {
    pub path: PathBuf,
    /// Without links. `None` when it hangs.
    pub real: Option<PathBuf>,
    /// Its place among the repos, or `None` when it could not be read.
    pub repo: Option<usize>,
}

/// Put what the snapshot says into `repos`. Answers what to say
/// about it, and when it was written by this machine's own clock.
pub fn add(snapshot: &Result<Snapshot, String>, listed: &[Listed], repos: &mut [Repo], runs: &mut Runs, now: i64) -> (Observer, Option<i64>) {
    let snapshot = match snapshot {
        Ok(snapshot) => snapshot,
        Err(problem) => return (Observer { problem: Some(problem.clone()), ..Observer::default() }, None),
    };
    let mut left_out = LeftOut { unreadable: snapshot.unreadable, ..LeftOut::default() };
    let mut folders = Folders { git: BTreeMap::new(), stuck: Vec::new(), listed: BTreeMap::new(), gone: BTreeMap::new(), known: HashMap::new() };
    let named = (snapshot.sessions.iter().map(|(p, _)| p).chain(snapshot.runs.iter().map(|(_, (p, _))| p)).flatten())
        .chain(snapshot.worktrees.iter().flat_map(|(repo, at)| [repo, at]))
        .chain(&snapshot.repositories)
        .chain(listed.iter().filter_map(|l| l.real.as_ref()));
    let dead = listed.iter().filter(|l| l.real.is_none()).map(|l| l.path.clone()).collect();
    folders.stuck = that_hang(named.collect(), dead);
    for (real, repo) in listed.iter().filter_map(|l| Some((l.real.as_ref()?, l.repo))) {
        folders.listed.entry(real.clone()).or_insert(repo);
        if !folders.stuck.iter().any(|stuck| real.starts_with(stuck)) {
            folders.git.extend(trackers::git_elsewhere(real).map(|git| (git, real.clone())));
        }
    }
    let hangs = |path: &Path| folders.stuck.iter().any(|stuck| path.starts_with(stuck));
    let gone: Vec<&(PathBuf, PathBuf)> = snapshot.worktrees.iter().filter(|(_, at)| !hangs(at) && !at.exists()).collect();
    for (repo, at) in gone {
        // The same worktree is named by each of its repo's others. Two repos that both name
        // it leave it to neither.
        let owner = folders.look_up(repo);
        folders.gone.entry(resolved(at)).and_modify(|was| *was = was.filter(|_| *was == owner)).or_insert(owner);
    }

    for (path, session) in &snapshot.sessions {
        match folders.owner(path.as_deref()) {
            Some(n) => repos[n].sessions.push(session.clone()),
            None => left_out.sessions += 1,
        }
    }

    for (id, (path, run)) in &snapshot.runs {
        let Some(n) = folders.owner(path.as_deref()) else {
            left_out.runs += 1;
            continue;
        };
        repos[n].runs.push(run.clone());
        // The repo's own folder, so that a repo taken off the list takes its events along.
        let folder = folders.listed.iter().find(|(_, repo)| **repo == Some(n)).map(|(folder, _)| folder.clone());
        if let (Some(id), Some(folder)) = (id, folder) {
            runs.note(id, folder);
        }
    }
    let mentioned: BTreeSet<&String> = snapshot.runs.iter().map(|(id, _)| id).chain(snapshot.events.iter().map(|(id, _)| id)).flatten().collect();
    runs.forget(&mentioned, now);
    let run_of: HashMap<&String, usize> = runs.repos.iter().filter_map(|(id, held)| Some((id, (*folders.listed.get(&held.folder)?)?))).collect();
    for (id, event) in &snapshot.events {
        match id.as_ref().and_then(|id| run_of.get(id)) {
            Some(n) => repos[*n].events.push(event.clone()),
            None => left_out.events += 1,
        }
    }

    // Every repo of a name that chief or the config knows of, listed or not.
    let mut names: BTreeMap<&str, BTreeSet<PathBuf>> = BTreeMap::new();
    for path in listed.iter().map(|l| &l.path).chain(&snapshot.repositories) {
        if let Some(name) = path.file_name().and_then(|n| n.to_str()) {
            names.entry(name).or_default().insert(folders.repo_of(path));
        }
    }
    for (project, run) in &snapshot.loop_runs {
        // Two repos of one name could not be told apart.
        let only = project.as_deref().and_then(|p| names.get(p)).filter(|of| of.len() == 1).and_then(|of| of.first());
        match only.and_then(|folder| folders.listed.get(folder).copied().flatten()) {
            Some(n) => repos[n].loop_runs.push(run.clone()),
            None => left_out.loop_runs += 1,
        }
    }
    (Observer { problem: None, left_out }, snapshot.written_at)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_run_is_forgotten_after_a_day_without_it() {
        let (id, folder) = ("r1".to_string(), PathBuf::from("/a"));
        let (with, without) = (BTreeSet::from([&id]), BTreeSet::new());
        let mut runs = Runs::default();
        runs.note(&id, folder.clone());
        let mut after = |named, now| {
            runs.changed = false;
            runs.forget(named, now);
            runs.note(&id, runs.repos.get(&id).map_or("/lost".into(), |h| h.folder.clone()));
            (runs.repos[&id].folder == folder, runs.changed)
        };
        // Gone for a moment, back, and gone for good; written only when that changes.
        assert_eq!(after(&without, 100), (true, true));
        assert_eq!(after(&without, 130), (true, false));
        assert_eq!(after(&with, 86_490), (true, true));
        assert_eq!(after(&without, 86_520), (true, true));
        assert_eq!(after(&without, 86_520 + FORGET - 1), (true, false));
        assert_eq!(after(&without, 86_520 + FORGET), (false, true));
    }

    #[test]
    fn a_number_that_is_none_is_null_and_text_is_left_alone() {
        let given = br#"{"a":NaN,"b":[-Infinity,Infinity],"NaN":"NaN \" Infinity \\","c":NaN}"#;
        let got: Value = serde_json::from_slice(&without_nan(given)).unwrap();
        assert_eq!(got, serde_json::json!({ "a": null, "b": [null, null], "NaN": "NaN \" Infinity \\", "c": null }));
    }
}
