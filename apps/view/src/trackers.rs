//! Every copy of a repo's tracker: the folder's own, and one per branch that differs.
//!
//! Git is only ever asked to read. The commands used here run none of a repo's own
//! hooks or helpers, take no lock, and cannot use the network.

use std::collections::BTreeMap;
use std::fs;
use std::io::Read;
use std::path::{Path, PathBuf};
use std::time::Duration;

use serde_json::{Map, Value};

use crate::machine::{Copy, Repo};
use crate::pick;
use crate::proc::{Program, Run};

const FILE: &str = ".github/roadmap/roadmap.json";
/// Larger than any tracker written so far by a factor of twenty.
pub const MAX_TRACKER: usize = 1 << 20;
/// Copies sent besides the default branch's and the folder's.
pub const OTHER_COPIES: usize = 20;
/// Branches looked at, newest commit first.
pub const BRANCHES: usize = 1000;
/// Different versions of the file read out of git, and their size together. More than
/// are sent, because two can turn out the same once the other fields are gone.
const VERSIONS: usize = 2 * OTHER_COPIES;
const BATCH: usize = 8 << 20;
/// What the trackers of one repo may weigh together, besides those that are always kept.
pub const HELD: usize = 32 << 20;

fn git(repo: &Path, args: &[&str], stdin: String, bytes: usize) -> Result<Vec<u8>, String> {
    let repo = repo.to_str().ok_or("its path is not UTF-8")?;
    let env = [
        ("GIT_OPTIONAL_LOCKS", "0".to_string()),
        ("GIT_NO_LAZY_FETCH", "1".into()),
        ("GIT_ALLOW_PROTOCOL", String::new()),
        ("GIT_TERMINAL_PROMPT", "0".into()),
        // Without this a folder that is not a repo reads the one around it.
        ("GIT_CEILING_DIRECTORIES", Path::new(repo).parent().map_or_else(String::new, |p| p.display().to_string())),
    ];
    let args = [&["--no-pager", "-C", repo], args].concat();
    let time = Duration::from_secs(5);
    Run { program: Program::Git, args: &args, env: &env, stdin: stdin.into_bytes(), time, bytes }.output()
}

struct Branch {
    /// `main`, or `origin/main` for the remote's.
    name: String,
    at: i64,
    checked_out: bool,
}

/// The folder of the repo that `folder` is a worktree of, by git's own two-way link: the
/// worktree names its repo, and the repo's entry for it names the worktree. A folder
/// that was a worktree once, and is another repo now, has no such pair.
pub fn worktree_of(folder: &Path) -> Option<PathBuf> {
    let read = |path: &Path| {
        let mut text = String::new();
        fs::metadata(path).ok().filter(|m| m.is_file())?;
        fs::File::open(path).ok()?.take(8192).read_to_string(&mut text).ok()?;
        Some(text)
    };
    let link = read(&folder.join(".git"))?;
    let entry = folder.join(link.strip_prefix("gitdir:")?.trim());
    let back = entry.join(read(&entry.join("gitdir"))?.trim());
    if fs::canonicalize(back).ok()? != fs::canonicalize(folder.join(".git")).ok()? {
        return None;
    }
    // <repo>/.git/worktrees/<name>
    let git = fs::canonicalize(entry).ok()?.parent()?.parent()?.to_path_buf();
    Some(if git.file_name()? == ".git" { git.parent()?.to_path_buf() } else { git })
}

/// Where the git folder of `repo` is, when that is not `.git` in it.
pub fn git_elsewhere(repo: &Path) -> Option<PathBuf> {
    let git = repo.join(".git");
    fs::metadata(&git).ok().filter(|m| m.is_file() && m.len() < 8192)?;
    let to = fs::read_to_string(git).ok()?;
    fs::canonicalize(repo.join(to.strip_prefix("gitdir:")?.trim())).ok()
}

