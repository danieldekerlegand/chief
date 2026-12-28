//! One `GET` through `curl`: HTTPS only, no redirect followed, bounded in time and size.

use std::collections::HashMap;
use std::time::Duration;

use crate::machine::MAX_BYTES;
use crate::proc::{Program, Run};

const SECONDS: &str = "10";
const HEAD_BYTES: usize = 64 << 10;

pub const TOO_LONG: &str = "its answer was longer than this build reads";

pub struct Reply {
    pub status: u16,
    /// Keyed in lower case.
    pub headers: HashMap<String, String>,
    pub body: Vec<u8>,
}

/// Ask for `url`. `headers` go to curl on its standard input and not on its command
/// line, which every program on the machine can read. `Err` says why there is no
/// answer, in words for the page.
pub fn get(url: &str, headers: &[(&str, &str)], env: &[(&str, String)]) -> Result<Reply, String> {
    let limit = MAX_BYTES.to_string();
    // `-q` counts only as the first argument: it is what ignores a `.curlrc`.
    let args = [
        "-q", "--silent", "--show-error", "--include", "--suppress-connect-headers", "--globoff",
        "--proto", "=https", "--max-redirs", "0", "--max-time", SECONDS, "--max-filesize", &limit,
        "--config", "-", "--url", url,
    ];
    let mut config = String::new();
    for (name, value) in headers {
        config += &setting(name, value);
    }
    let time = Duration::from_secs(12);
    let run = Run { program: Program::Curl, args: &args, env, stdin: config.into_bytes(), time, bytes: MAX_BYTES + HEAD_BYTES };
    let answer = run.output().map_err(|e| match e.as_str() {
        "curl is not installed" => "curl is not installed on the host".to_string(),
        // 63: longer than --max-filesize.
        "curl failed (63)" => TOO_LONG.into(),
        e if e.starts_with("curl answered with more than") => TOO_LONG.into(),
        _ => "it did not answer".into(),
    })?;
    parse(&answer).ok_or_else(|| "it did not answer in HTTP".into())
}

/// One header as a line of curl's config. The value came from another machine: it
/// must not end the line, nor the quotes around it, and add an option of its own.
fn setting(name: &str, value: &str) -> String {
    let value: String = value.chars().filter(|c| !c.is_control()).collect();
    format!("header = \"{name}: {}\"\n", value.replace('\\', "\\\\").replace('"', "\\\""))
}

fn parse(mut answer: &[u8]) -> Option<Reply> {
    loop {
        let end = answer.windows(4).position(|w| w == b"\r\n\r\n")?;
        let head = String::from_utf8_lossy(&answer[..end]).into_owned();
        let mut lines = head.split("\r\n");
        let status: u16 = lines.next()?.strip_prefix("HTTP/")?.split(' ').nth(1)?.parse().ok()?;
        answer = &answer[end + 4..];
        // An "early hints" or "continue" comes before the answer itself.
        if status >= 200 {
            let headers = lines.filter_map(|l| l.split_once(':'));
            let headers = headers.map(|(k, v)| (k.trim().to_lowercase(), v.trim().to_string())).collect();
            return Some(Reply { status, headers, body: answer.to_vec() });
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_answer_is_read_past_an_early_one() {
        let r = parse(b"HTTP/2 103 \r\nlink: x\r\n\r\nHTTP/2 200 \r\nETag: \"a\"\r\n\r\nbody\r\n\r\nmore").unwrap();
        assert_eq!((r.status, r.headers["etag"].as_str(), &r.body[..]), (200, "\"a\"", &b"body\r\n\r\nmore"[..]));
        for bad in [&b""[..], b"HTTP/1.1 200 OK", b"hello\r\n\r\n", b"HTTP/1.1 x\r\n\r\n", b"HTTP/1.1 100 Continue\r\n\r\n"] {
            assert!(parse(bad).is_none());
        }
    }

    #[test]
    fn a_header_cannot_add_an_option() {
        assert_eq!(setting("If-None-Match", "\"a1\""), "header = \"If-None-Match: \\\"a1\\\"\"\n");
        let sly = setting("If-None-Match", "a\"\nurl = \"file:///etc/passwd\\");
        assert_eq!(sly, "header = \"If-None-Match: a\\\"url = \\\"file:///etc/passwd\\\\\"\n");
    }
}
