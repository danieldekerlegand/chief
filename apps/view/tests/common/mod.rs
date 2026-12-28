//! A small tailnet on one machine: real `chief-view` processes and real git, with
//! stand-ins for `tailscale`, `curl` and GitHub.
#![allow(dead_code)] // each test file uses its own part

use std::fs;
use std::io::{Read, Write};
use std::net::{TcpListener, TcpStream};
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use serde_json::{json, Value};

/// The tailnet addresses `whois` knows.
pub const HOST_IP: &str = "100.64.0.1";
pub const ALICE_IP: &str = "100.64.0.2";
pub const BOB_IP: &str = "100.64.0.3";
pub const TAGGED_IP: &str = "100.64.0.4";

pub struct Lab {
    pub root: PathBuf,
}

/// One machine: a home folder and, once started, its `chief-view`.
pub struct Machine {
    pub name: String,
    pub home: PathBuf,
    pub port: u16,
    /// More of its environment.
    pub env: Vec<(&'static str, String)>,
    child: Option<Child>,
    bin: PathBuf,
}

pub fn which(name: &str) -> String {
    let path = std::env::var("PATH").unwrap();
    let found = path.split(':').map(|d| Path::new(d).join(name)).find(|p| p.is_file());
    found.unwrap_or_else(|| panic!("{name} is needed for this test")).display().to_string()
}

pub fn script(path: &Path, text: &str) {
    fs::write(path, format!("#!/bin/sh\n{text}")).unwrap();
    fs::set_permissions(path, fs::Permissions::from_mode(0o755)).unwrap();
}

impl Lab {
    pub fn new(tag: &str) -> Lab {
        static N: AtomicUsize = AtomicUsize::new(0);
        let n = N.fetch_add(1, Ordering::SeqCst);
        let root = std::env::temp_dir().join(format!("chief-view-{tag}-{}-{n}", std::process::id()));
        for dir in ["bin", "whois", "ports", "github"] {
            fs::create_dir_all(root.join(dir)).unwrap();
        }
        let r = root.display();
        let bin = root.join("bin");
        let log = |name: &str| format!("echo \"{name} $*\" >> {r}/started.log\n");

        script(&bin.join("git"), &format!("{}env | grep ^GIT_ >> {r}/git.env\nexec {} \"$@\"\n", log("git"), which("git")));
        script(
            &bin.join("tailscale"),
            &format!(
                "{}case \"$1\" in\n  status) exec {cat} \"$HOME/../$({base} \"$HOME\").status\" ;;\n  whois) exec {cat} \"{r}/whois/$3\" ;;\nesac\nexit 1\n",
                log("tailscale"), cat = which("cat"), base = which("basename"),
            ),
        );
        // `https://<name>.test:8443` is that machine's own port, reached as the host's
        // address; api.github.com is a folder of files.
        script(
            &bin.join("curl"),
            &format!(
                r#"{log}
in={r}/stdin.$$
{cat} > $in
for url; do :; done
case "$url" in
  https://api.github.com/*)
    grep -q 'Authorization: Bearer token_abc' $in || {{ printf 'HTTP/2 401 \r\n\r\n'; exit 0; }}
    file="{r}/github/$(printf %s "${{url#https://api.github.com/}}" | {tr} '/?&=' '____')"
    echo "$url" >> {r}/github.log
    {cat} $in >> {r}/github.asked
    [ -f "$file.whole" ] && exec {cat} "$file.whole"
    [ -f "$file" ] || {{ printf 'HTTP/2 404 \r\n\r\n'; exit 0; }}
    sum="$({cksum} < "$file" | {tr} ' ' -)"; etag="\"$sum\""
    if grep -F "If-None-Match: " $in | grep -qF "$sum"; then printf 'HTTP/2 304 \r\netag: %s\r\n\r\n' "$etag"; exit 0; fi
    printf 'HTTP/2 200 \r\netag: %s\r\n\r\n' "$etag"; exec {cat} "$file" ;;
  https://*.test:8443/*)
    name="${{url#https://}}"; path="${{name#*/}}"; name="${{name%%.test*}}"
    [ -f {r}/answer.$name ] && exec {cat} {r}/answer.$name
    exec {curl} -q -s -i --noproxy '*' --max-time 10 --config $in -H 'X-Forwarded-For: {HOST_IP}' "http://127.0.0.1:$({cat} {r}/ports/$name)/$path" ;;
esac
exit 6
"#,
                log = log("curl"), cat = which("cat"), tr = which("tr"), cksum = which("cksum"), curl = which("curl"),
            )
            .replace("grep ", &format!("{} ", which("grep"))),
        );
        for other in ["chief", "claude", "codex", "sh", "bash", "ssh", "node", "gh"] {
            script(&bin.join(other), &log(other));
        }
        // PATH holds only these, so `env` and `grep` have to be found by path.
        let git = fs::read_to_string(bin.join("git")).unwrap();
        fs::write(bin.join("git"), git.replace("env | grep", &format!("{} | {}", which("env"), which("grep")))).unwrap();

        let lab = Lab { root };
        lab.device(HOST_IP, "nHOST", "mini", "alice@example.com", false);
        lab.device(ALICE_IP, "nPHONE", "phone", "alice@example.com", false);
        lab.device(BOB_IP, "nBOB", "bobs", "bob@example.com", false);
        lab.device(TAGGED_IP, "nTAG", "server", "tagged-devices", true);
        lab
    }

    pub fn device(&self, ip: &str, id: &str, name: &str, login: &str, tagged: bool) {
        let tags = if tagged { json!(["tag:view"]) } else { Value::Null };
        let who = json!({
            "Node": { "StableID": id, "Name": format!("{name}.tail1.ts.net."), "Tags": tags },
            "UserProfile": { "LoginName": login },
        });
        fs::write(self.root.join("whois").join(ip), who.to_string()).unwrap();
    }

    pub fn machine(&self, name: &str) -> Machine {
        let home = self.root.join("homes").join(name);
        fs::create_dir_all(home.join(".chief-view")).unwrap();
        let me = json!({ "Self": { "ID": format!("n-{name}"), "DNSName": format!("{name}.tail1.ts.net.") } });
        fs::write(self.root.join("homes").join(format!("{name}.status")), me.to_string()).unwrap();
        let port = free_port();
        fs::write(self.root.join("ports").join(name), port.to_string()).unwrap();
        Machine { name: name.into(), home, port, env: Vec::new(), child: None, bin: self.root.join("bin") }
    }

    /// What GitHub answers at `path`, for instance `repos/me/alpha`.
    pub fn github(&self, path: &str, body: &Value) {
        let file = path.replace(['/', '?', '&', '='], "_");
        fs::write(self.root.join("github").join(file), body.to_string()).unwrap();
    }

    /// The whole of what it answers there, whatever it was given before.
    pub fn github_whole(&self, path: &str, answer: &str) {
        let file = path.replace(['/', '?', '&', '='], "_");
        fs::write(self.root.join("github").join(file + ".whole"), answer).unwrap();
    }

    pub fn read(&self, file: &str) -> String {
        fs::read_to_string(self.root.join(file)).unwrap_or_default()
    }
}

/// A port that nothing has. Not one that the system hands out by itself: another test
/// could be given it before the program that it is meant for starts.
fn free_port() -> u16 {
    static N: AtomicUsize = AtomicUsize::new(0);
    loop {
        let n = std::process::id() as usize * 61 + N.fetch_add(1, Ordering::SeqCst);
        let port = 10_000 + (n % 22_000) as u16;
        if TcpListener::bind(("127.0.0.1", port)).is_ok() && port != 18_990 {
            return port;
        }
    }
}

impl Drop for Lab {
    fn drop(&mut self) {
        if !std::thread::panicking() {
            let _ = fs::remove_dir_all(&self.root);
        }
    }
}

impl Machine {
    /// Where chief's desktop app writes it on this system.
    pub fn snapshot(&self) -> PathBuf {
        let folder = if cfg!(target_os = "macos") { "Library/Application Support/Chief Observatory" } else { ".local/share/chief-observatory" };
        self.home.join(folder).join("snapshot.json")
    }

    pub fn config(&self, config: &Value) {
        fs::write(self.home.join(".chief-view/config.json"), config.to_string()).unwrap();
    }

    pub fn start(&mut self) {
        self.stop();
        let log = fs::File::create(self.home.with_extension("log")).unwrap();
        let child = Command::new(env!("CARGO_BIN_EXE_chief-view"))
            .env_clear()
            // It would send every git to another repo, if it got through.
            .env("GIT_DIR", "/nonexistent")
            .env("HOME", &self.home)
            .env("PATH", &self.bin)
            .envs(self.env.iter().cloned())
            .env("CHIEF_VIEW_ADDR", format!("127.0.0.1:{}", self.port))
            .stdin(Stdio::null())
            .stderr(log)
            .spawn()
            .unwrap();
        self.child = Some(child);
        wait_for("chief-view to answer", || TcpStream::connect(("127.0.0.1", self.port)).is_ok());
    }

    /// The most memory that it ever had, in MB.
    pub fn peak(&self) -> usize {
        let status = fs::read_to_string(format!("/proc/{}/status", self.child.as_ref().unwrap().id())).unwrap();
        let line = status.lines().find(|l| l.starts_with("VmHWM:")).unwrap();
        line.split_whitespace().nth(1).unwrap().parse::<usize>().unwrap() / 1024
    }

    pub fn stop(&mut self) {
        if let Some(mut child) = self.child.take() {
            let _ = child.kill();
            let _ = child.wait();
        }
    }

    /// Send `method path` as the device at `ip`, with `extra` header lines.
    pub fn send(&self, method: &str, path: &str, ip: &str, extra: &str) -> Reply {
        let mut stream = TcpStream::connect(("127.0.0.1", self.port)).unwrap();
        stream.set_read_timeout(Some(Duration::from_secs(20))).unwrap();
        let from = if ip.is_empty() { String::new() } else { format!("X-Forwarded-For: {ip}\r\n") };
        let host = if extra.starts_with("Host:") { "" } else { "Host: localhost\r\n" };
        write!(stream, "{method} {path} HTTP/1.1\r\n{host}{from}{extra}\r\n").unwrap();
        let mut answer = String::new();
        stream.read_to_string(&mut answer).unwrap();
        let (head, body) = answer.split_once("\r\n\r\n").unwrap_or_else(|| panic!("no answer: {answer:?}"));
        let status = head.split(' ').nth(1).unwrap().parse().unwrap();
        Reply { status, head: head.to_lowercase(), body: body.into() }
    }

    pub fn get(&self, path: &str, ip: &str) -> Reply {
        self.send("GET", path, ip, "")
    }

    /// The view as alice's phone sees it.
    pub fn view(&self) -> Value {
        let reply = self.get("/view", ALICE_IP);
        assert_eq!(reply.status, 200, "{}", reply.body);
        serde_json::from_str(&reply.body).unwrap()
    }
}

impl Drop for Machine {
    fn drop(&mut self) {
        self.stop();
    }
}

pub struct Reply {
    pub status: u16,
    pub head: String,
    pub body: String,
}

pub fn wait_for(what: &str, mut done: impl FnMut() -> bool) {
    let until = Instant::now() + Duration::from_secs(20);
    while !done() {
        assert!(Instant::now() < until, "waited 20 s for {what}");
        std::thread::sleep(Duration::from_millis(50));
    }
}

/// A repo with one commit on `main` that holds `tracker`.
pub fn repo(path: &Path, origin: Option<&str>, tracker: &Value) {
    fs::create_dir_all(path).unwrap();
    git(path, &["init", "-q", "-b", "main"]);
    if let Some(origin) = origin {
        git(path, &["remote", "add", "origin", origin]);
    }
    commit(path, tracker);
}

pub fn commit(repo: &Path, tracker: &Value) {
    write_tracker(repo, tracker);
    git(repo, &["add", "-A"]);
    git(repo, &["commit", "-qm", "tracker"]);
}

pub fn write_tracker(repo: &Path, tracker: &Value) {
    fs::create_dir_all(repo.join(".github/roadmap")).unwrap();
    fs::write(repo.join(".github/roadmap/roadmap.json"), tracker.to_string()).unwrap();
}

pub fn git(repo: &Path, args: &[&str]) {
    // Each commit is a second newer than the one before, however fast they are made.
    static N: AtomicUsize = AtomicUsize::new(0);
    let when = SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_secs() as usize - 50_000 + N.fetch_add(1, Ordering::SeqCst);
    let done = Command::new("git")
        .env("GIT_COMMITTER_DATE", format!("{when} +0000"))
        .args(["-c", "user.name=t", "-c", "user.email=t@example.com", "-c", "commit.gpgsign=false", "-C"])
        .arg(repo)
        .args(args)
        .output()
        .unwrap();
    assert!(done.status.success(), "git {args:?}: {}", String::from_utf8_lossy(&done.stderr));
}

/// The time `seconds` from now, as a tracker writes it.
pub fn at(seconds: i64) -> String {
    let now = SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_secs() as i64 + seconds;
    let (day, second) = (now.div_euclid(86_400), now.rem_euclid(86_400));
    // Days to a date (Howard Hinnant's civil_from_days).
    let z = day + 719_468;
    let of_era = z.rem_euclid(146_097);
    let y = (of_era - of_era / 1460 + of_era / 36_524 - of_era / 146_096) / 365;
    let of_year = of_era - (365 * y + y / 4 - y / 100);
    let m = (5 * of_year + 2) / 153;
    let (d, month) = (of_year - (153 * m + 2) / 5 + 1, if m < 10 { m + 3 } else { m - 9 });
    let year = y + z.div_euclid(146_097) * 400 + i64::from(month <= 2);
    format!("{year}-{month:02}-{d:02}T{:02}:{:02}:{:02}+00:00", second / 3600, second / 60 % 60, second % 60)
}

/// A tracker updated at `updated`, with one item and one row per `(id, time, stage)`.
pub fn tracker(updated: &str, title: &str, loops: &[(&str, &str, &str)]) -> Value {
    let rows: Vec<Value> = (loops.iter())
        .map(|(id, at, stage)| json!({ "id": id, "title": id, "status": "active", "stage": stage, "updatedAt": at }))
        .collect();
    json!({
        "schemaVersion": "chief.readme-tracker/v0", "title": title, "updated": updated,
        "items": [{ "id": "one", "title": title, "status": "todo" }], "loops": rows,
    })
}