/// What `repo` has to show. `Err` names no path.
pub fn collect(repo: &Path, folder: &str) -> Result<Repo, String> {
    if !repo.is_dir() {
        return Err("there is no such folder on this machine".into());
    }
    let refs = git(
        repo,
        &[
            "for-each-ref",
            "--sort=-committerdate",
            "--format=%(refname) %(committerdate:unix) %(HEAD) %(symref)",
            "refs/heads",
            "refs/remotes/origin",
        ],
        String::new(),
        16 << 20,
    )?;
    let refs = String::from_utf8_lossy(&refs);
    let mut default = None;
    let mut branches = Vec::new();
    for line in refs.lines() {
        let mut words = line.split(' ');
        let (Some(name), Some(at)) = (words.next(), words.next()) else { continue };
        let short = |r: &str| r.strip_prefix("refs/heads/").or(r.strip_prefix("refs/remotes/")).map(str::to_string);
        if name == "refs/remotes/origin/HEAD" {
            default = words.next_back().and_then(|to| to.strip_prefix("refs/remotes/origin/")).map(str::to_string);
        } else if let Some(name) = short(name) {
            branches.push(Branch { name, at: at.parse().unwrap_or(0), checked_out: words.next() == Some("*") });
        }
    }
    let has = |name: &str| branches.iter().any(|b| b.name == name || b.name.strip_prefix("origin/") == Some(name));
    let default = default.or_else(|| ["main", "master"].into_iter().find(|n| has(n)).map(str::to_string));
    let is_default = |name: &str| default.as_deref().is_some_and(|d| name.strip_prefix("origin/").unwrap_or(name) == d);
    // The default branch first, or a thousand newer ones could hide it.
    branches.sort_by_key(|b| !is_default(&b.name));
    let mut unseen = branches.len().saturating_sub(BRANCHES);
    branches.truncate(BRANCHES);

    // One blob is one version of the file, whichever branches hold it.
    let full = |b: &Branch| if b.name.starts_with("origin/") { format!("refs/remotes/{}", b.name) } else { format!("refs/heads/{}", b.name) };
    let asked: String = branches.iter().map(|b| format!("{}:{FILE}\n", full(b))).collect();
    let check = |asked: String| git(repo, &["cat-file", "--batch-check=%(objecttype) %(objectname) %(objectsize)"], asked, 1 << 20);
    let mut answer = Vec::new();
    if let Ok(all) = check(asked) {
        answer = String::from_utf8_lossy(&all).lines().map(str::to_string).collect();
    } else {
        // In a partial clone one file that was never fetched stops the whole answer.
        // The default branch and the newest others are asked about one by one.
        unseen += branches.len().saturating_sub(OTHER_COPIES);
        branches.truncate(OTHER_COPIES);
        for branch in &branches {
            let one = check(format!("{}:{FILE}\n", full(branch)));
            answer.push(one.map_or("unfetched".into(), |a| String::from_utf8_lossy(&a).trim().to_string()));
        }
    }
    // Newer gits call a file that was never fetched "missing", as they do one that is not there.
    let missing: Vec<usize> = (0..answer.len()).filter(|i| answer[*i].ends_with(" missing")).collect();
    if !missing.is_empty() && git(repo, &["config", "--get", "remote.origin.promisor"], String::new(), 1 << 10).is_ok_and(|v| v.trim_ascii() == b"true") {
        let refs: Vec<String> = missing.iter().map(|i| full(&branches[*i])).collect();
        for (i, listed) in missing.iter().zip(listed(repo, &refs)) {
            if listed {
                answer[*i] = "unfetched".into();
            }
        }
    }
    let mut blobs: BTreeMap<String, Vec<&Branch>> = BTreeMap::new();
    let mut order = Vec::new();
    let mut unreadable = Vec::new();
    let mut total = 0;
    for (line, branch) in answer.iter().zip(&branches) {
        let words: Vec<&str> = line.split(' ').collect();
        match words[..] {
            ["blob", oid, size] if size.parse().is_ok_and(|s: usize| s <= MAX_TRACKER) => {
                // The default branch comes first here, and then the newest commits.
                let bytes = size.parse::<usize>().unwrap_or(0) + 100;
                let known = blobs.contains_key(oid);
                if known || blobs.len() < VERSIONS && total + bytes <= BATCH {
                    if !known {
                        total += bytes;
                        order.push(oid);
                    }
                    blobs.entry(oid.to_string()).or_default().push(branch);
                } else {
                    unseen += 1;
                }
            }
            ["blob", ..] | ["unfetched"] => unreadable.push(branch.name.clone()),
            _ => {} // this branch has no tracker
        }
    }

    // Keyed by content, because a blob that differs only in fields that are not
    // carried is the same copy.
    let mut copies: BTreeMap<String, Copy> = BTreeMap::new();
    let mut add = |tracker: Map<String, Value>, held_by: &[&Branch], working_tree: bool| {
        let key = Value::Object(tracker.clone()).to_string();
        let copy = copies.entry(key).or_insert_with(|| Copy { tracker, ..Copy::default() });
        for branch in held_by {
            copy.branches.push(branch.name.clone());
            copy.default |= is_default(&branch.name);
            copy.committed_at = copy.committed_at.max(Some(branch.at));
        }
        copy.working_tree |= working_tree;
    };
    let asked: String = order.iter().map(|oid| format!("{oid}\n")).collect();
    let mut files = &git(repo, &["cat-file", "--batch"], asked, BATCH)?[..];
    let mut held = 0;
    while let Some(end) = files.iter().position(|b| *b == b'\n') {
        let head = String::from_utf8_lossy(&files[..end]).into_owned();
        let words: Vec<&str> = head.split(' ').collect();
        let [oid, "blob", size] = words[..] else { return Err("git answered something unexpected".into()) };
        let size: usize = size.parse().map_err(|_| "git answered something unexpected")?;
        let (Some(file), Some(held_by)) = (files.get(end + 1..end + 1 + size), blobs.get(oid)) else { break };
        // The default branch and the newest are first.
        held += pick::cost(file).min(pick::HEAVIEST);
        match pick::tracker(file) {
            Some(_) if held > HELD && !held_by.iter().any(|b| is_default(&b.name)) => unseen += held_by.len(),
            Some(tracker) => add(tracker, held_by, false),
            None => unreadable.extend(held_by.iter().map(|b| b.name.clone())),
        }
        files = files.get(end + 2 + size..).unwrap_or_default();
    }
    match working_copy(repo) {
        Some(Some(tracker)) => {
            // Named by the branch that is checked out. An edit that is not committed
            // has no commit time.
            let on: Vec<&Branch> = branches.iter().filter(|b| b.checked_out).collect();
            let known = Value::Object(tracker.clone()).to_string();
            let committed = on.iter().any(|b| copies.get(&known).is_some_and(|c| c.branches.contains(&b.name)));
            let mut copy = copies.remove(&known).unwrap_or_else(|| Copy { tracker, ..Copy::default() });
            copy.working_tree = true;
            if !committed {
                copy.branches.splice(0..0, on.iter().map(|b| b.name.clone()));
            }
            copies.insert(known, copy);
        }
        Some(None) => unreadable.push("the folder itself".into()),
        None => {}
    }

    let mut copies: Vec<Copy> = copies.into_values().collect();
    copies.iter_mut().for_each(|c| c.branches.sort_by_key(|b| (b.starts_with("origin/"), b.clone())));
    let left_out = keep_newest(&mut copies, |c| c.committed_at) + unseen;
    unreadable.sort();
    unreadable.truncate(OTHER_COPIES);
    let origin = git(repo, &["config", "--get", "remote.origin.url"], String::new(), 1 << 16).ok();
    let origin = origin.and_then(|url| repo_key(String::from_utf8_lossy(&url).trim()));
    Ok(Repo { origin, folder: folder.into(), default_branch: default, copies, left_out, unreadable, ..Repo::default() })
}

