//! What the host remembers, and the rounds that ask every machine for more.

use std::collections::{BTreeMap, HashSet};
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, MutexGuard};
use std::thread;
use std::time::{Duration, Instant};

use chief_net::sha256;
use serde::{Deserialize, Serialize};

use crate::config::{self, Config, Machine, GITHUB};
use crate::github::Github;
use crate::join::Source;
use crate::machine::{self, Document, Observed};
use crate::proc::log_once;
use crate::snapshot::{Reader, Runs};
use crate::{clock, fetch, pick, tailnet};

pub const ROUND: Duration = Duration::from_secs(30);
/// How far out "last heard from" can be after the host itself went down.
pub const KEEP_EVERY: i64 = 15 * 60;
/// A machine that comes and goes is written no more often than this.
pub const KEEP_QUIET: i64 = 60;
/// How old the kept copy can be. A machine that answers gives a newer one at once.
pub const KEEP_NEWS: i64 = 5 * 60;
const OWN: Duration = Duration::from_secs(15);
const GITHUB_ROUND: Duration = Duration::from_secs(60);

/// A machine as last heard from; the file kept for it in `~/.chief-view/machines`.
#[derive(Clone, Default, Serialize, Deserialize)]
#[serde(default)]
struct Known {
    name: String,
    url: String,
    heard_at: Option<i64>,
    etag: Option<String>,
    document: Option<Document>,
    /// The fields that it was read for. One that knows others asks again.
    read_by: String,
    #[serde(skip)]
    saved: Saved,
    #[serde(skip)]
    live: bool,
    #[serde(skip)]
    problem: Option<String>,
}

impl Known {
    fn hear(&mut self, (new, age): Polled, now: i64) {
        let before = self.document.as_ref().and_then(|d| d.snapshot_at);
        if let Some((etag, document)) = new {
            (self.etag, self.document, self.saved.news) = (etag, Some(document), true);
        }
        // Also when nothing is new: that the snapshot is fresh is said each time.
        if let Some(document) = &mut self.document {
            document.snapshot_at = age.map(|age| written_at(now - age, before));
        }
        (self.live, self.problem, self.heard_at) = (true, None, Some(now));
    }
}

/// What the file on disk has of what is held in memory.
#[derive(Clone, Default)]
pub struct Saved {
    at: i64,
    heard: Option<i64>,
    /// Something new was said since.
    pub news: bool,
}

impl Saved {
    /// Of a file that was last heard from at `heard`.
    pub fn read(heard: Option<i64>) -> Saved {
        Saved { at: heard.unwrap_or(0), heard, news: false }
    }

    /// Soon after something new, when it goes quiet, and now and then, so that a host that
    /// restarts knows about when it last answered. Not every round, for flash storage: a
    /// busy machine has news each time.
    pub fn is_due(&self, live: bool, heard: Option<i64>, now: i64) -> bool {
        // Written by a clock that was ahead, it says nothing of how long ago that was.
        let since = if self.at > now { i64::MAX } else { now - self.at };
        heard.is_some() && (self.news && since >= KEEP_NEWS
                || !live && heard != self.heard && since >= KEEP_QUIET
                || live && since >= KEEP_EVERY)
    }

    pub fn wrote(&mut self, heard: Option<i64>, now: i64) {
        *self = Saved { at: now, heard, news: false };
    }
}

/// Everything held between requests.
pub struct Host {
    pub dir: PathBuf,
    pub me: tailnet::Remembered,
    machines: Mutex<BTreeMap<String, Known>>,
    github: Mutex<Source>,
    /// This machine's own document. Asked for by several hosts at once, it is built once.
    own: Mutex<Option<Own>>,
    observed: Observed,
}

struct Own {
    at: Instant,
    /// The part of the config that says what is in it.
    of: (Vec<PathBuf>, Option<PathBuf>),
    document: Document,
}

fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|e| e.into_inner())
}

/// When a snapshot was written, by its age now: the same file gives or takes the time it
/// took to ask, which is no news.
fn written_at(at: i64, before: Option<i64>) -> i64 {
    before.filter(|before| (at - before).abs() <= 5).unwrap_or(at)
}

impl Host {
    /// `dir` is `~/.chief-view`; the only folder this program writes in.
    pub fn new(dir: PathBuf) -> Host {
        let mut machines = BTreeMap::new();
        for file in fs::read_dir(dir.join("machines")).into_iter().flatten().flatten() {
            let known = fs::read(file.path()).ok().and_then(|b| serde_json::from_slice::<Known>(&b).ok());
            if let Some(mut known) = known {
                if known.read_by != pick::tables() {
                    known.etag = None;
                }
                known.saved = Saved::read(known.heard_at);
                machines.insert(known.name.clone(), known);
            }
        }
        let github = Source { name: GITHUB.into(), ..Github::load(&dir) };
        let observed = Arc::new((Runs::load(&dir), Reader::default()).into());
        Host { dir, me: Default::default(), machines: machines.into(), github: github.into(), own: Mutex::default(), observed }
    }

