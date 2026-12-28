//! `~/.chief-view/config.json`, read again for every request, so an edit needs no restart.

use std::collections::{BTreeMap, HashSet};
use std::fs;
use std::io;
use std::path::{Path, PathBuf};

use serde::Deserialize;

/// The name the copies read from GitHub go by, beside the machines' own.
pub const GITHUB: &str = "GitHub";

/// Nothing leaves a machine, and nobody may read, until something is listed here.
#[derive(Clone, Debug, Default, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub struct Config {
    /// The repos this machine shows, as absolute paths.
    pub repos: Vec<PathBuf>,
    /// chief's own snapshot, when it is not where chief's desktop app writes it.
    pub snapshot: Option<PathBuf>,
    /// The devices that may ask for them, by Tailscale node id.
    pub hosts: Vec<String>,
    /// On the host: who may read which repos, by Tailscale login.
    pub readers: BTreeMap<String, Vec<String>>,
    /// On the host: the repos to read from GitHub, as `owner/name`.
    pub github: Vec<String>,
    /// On the host: the other machines to ask.
    pub machines: Vec<Machine>,
}

#[derive(Clone, Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Machine {
    pub name: String,
    pub url: String,
}

impl Config {
    /// Read `config.json` in `dir`. A missing one is an empty one.
    pub fn load(dir: &Path) -> Result<Config, String> {
        let text = match fs::read_to_string(dir.join("config.json")) {
            Ok(text) => text,
            Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(Config::default()),
            Err(e) => return Err(format!("config.json could not be read: {e}")),
        };
        Config::parse(&text).map_err(|e| format!("config.json: {e}"))
    }

    pub fn parse(text: &str) -> Result<Config, String> {
        let mut config: Config = serde_json::from_str(text).map_err(|e| e.to_string())?;
        if let Some(path) = config.repos.iter().chain(&config.snapshot).find(|p| !p.is_absolute()) {
            return Err(format!("{} is not an absolute path", path.display()));
        }
        let mut names = HashSet::from([GITHUB.to_lowercase()]);
        for Machine { name, url } in &config.machines {
            if name.is_empty() || name.contains('/') || !names.insert(name.to_lowercase()) {
                return Err(format!("the machine name {name:?} is empty, holds a /, or is taken"));
            }
            if !is_https_origin(url) {
                return Err(format!("{url:?} is not an address like https://laptop.tail1234.ts.net:8443"));
            }
        }
        let mut names = HashSet::new();
        for repo in &config.github {
            if !names.insert(repo.to_lowercase()) {
                return Err(format!("{repo:?} is listed twice"));
            }
            let plain = |part: &str| {
                !part.is_empty()
                    && !part.starts_with('.')
                    && part.bytes().all(|b| b.is_ascii_alphanumeric() || b"-_.".contains(&b))
            };
            if !repo.split_once('/').is_some_and(|(owner, name)| plain(owner) && plain(name)) {
                return Err(format!("{repo:?} is not owner/name"));
            }
        }
        for keys in config.readers.values_mut() {
            keys.iter_mut().for_each(|k| *k = k.to_lowercase());
        }
        config.readers = config.readers.into_iter().map(|(who, keys)| (who.to_lowercase(), keys)).collect();
        Ok(config)
    }

    /// The repos `login` may read, or `None` for someone who is not a reader.
    pub fn may_read(&self, login: &str) -> Option<&[String]> {
        self.readers.get(&login.to_lowercase()).map(Vec::as_slice)
    }
}

/// `https://`, a host name and maybe a port: it becomes an argument to `curl`.
fn is_https_origin(url: &str) -> bool {
    let Some(rest) = url.strip_prefix("https://") else { return false };
    let (host, port) = rest.split_once(':').unwrap_or((rest, "443"));
    host.starts_with(|c: char| c.is_ascii_alphanumeric())
        && host.bytes().all(|b| b.is_ascii_alphanumeric() || b"-.".contains(&b))
        && port.parse::<u16>().is_ok_and(|p| p > 0)
        && port.bytes().all(|b| b.is_ascii_digit())
}

