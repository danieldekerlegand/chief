//! The trackers on GitHub, read through its REST API.

use std::collections::{BTreeMap, HashMap, HashSet};
use std::fs;
use std::path::Path;
use std::sync::Arc;

use chief_net::sha256;
use serde::de::DeserializeOwned;
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};

use crate::host::Saved;
use crate::join::Source;
use crate::machine::{Copy, Document, Repo};
use crate::{clock, config, fetch, machine, pick, trackers};

const API: &str = "https://api.github.com";
const PAGE: usize = 100;
const PAGES: usize = 5;
/// Files read in one round. GitHub allows a token 5,000 requests an hour.
const FILES_A_ROUND: usize = 60;

/// A tracker, once read, by the commit it is in.
enum File {
    None,
    Unreadable,
    /// With a name for what it says: many commits hold the same one.
    Read(String, Arc<Map<String, Value>>),
    /// Older than the ones that are kept.
    Older,
}

/// What is left to read in one round. The rest waits for the next.
struct Left {
    files: usize,
    weight: usize,
}

fn name_of(tracker: &Map<String, Value>) -> String {
    sha256::hex(&serde_json::to_vec(tracker).unwrap_or_default())
}

#[derive(Default)]
pub struct Github {
    /// The last answer from each address, for asking "has this changed?".
    answers: HashMap<String, (String, Vec<u8>)>,
    files: HashMap<(String, String), File>,
    /// GitHub said to wait until then.
    wait_until: i64,
    saved: Saved,
}

/// The copy on disk.
#[derive(Serialize, Deserialize)]
struct Kept {
    heard_at: Option<i64>,
    document: Document,
}

#[derive(Deserialize)]
struct About {
    default_branch: String,
}

#[derive(Deserialize)]
struct Branch {
    name: String,
    commit: Commit,
}

#[derive(Deserialize)]
struct Commit {
    sha: String,
}

const KEPT: &str = "github.json";

impl Github {
    /// What was read before the last restart.
    pub fn load(dir: &Path) -> Source {
        let Some(kept) = fs::read(dir.join(KEPT)).ok().and_then(|b| serde_json::from_slice::<Kept>(&b).ok()) else { return Source::default() };
        Source { heard_at: kept.heard_at, document: Some(machine::rebuilt(kept.document)), ..Source::default() }
    }

    /// Nothing is read from GitHub any more.
    pub fn forget(dir: &Path) {
        let _ = fs::remove_file(dir.join(KEPT));
    }