    pub fn config(&self) -> Result<Config, String> {
        Config::load(&self.dir)
    }

    /// This machine's document, at most as old as [`OWN`]: an open page asks more often. A
    /// repo taken off the list is gone from it at once.
    pub fn own(&self, config: &Config) -> Document {
        let mut held = lock(&self.own);
        let of = (config.repos.clone(), config.snapshot.clone());
        if let Some(own) = held.as_ref().filter(|own| own.at.elapsed() < OWN && own.of == of) {
            return own.document.clone();
        }
        let document = machine::collect(config, &self.observed, Some(&self.dir));
        *held = Some(Own { at: Instant::now(), of, document: document.clone() });
        document
    }

    /// Everything known now, this machine first.
    pub fn sources(&self, config: &Config) -> Vec<Source> {
        let mut sources = Vec::new();
        if !config.repos.is_empty() {
            let name = self.me.get().name().to_string();
            let document = Some(self.own(config));
            sources.push(Source { name, live: true, heard_at: Some(clock::now()), document, ..Source::default() });
        }
        let known = lock(&self.machines);
        for m in &config.machines {
            let k = known.get(&m.name).filter(|k| k.url == m.url).cloned().unwrap_or_default();
            let name = m.name.clone();
            let (live, heard_at, problem, document) = (k.live, k.heard_at, k.problem, k.document);
            sources.push(Source { name, live, heard_at, problem, document, ..Source::default() });
        }
        drop(known);
        if !config.github.is_empty() {
            sources.push(lock(&self.github).clone());
        }
        sources
    }

    /// Ask each machine once, all at the same time.
    pub fn round(&self, config: &Config) {
        thread::scope(|s| {
            for m in &config.machines {
                s.spawn(|| self.ask(m));
            }
        });
        self.forget_unlisted(config);
    }

    fn ask(&self, m: &Machine) {
        let mut known = lock(&self.machines).get(&m.name).filter(|k| k.url == m.url).cloned().unwrap_or_default();
        (known.name, known.url) = (m.name.clone(), m.url.clone());
        let was_live = known.live;
        let (had, before) = (known.etag.clone(), known.problem.clone());
        match poll(&m.url, had.as_deref()) {
            Ok(polled) => known.hear(polled, clock::now()),
            Err(problem) => (known.live, known.problem) = (false, Some(problem)),
        }
        if known.problem != before || !was_live && known.live {
            let state = known.problem.as_deref().unwrap_or("it answers");
            eprintln!("chief-view: {}: {state}", m.name);
        }
        if known.saved.is_due(known.live, known.heard_at, clock::now()) {
            known.read_by = pick::tables();
            known.saved.wrote(known.heard_at, clock::now());
            if let Ok(bytes) = serde_json::to_vec(&known) {
                if let Err(e) = config::write_private(&self.file(&m.name), &bytes) {
                    eprintln!("chief-view: could not keep the copy of {}: {e}", m.name);
                }
            }
        }
        lock(&self.machines).insert(m.name.clone(), known);
    }

    fn file(&self, name: &str) -> PathBuf {
        self.dir.join("machines").join(format!("{}.json", &sha256::hex(name.as_bytes())[..32]))
    }

    /// A machine taken off the list takes its copy with it.
    fn forget_unlisted(&self, config: &Config) {
        let kept: HashSet<PathBuf> = config.machines.iter().map(|m| self.file(&m.name)).collect();
        lock(&self.machines).retain(|name, _| config.machines.iter().any(|m| m.name == *name));
        for file in fs::read_dir(self.dir.join("machines")).into_iter().flatten().flatten() {
            if !kept.contains(&file.path()) {
                let _ = fs::remove_file(file.path());
            }
        }
    }

    /// Ask GitHub until told to stop. Its first round can take minutes, so it has a
    /// thread of its own.
    pub fn follow_github(&self) -> ! {
        let mut github = Github::default();
        loop {
            if let Ok(config) = self.config() {
                if config.github.is_empty() {
                    github = Github::default();
                    *lock(&self.github) = Source { name: GITHUB.into(), ..Source::default() };
                    Github::forget(&self.dir);
                } else {
                    let before = lock(&self.github).clone();
                    let after = github.round(&self.dir, &config.github, before);
                    *lock(&self.github) = after;
                }
            }
            thread::sleep(GITHUB_ROUND);
        }
    }