/// Replace `path` whole, readable by its owner alone.
pub fn write_private(path: &Path, bytes: &[u8]) -> io::Result<()> {
    if let Some(dir) = path.parent() {
        make_private_dir(dir)?;
    }
    let new = path.with_extension("new");
    let _ = fs::remove_file(&new);
    let mut open = fs::OpenOptions::new();
    open.write(true).create_new(true);
    #[cfg(unix)]
    std::os::unix::fs::OpenOptionsExt::mode(&mut open, 0o600);
    let mut file = open.open(&new)?;
    io::Write::write_all(&mut file, bytes)?;
    file.sync_all()?;
    drop(file);
    fs::rename(&new, path)
}

pub fn make_private_dir(dir: &Path) -> io::Result<()> {
    let mut make = fs::DirBuilder::new();
    make.recursive(true);
    #[cfg(unix)]
    std::os::unix::fs::DirBuilderExt::mode(&mut make, 0o700);
    make.create(dir)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn nothing_is_shown_to_anyone_by_default() {
        let none = Config::load(Path::new("/nonexistent")).unwrap();
        assert!(none.repos.is_empty() && none.hosts.is_empty() && none.readers.is_empty() && none.machines.is_empty());
        assert_eq!(none.may_read("a@b.c"), None);
        assert_eq!(none.may_read(""), None);
    }

    /// People copy these.
    #[test]
    fn the_examples_are_accepted() {
        let page = include_str!("../page/view.js");
        let examples: Vec<&str> = page.split("h(\"pre\", {}, '").skip(1).map(|e| e.split('\'').next().unwrap()).collect();
        assert_eq!(examples.len(), 2);
        for example in examples {
            assert_eq!(Config::parse(&example.replace("\\n", "\n")).unwrap().repos.len(), 1, "{example}");
        }
        let guide = include_str!("../../../docs/guides/chief-view.md");
        let examples: Vec<&str> = guide.split("```json\n").skip(1).map(|e| e.split("```").next().unwrap()).collect();
        assert!(!examples.is_empty());
        for example in examples {
            assert!(Config::parse(example).is_ok(), "{example}: {:?}", Config::parse(example).err());
        }
    }

    #[test]
    fn readers_are_matched_whatever_their_case() {
        let c = Config::parse(r#"{"readers":{"Me@Example.com":["GitHub.com/me/Alpha"]}}"#).unwrap();
        assert_eq!(c.may_read("me@example.COM").unwrap(), ["github.com/me/alpha"]);
        assert_eq!(c.may_read("you@example.com"), None);
    }

    #[test]
    fn a_mistake_is_named() {
        for (text, says) in [
            (r#"{"repo":[]}"#, "unknown field"),
            (r#"{"repos":["alpha"]}"#, "absolute"),
            (r#"{"snapshot":"~/snapshot.json"}"#, "absolute"),
            (r#"{"machines":[{"name":"github","url":"https://a:1"}]}"#, "taken"),
            (r#"{"machines":[{"name":"a/b","url":"https://a:1"}]}"#, "holds a /"),
            (r#"{"machines":[{"name":"a","url":"https://a"},{"name":"A","url":"https://b"}]}"#, "taken"),
            (r#"{"machines":[{"name":"a","url":"http://a"}]}"#, "not an address"),
            (r#"{"machines":[{"name":"a","url":"https://a/x"}]}"#, "not an address"),
            (r#"{"machines":[{"name":"a","url":"https://a@b"}]}"#, "not an address"),
            (r#"{"machines":[{"name":"a","url":"https://a:+80"}]}"#, "not an address"),
            (r#"{"machines":[{"name":"a","url":"https://-a"}]}"#, "not an address"),
            (r#"{"github":["me/a","Me/A"]}"#, "twice"),
            (r#"{"github":["me"]}"#, "owner/name"),
            (r#"{"github":["me/../x"]}"#, "owner/name"),
            (r#"{"github":["me/.."]}"#, "owner/name"),
            (r#"{"github":["me/a?b"]}"#, "owner/name"),
        ] {
            let e = Config::parse(text).unwrap_err();
            assert!(e.contains(says), "{text}: {e}");
        }
        assert!(Config::parse(r#"{"machines":[{"name":"a","url":"https://a.tail1.ts.net:8443"}],"github":["me/a.b"]}"#).is_ok());
    }
}