    /// Ask about each of `repos`. One that fails keeps its last copy, with a note.
    pub fn round(&mut self, dir: &Path, repos: &[String], before: Source) -> Source {
        let mut after = Source { name: before.name.clone(), heard_at: before.heard_at, ..Source::default() };
        let old = before.document.clone().unwrap_or_default();
        let mut doc = Document {
            schema_version: machine::VERSION.into(),
            program: crate::VERSION.into(),
            ..Document::default()
        };
        let token = token(dir);
        let now = clock::now();
        if now < self.wait_until {
            after.problem = Some(format!("GitHub asked to wait {} min", (self.wait_until - now) / 60 + 1));
        } else if let Err(e) = &token {
            after.problem = Some(e.clone());
        }
        let mut left = Left { files: FILES_A_ROUND, weight: trackers::HELD + pick::HEAVIEST };
        for name in repos {
            let key = format!("github.com/{}", name.to_lowercase());
            let kept = old.repos.iter().find(|r| r.origin.as_deref() == Some(&key)).cloned();
            let unread = Repo { origin: Some(key.clone()), folder: name.clone(), ..Repo::default() };
            let asked = match (&after.problem, &token) {
                // Told to wait in the middle of a round: the rest wait too.
                (None, Ok(_)) if clock::now() < self.wait_until => Err("too many requests; it is asked again later".into()),
                (None, Ok(token)) => self.repo(name, &key, token, &mut left, kept.as_ref()),
                _ => {
                    doc.repos.push(kept.unwrap_or(unread));
                    continue;
                }
            };
            match asked {
                Ok((repo, note)) => {
                    after.live = true;
                    after.heard_at = Some(clock::now());
                    after.notes.extend(note.map(|n| (key, n)));
                    doc.repos.push(repo);
                }
                Err(e) => {
                    after.notes.insert(key, format!("GitHub: {e}"));
                    doc.repos.push(kept.unwrap_or(unread));
                }
            }
        }
        let listed: HashSet<&str> = repos.iter().map(String::as_str).collect();
        self.files.retain(|(repo, _), _| listed.contains(repo.as_str()));
        self.answers.retain(|url, _| {
            let of = url.strip_prefix(API).and_then(|u| u.strip_prefix("/repos/")).unwrap_or_default();
            listed.iter().any(|name| of.strip_prefix(name).is_some_and(|rest| rest.is_empty() || rest.starts_with('/')))
        });
        if after.problem.is_none() && !after.live {
            // One reason for all is not about any of them: a token runs out one day.
            let mut why: Vec<&String> = after.notes.values().collect();
            why.dedup();
            after.problem = Some(match why[..] {
                [one] => one.trim_start_matches("GitHub: ").into(),
                _ => "GitHub did not answer for any repo".into(),
            });
        }
        // As with a machine's.
        self.saved.news |= before.document.as_ref() != Some(&doc);
        if self.saved.is_due(after.live, after.heard_at, now) {
            self.saved.wrote(after.heard_at, now);
            let kept = Kept { heard_at: after.heard_at, document: doc.clone() };
            if let Err(e) = serde_json::to_vec(&kept).map_err(Into::into).and_then(|b| config::write_private(&dir.join(KEPT), &b)) {
                eprintln!("chief-view: could not keep the copy of GitHub's trackers: {e}");
            }
        }
        after.document = Some(doc);
        after
    }

