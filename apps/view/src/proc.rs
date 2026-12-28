//! The one place that starts a program, and the only three it can start.

use std::collections::BTreeSet;
use std::io::{self, Read, Write};
use std::process::{Command, Stdio};
use std::sync::{mpsc, Mutex};
use std::thread;
use std::time::{Duration, Instant};

/// Write a line to the log, unless it is there already: a machine that is off would
/// otherwise add one every 30 seconds.
pub fn log_once(line: &str) {
    static SAID: Mutex<BTreeSet<String>> = Mutex::new(BTreeSet::new());
    let mut said = SAID.lock().unwrap_or_else(|e| e.into_inner());
    if said.len() > 200 {
        said.clear();
    }
    if said.insert(line.to_string()) {
        eprintln!("chief-view: {line}");
    }
}

/// There is no way to name another one.
#[derive(Clone, Copy, Debug)]
pub enum Program {
    Git,
    Tailscale,
    Curl,
}

/// How to run one of them.
pub struct Run<'a> {
    pub program: Program,
    pub args: &'a [&'a str],
    /// Added to the environment, which otherwise holds only what [`INHERITED`] names.
    pub env: &'a [(&'a str, String)],
    pub stdin: Vec<u8>,
    pub time: Duration,
    pub bytes: usize,
}

/// Settings such as `GIT_DIR` or `CURL_HOME` would change what the fixed arguments do.
const INHERITED: [&str; 4] = ["PATH", "HOME", "CURL_CA_BUNDLE", "SSL_CERT_FILE"];

impl Run<'_> {
    /// Run it to its end and return what it printed. `Err` says why there is nothing
    /// to use, in words that name no file or address: they are shown on the page.
    pub fn output(self) -> Result<Vec<u8>, String> {
        let name = match self.program {
            Program::Git => "git",
            Program::Tailscale => "tailscale",
            Program::Curl => "curl",
        };
        let mut command = Command::new(name);
        command.args(self.args).env_clear();
        command.envs(INHERITED.iter().filter_map(|k| Some((k, std::env::var_os(k)?))));
        command.envs(self.env.iter().map(|(k, v)| (k, v)));
        command.stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::piped());
        let mut child = command.spawn().map_err(|e| match e.kind() {
            io::ErrorKind::NotFound => format!("{name} is not installed"),
            _ => format!("{name} could not start"),
        })?;

        // Each pipe has its own thread, so a program that fills one of them while
        // this one waits on another cannot stop both.
        let mut stdin = child.stdin.take().expect("piped");
        let input = self.stdin;
        thread::spawn(move || drop(stdin.write_all(&input)));
        let mut stderr = child.stderr.take().expect("piped").take(4096);
        let complaint = thread::spawn(move || {
            let mut text = Vec::new();
            let _ = stderr.read_to_end(&mut text);
            let _ = io::copy(&mut stderr.into_inner(), &mut io::sink());
            text
        });
        let mut stdout = child.stdout.take().expect("piped").take(self.bytes as u64 + 1);
        let (done, printed) = mpsc::channel();
        thread::spawn(move || {
            let mut out = Vec::new();
            let _ = done.send(stdout.read_to_end(&mut out).map(|_| out));
        });

        let deadline = Instant::now() + self.time;
        let out = printed.recv_timeout(self.time);
        let whole = matches!(&out, Ok(Ok(out)) if out.len() <= self.bytes);
        let status = loop {
            match child.try_wait() {
                Ok(Some(status)) => break Some(status),
                Ok(None) if whole && Instant::now() < deadline => thread::sleep(Duration::from_millis(2)),
                _ => {
                    let _ = child.kill();
                    let _ = child.wait();
                    break None;
                }
            }
        };
        match (out, status) {
            (Ok(Ok(out)), Some(status)) if whole && status.success() => Ok(out),
            (Ok(Ok(_)), _) if !whole => Err(format!("{name} answered with more than {} MB", self.bytes >> 20)),
            (Ok(_), Some(status)) => {
                let complaint = complaint.join().unwrap_or_default();
                let complaint = String::from_utf8_lossy(&complaint);
                if !complaint.trim().is_empty() {
                    log_once(&format!("{name}: {}", complaint.trim()));
                }
                Err(match status.code() {
                    Some(code) => format!("{name} failed ({code})"),
                    None => format!("{name} was stopped"),
                })
            }
            _ => Err(format!("{name} did not finish in {} s", self.time.as_secs())),
        }
    }
}