    /// Ask the machines until told to stop.
    pub fn follow_machines(&self) -> ! {
        loop {
            let began = Instant::now();
            match self.config() {
                Ok(config) => {
                    // This machine too, whether or not anyone asks: chief forgets where a
                    // run was as soon as it ends.
                    if !config.repos.is_empty() {
                        self.own(&config);
                    }
                    self.round(&config);
                }
                Err(e) => log_once(&e),
            }
            thread::sleep(ROUND.saturating_sub(began.elapsed()));
        }
    }
}

/// A new document and its tag, or `None` for no change; and how old chief's snapshot is.
type Polled = (Option<(Option<String>, Document)>, Option<i64>);

/// One question to one machine.
fn poll(url: &str, etag: Option<&str>) -> Result<Polled, String> {
    let asked: Vec<(&str, &str)> = etag.map(|e| ("If-None-Match", e)).into_iter().collect();
    let reply = fetch::get(&format!("{url}/machine"), &asked, &[])?;
    let age = reply.headers.get(machine::AGE_HEADER).and_then(|a| a.parse().ok()).filter(|a| *a >= 0);
    match reply.status {
        200 => Ok((Some((reply.headers.get("etag").cloned(), machine::receive(&reply.body)?)), age)),
        304 if etag.is_some() => Ok((None, age)),
        401 | 403 => Err("it refused this host; list this host's id under \"hosts\" in its config".into()),
        status => Err(format!("it answered {status}")),
    }
}

/// `$HOME/.chief-view`.
pub fn default_dir() -> Option<PathBuf> {
    std::env::var_os("HOME").filter(|h| Path::new(h).is_absolute()).map(|h| Path::new(&h).join(".chief-view"))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_slow_answer_does_not_make_a_snapshot_newer() {
        assert_eq!([(100, None), (105, Some(100)), (95, Some(100)), (106, Some(100)), (94, Some(100))].map(|(at, was)| written_at(at, was)), [100, 100, 100, 106, 94]);
    }

    #[test]
    fn a_copy_that_an_older_build_read_is_asked_for_again() {
        let dir = std::env::temp_dir().join(format!("chief-view-kept-{}", std::process::id()));
        fs::create_dir_all(dir.join("machines")).unwrap();
        for by in [&*pick::tables(), "older"] {
            let known = Known { name: by.into(), url: "https://a".into(), document: Some(Document::default()), etag: Some("a".into()), read_by: by.into(), ..Known::default() };
            fs::write(dir.join("machines").join(by), serde_json::to_vec(&known).unwrap()).unwrap();
        }
        let host = Host::new(dir.clone());
        let etag = |name: &str| lock(&host.machines)[name].etag.clone();
        assert_eq!((etag(&pick::tables()), etag("older")), (Some("a".into()), None));
        // At another address it is another machine, until that one answers.
        let held = |url: &str| {
            let config = Config { machines: vec![Machine { name: "older".into(), url: url.into() }], ..Config::default() };
            host.sources(&config)[0].document.is_some()
        };
        assert_eq!((held("https://a"), held("https://b")), (true, false));
        fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn a_snapshot_stays_fresh_though_nothing_in_it_is_new() {
        let mut known = Known::default();
        known.hear((Some((Some("a".into()), Document::default())), Some(5)), 1000);
        known.hear((None, Some(10)), 1600);
        assert_eq!((known.document.as_ref().unwrap().snapshot_at, known.heard_at), (Some(1590), Some(1600)));
        // One that says no age is not taken for as fresh as the last.
        known.hear((None, None), 1700);
        assert_eq!(known.document.unwrap().snapshot_at, None);
    }

    #[test]
    fn a_copy_is_written_only_when_it_says_something_new() {
        let due = |live, news, heard, since| Saved { at: 1000, heard: Some(1000), news }.is_due(live, heard, 1000 + since);
        assert!(due(true, true, Some(1300), KEEP_NEWS), "news");
        assert!(!due(true, true, Some(1030), 30), "news again, at once");
        assert!(!due(true, false, Some(1300), KEEP_NEWS), "the same again");
        assert!(due(true, false, Some(1900), KEEP_EVERY), "it is a while ago");
        assert!(!due(false, true, Some(1030), 30), "it comes and goes");
        assert!(due(false, false, Some(1030), KEEP_QUIET), "it went quiet soon after it was written");
        assert!(!due(false, false, Some(1000), KEEP_EVERY), "still quiet");
        assert!(!due(false, false, None, KEEP_EVERY), "nothing was ever heard");
        assert!(due(true, true, Some(1300), -900), "the clock was ahead");
        let mut saved = Saved::default();
        saved.wrote(Some(5), 9);
        assert!(!saved.is_due(false, Some(5), 900));
    }
}