/// Which of `refs` have the tracker by the folders above it, for files that could not
/// be read. Where a folder was not fetched either, the one above it is asked, and what
/// nothing can tell counts as there: better said to be unreadable than left out.
fn listed(repo: &Path, refs: &[String]) -> Vec<bool> {
    let mut found = vec![None; refs.len()];
    let mut path = FILE;
    while !path.is_empty() {
        let (folder, name) = path.rsplit_once('/').unwrap_or(("", path));
        let open: Vec<usize> = (0..refs.len()).filter(|i| found[*i].is_none()).collect();
        let asked: String = open.iter().map(|i| format!("{}:{folder}\n", refs[*i])).collect();
        let Ok(answer) = git(repo, &["cat-file", "--batch"], asked, BATCH) else { break };
        let mut rest = &answer[..];
        for i in open {
            let Some(end) = rest.iter().position(|b| *b == b'\n') else { break };
            let head = String::from_utf8_lossy(&rest[..end]).into_owned();
            rest = &rest[end + 1..];
            if let [_, kind, size] = head.split(' ').collect::<Vec<_>>()[..] {
                let Some(body) = size.parse().ok().and_then(|n: usize| rest.get(..n)) else { break };
                // An entry is its mode, a space, its name, a zero and its id.
                let entry = format!(" {name}\0");
                found[i] = Some(kind == "tree" && body.windows(entry.len()).any(|w| w == entry.as_bytes()));
                rest = rest.get(body.len() + 1..).unwrap_or_default();
            }
        }
        path = folder;
    }
    found.into_iter().map(|f| f.unwrap_or(true)).collect()
}