    fn repo(&mut self, name: &str, key: &str, token: &str, left: &mut Left, kept: Option<&Repo>) -> Result<(Repo, Option<String>), String> {
        let about: About = self.ask(&format!("{API}/repos/{name}"), token)?;
        let mut branches: Vec<Branch> = Vec::new();
        let mut more = false;
        for page in 1..=PAGES {
            let mut read: Vec<Branch> = self.ask(&format!("{API}/repos/{name}/branches?per_page={PAGE}&page={page}"), token)?;
            more = read.len() >= PAGE;
            branches.append(&mut read);
            if !more {
                break;
            }
        }
        if more {
            let next: Vec<Branch> = self.ask(&format!("{API}/repos/{name}/branches?per_page={PAGE}&page={}", PAGES + 1), token)?;
            more = !next.is_empty();
        }
        if !branches.iter().any(|b| b.name == about.default_branch) && !branches.is_empty() {
            branches.push(self.ask(&format!("{API}/repos/{name}/branches/{}", escape(&about.default_branch)), token)?);
        }
        branches.sort_by_key(|b| b.name != about.default_branch);

        let mut copies: BTreeMap<String, Copy> = BTreeMap::new();
        let mut unreadable = Vec::new();
        // Branches that have to wait for another round, and those that failed in this one.
        let (mut waiting, mut failed) = (HashSet::new(), HashSet::new());
        for Branch { name: branch, commit } in &branches {
            let id = (name.to_string(), commit.sha.clone());
            if *branch == about.default_branch && matches!(self.files.get(&id), Some(File::Older)) {
                self.files.remove(&id);
            }
            if !self.files.contains_key(&id) {
                if left.files == 0 || left.weight < pick::HEAVIEST {
                    waiting.insert(branch);
                    continue;
                }
                if clock::now() < self.wait_until {
                    failed.insert(branch);
                    continue;
                }
                left.files -= 1;
                match self.file(name, &commit.sha, token, left) {
                    Ok(file) => self.files.insert(id.clone(), file),
                    Err(_) => {
                        failed.insert(branch);
                        continue;
                    }
                };
            }
            let (key, tracker) = match &self.files[&id] {
                File::None | File::Older => continue,
                File::Unreadable => {
                    unreadable.push(branch.clone());
                    continue;
                }
                File::Read(key, tracker) => (key, tracker),
            };
            let copy = copies.entry(key.clone());
            let copy = copy.or_insert_with(|| Copy { tracker: Map::clone(tracker), ..Copy::default() });
            copy.branches.push(branch.clone());
            copy.default |= *branch == about.default_branch;
        }
        let current: HashSet<&str> = branches.iter().map(|b| b.commit.sha.as_str()).collect();
        let mut went = false;
        self.files.retain(|(repo, sha), file| {
            let stays = repo != name || current.contains(sha.as_str());
            went |= !stays && matches!(file, File::Read(..));
            stays
        });

        // What was last read of those stays until they are read again.
        for old in kept.iter().flat_map(|r| &r.copies) {
            let held: Vec<String> = old.branches.iter().filter(|b| waiting.contains(b) || failed.contains(b)).cloned().collect();
            if !held.is_empty() {
                let copy = copies.entry(name_of(&old.tracker));
                let copy = copy.or_insert_with(|| Copy { tracker: old.tracker.clone(), ..Copy::default() });
                copy.default |= held.contains(&about.default_branch);
                copy.branches.extend(held);
            }
        }
        let mut copies: Vec<Copy> = copies.into_values().collect();
        copies.iter_mut().for_each(|c| c.branches.sort());
        // GitHub's list gives no commit times, so the trackers' own decide.
        let now = clock::now();
        let left_out = trackers::keep_newest(&mut copies, |c| {
            pick::text(&c.tracker, "updated").and_then(clock::parse).filter(|at| *at <= now + clock::SKEW)
        });
        // Of those that are left out only that they are is remembered. Once there is room
        // again they are read again.
        let shown: HashSet<String> = copies.iter().map(|c| name_of(&c.tracker)).collect();
        let others = copies.iter().filter(|c| !c.default).count();
        let room = went && left_out == 0 && others < trackers::OTHER_COPIES;
        let mut older = 0;
        self.files.retain(|(repo, _), file| {
            if repo != name {
                return true;
            }
            if matches!(file, File::Read(key, _) if !shown.contains(key)) {
                *file = File::Older;
            }
            older += usize::from(matches!(file, File::Older));
            !(room && matches!(file, File::Older))
        });
        unreadable.truncate(trackers::OTHER_COPIES);
        let mut notes = Vec::new();
        if !waiting.is_empty() {
            notes.push(format!("still to be read on GitHub: {} of its branches", waiting.len()));
        }
        if !failed.is_empty() {
            notes.push(format!("not read on GitHub just now: {} of its branches", failed.len()));
        }
        if more {
            notes.push(format!("only the first {} branches on GitHub are read", PAGE * PAGES));
        }
        let repo = Repo {
            origin: Some(key.into()),
            folder: name.split('/').next_back().unwrap_or(name).into(),
            default_branch: Some(about.default_branch),
            copies,
            left_out: older,
            unreadable,
            ..Repo::default()
        };
        Ok((repo, (!notes.is_empty()).then(|| notes.join("; "))))
    }

    fn file(&mut self, name: &str, sha: &str, token: &str, left: &mut Left) -> Result<File, String> {
        if sha.is_empty() || !sha.bytes().all(|b| b.is_ascii_hexdigit()) {
            return Err("it answered something unexpected".into());
        }
        let url = format!("{API}/repos/{name}/contents/.github/roadmap/roadmap.json?ref={sha}");
        let reply = match self.get(&url, "application/vnd.github.raw+json", token, None) {
            Err(e) if e == fetch::TOO_LONG => return Ok(File::Unreadable),
            reply => reply?,
        };
        if reply.status == 404 {
            return Ok(File::None);
        }
        let read = Some(&reply.body).filter(|b| b.len() <= trackers::MAX_TRACKER).and_then(|b| pick::tracker(b));
        let Some(tracker) = read else { return Ok(File::Unreadable) };
        left.weight = left.weight.saturating_sub(pick::cost(&reply.body));
        let key = name_of(&tracker);
        let same = self.files.values().find_map(|f| match f {
            File::Read(of, tracker) if *of == key => Some(Arc::clone(tracker)),
            _ => None,
        });
        Ok(File::Read(key, same.unwrap_or_else(|| Arc::new(tracker))))
    }

    /// Ask for JSON, or reuse the last answer when GitHub says that it still holds.
    fn ask<T: DeserializeOwned>(&mut self, url: &str, token: &str) -> Result<T, String> {
        let etag = self.answers.get(url).map(|(etag, _)| etag.clone());
        let reply = self.get(url, "application/vnd.github+json", token, etag.as_deref())?;
        let body = match reply.status {
            304 => self.answers.get(url).map(|(_, body)| body.clone()).unwrap_or_default(),
            404 => return Err("it shows no such repo to this token".into()),
            _ => reply.body,
        };
        let read = serde_json::from_slice(&body).map_err(|_| "it answered something unexpected")?;
        if let Some(etag) = reply.headers.get("etag") {
            self.answers.insert(url.into(), (etag.clone(), body));
        }
        Ok(read)
    }

    /// `Ok` is a 200, 304 or 404.
    fn get(&mut self, url: &str, accept: &str, token: &str, etag: Option<&str>) -> Result<fetch::Reply, String> {
        let bearer = format!("Bearer {token}");
        let mut headers = vec![
            ("Authorization", bearer.as_str()),
            ("Accept", accept),
            ("X-GitHub-Api-Version", "2022-11-28"),
            // GitHub refuses a request without one.
            ("User-Agent", "chief-view"),
        ];
        headers.extend(etag.map(|e| ("If-None-Match", e)));
        // Some networks reach the internet only through a proxy.
        let proxy = ["https_proxy", "HTTPS_PROXY"].into_iter().find_map(|k| std::env::var(k).ok());
        let env: Vec<(&str, String)> = proxy.map(|p| ("https_proxy", p)).into_iter().collect();
        let reply = fetch::get(url, &headers, &env)?;
        let number = |name: &str| reply.headers.get(name).and_then(|v| v.parse::<i64>().ok());
        match reply.status {
            200 | 304 | 404 => Ok(reply),
            401 => Err("it refused the token".into()),
            // Its second limit is told only in words.
            403 | 429 if reply.status == 429 || number("retry-after").is_some() || number("x-ratelimit-remaining") == Some(0)
                || String::from_utf8_lossy(&reply.body).contains("rate limit") => {
                let now = clock::now();
                let until = number("retry-after").map(|s| now + s).or(number("x-ratelimit-reset").filter(|_| number("x-ratelimit-remaining") == Some(0)));
                self.wait_until = until.unwrap_or(now + 60).clamp(now + 60, now + 3600);
                Err("too many requests; it is asked again later".into())
            }
            403 => Err("the token may not read this repo".into()),
            301 | 307 | 308 => Err("it was renamed or moved; put its new name in config.json".into()),
            status => Err(format!("it answered {status}")),
        }
    }
}

/// The token, which only its owner may be able to read.
fn token(dir: &Path) -> Result<String, String> {
    let path = dir.join("github-token");
    let about = fs::metadata(&path).map_err(|_| "there is no github-token file on the host")?;
    #[cfg(unix)]
    if std::os::unix::fs::PermissionsExt::mode(&about.permissions()) & 0o077 != 0 {
        return Err("others on the host can read its github-token file; run chmod 600 on it".into());
    }
    #[cfg(not(unix))]
    let _ = about;
    let token = fs::read_to_string(&path).map_err(|_| "the host's github-token file could not be read")?;
    let token = token.trim();
    if token.is_empty() || !token.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'_') {
        return Err("the host's github-token file does not hold a token".into());
    }
    Ok(token.into())
}

/// Percent-encode a branch name; its slashes stay.
fn escape(branch: &str) -> String {
    let safe = |b: u8| b.is_ascii_alphanumeric() || b"-_.~/".contains(&b);
    branch.bytes().map(|b| if safe(b) { (b as char).to_string() } else { format!("%{b:02X}") }).collect()
}