/// Keep the default branch's copies, the folder's, and the newest of the others by
/// `age`, as far as there is room. Returns how many went.
pub fn keep_newest<K: Ord>(copies: &mut Vec<Copy>, age: impl Fn(&Copy) -> K) -> usize {
    let before = copies.len();
    copies.sort_by_key(|c| (std::cmp::Reverse(c.default || c.working_tree), std::cmp::Reverse(age(c)), c.branches.clone()));
    let always = copies.iter().filter(|c| c.default || c.working_tree).count();
    copies.truncate(always + OTHER_COPIES);
    let mut held = 0;
    let fit = copies[always..].iter().take_while(|c| {
        held += pick::cost(&serde_json::to_vec(&c.tracker).unwrap_or_default());
        held <= HELD
    });
    let fit = fit.count();
    copies.truncate(always + fit);
    before - copies.len()
}

/// The file as it stands: `None` when there is none, `Some(None)` when it cannot be
/// read. A link is not followed, because it could name any file on the machine.
fn working_copy(repo: &Path) -> Option<Option<Map<String, Value>>> {
    let mut path = repo.to_path_buf();
    for part in FILE.split('/') {
        path.push(part);
        if fs::symlink_metadata(&path).ok()?.file_type().is_symlink() {
            return Some(None);
        }
    }
    // A pipe would never end.
    if !fs::metadata(&path).ok()?.is_file() {
        return Some(None);
    }
    let mut file = Vec::new();
    let read = fs::File::open(&path).and_then(|f| f.take(MAX_TRACKER as u64 + 1).read_to_end(&mut file));
    Some(read.ok().filter(|_| file.len() <= MAX_TRACKER).and_then(|_| pick::tracker(&file)))
}

/// `host/owner/name` in lower case, from any way of writing a remote, or `None` for
/// one that is a folder. A user name, a token and a port are not part of it. It has
/// three parts or more, so it is never the `machine/folder` of a repo with no origin.
pub fn repo_key(url: &str) -> Option<String> {
    let rest = match url.split_once("://") {
        Some(("https" | "http" | "ssh" | "git", rest)) => rest.to_string(),
        Some(_) => return None,
        // git@github.com:me/alpha.git, unless a / comes before the colon.
        None => {
            let (host, path) = url.split_once(':').filter(|(host, _)| !host.contains('/') && host.len() > 1)?;
            format!("{host}/{path}")
        }
    };
    let (host, path) = rest.split_once('/')?;
    let host = host.rsplit('@').next()?.split(':').next()?;
    let path = path.split(['?', '#']).next()?.trim_matches('/');
    let path = path.strip_suffix(".git").unwrap_or(path);
    let plain = |part: &str| {
        !part.is_empty()
            && !part.starts_with('.')
            && part.bytes().all(|b| b.is_ascii_alphanumeric() || b"-_.~+".contains(&b))
    };
    (plain(host) && path.contains('/') && path.split('/').all(plain)).then(|| format!("{host}/{path}").to_lowercase())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_remote_is_one_key_however_it_is_written() {
        for url in [
            "https://github.com/Me/Alpha.git",
            "https://user:ghp_token@github.com/me/alpha",
            "https://a@b@github.com/me/alpha",
            "https://github.com:443/me/alpha/",
            "git@github.com:me/alpha.git",
            "github.com:me/alpha",
            "ssh://git@github.com:22/me/alpha.git",
            "git://GitHub.com/me/alpha",
            "https://github.com/me/alpha?token=x",
        ] {
            assert_eq!(repo_key(url).as_deref(), Some("github.com/me/alpha"), "{url}");
        }
        assert_eq!(repo_key("https://gitlab.com/a/b/c.git").as_deref(), Some("gitlab.com/a/b/c"));
        for url in ["", "/srv/alpha.git", "../alpha", "file:///srv/alpha", "C:\\alpha", "./a:b", "https://github.com", "https://github.com/", "x::y/z", "mini:gamma.git", "git@h:../a", "https://h/a//b"] {
            assert_eq!(repo_key(url), None, "{url}");
        }
    }

    #[test]
    fn the_default_branch_and_the_folder_are_always_kept() {
        let copy = |n: i64, default, working_tree| Copy {
            branches: vec![format!("b{n}")],
            default,
            working_tree,
            committed_at: Some(n),
            ..Copy::default()
        };
        let mut copies: Vec<Copy> = (10..40).map(|n| copy(n, false, false)).collect();
        copies.push(copy(1, true, false));
        copies.push(copy(2, false, true));
        assert_eq!(keep_newest(&mut copies, |c| c.committed_at), 10);
        let kept: Vec<i64> = copies.iter().filter_map(|c| c.committed_at).collect();
        assert_eq!(kept, [vec![2, 1], (20..40).rev().collect()].concat());
    }
}
