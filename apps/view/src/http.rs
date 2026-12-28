//! The server. It answers `GET` and nothing else, and never reads a request's body.

use std::io::{self, BufReader, Write};
use std::net::{SocketAddr, TcpListener, TcpStream};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::Arc;
use std::thread;
use std::time::{Duration, Instant};

use chief_net::{head, sha256, whois};
use serde_json::json;

use crate::host::Host;
use crate::tailnet::Whois;
use crate::{clock, join, machine};

/// The port `tailscale serve --https=8443` is pointed at.
pub const DEFAULT_ADDR: &str = "127.0.0.1:8348";
/// Each `/view/events` holds one for as long as its page is open.
const MAX_CONNECTIONS: usize = 64;
/// How often an open page is checked for news.
const NEWS: Duration = Duration::from_secs(5);
/// How long an open page is trusted before its caller is looked up again.
const STREAM: Duration = Duration::from_secs(15 * 60);

/// The page, which is part of the program. Nothing on disk is ever served.
const PAGE: [(&str, &str, &[u8]); 4] = [
    ("/", "text/html; charset=utf-8", include_bytes!("../page/index.html")),
    ("/view.js", "text/javascript; charset=utf-8", include_bytes!("../page/view.js")),
    ("/model.js", "text/javascript; charset=utf-8", include_bytes!("../page/model.js")),
    ("/view.css", "text/css; charset=utf-8", include_bytes!("../page/view.css")),
];

/// Bind `addr`, which has to be this machine's own: whoever can reach this port can
/// say which tailnet address they are.
pub fn bind(addr: &str) -> Result<TcpListener, String> {
    let parsed: SocketAddr = addr.parse().map_err(|_| format!("{addr} is not an address like {DEFAULT_ADDR}"))?;
    if !parsed.ip().is_loopback() {
        return Err(format!("{addr} is not a loopback address; tailscale serve publishes this port"));
    }
    TcpListener::bind(parsed).map_err(|e| format!("could not listen on {addr}: {e}"))
}

pub fn serve(host: &Arc<Host>, listener: &TcpListener) {
    let open = Arc::new(AtomicUsize::new(0));
    for stream in listener.incoming().flatten() {
        if open.fetch_add(1, Ordering::SeqCst) >= MAX_CONNECTIONS {
            open.fetch_sub(1, Ordering::SeqCst);
            let _ = Answer::error(503, "too many connections").write(&stream);
            continue;
        }
        let (host, held) = (Arc::clone(host), Arc::clone(&open));
        let started = thread::Builder::new().spawn(move || {
            let _ = connection(&host, &stream);
            held.fetch_sub(1, Ordering::SeqCst);
        });
        if started.is_err() {
            open.fetch_sub(1, Ordering::SeqCst);
        }
    }
}

struct Answer {
    status: u16,
    content_type: &'static str,
    /// Set on what may be asked for again with `If-None-Match`.
    etag: Option<String>,
    snapshot_age: Option<i64>,
    body: Vec<u8>,
}

fn tag(of: &[u8]) -> String {
    format!("\"{}\"", sha256::hex(of))
}

impl Answer {
    fn error(status: u16, why: &str) -> Answer {
        let body = json!({ "error": why }).to_string().into_bytes();
        Answer { status, content_type: "application/json", etag: None, snapshot_age: None, body }
    }

    /// `body`, or a 304 for a caller that has it already.
    fn unless_held(content_type: &'static str, body: Vec<u8>, held: Option<&String>) -> Answer {
        let etag = tag(&body);
        Answer::tagged(content_type, body, etag, held)
    }

    fn tagged(content_type: &'static str, body: Vec<u8>, etag: String, held: Option<&String>) -> Answer {
        if held.is_some_and(|h| h.split(',').any(|h| h.trim().trim_start_matches("W/") == etag)) {
            return Answer { status: 304, content_type, etag: Some(etag), snapshot_age: None, body: Vec::new() };
        }
        Answer { status: 200, content_type, etag: Some(etag), snapshot_age: None, body }
    }

    fn write(&self, mut stream: &TcpStream) -> io::Result<()> {
        let mut head = format!("HTTP/1.1 {}\r\n{HEADERS}Content-Type: {}\r\n", reason(self.status), self.content_type);
        if self.status != 304 {
            head += &format!("Content-Length: {}\r\n", self.body.len());
        }
        if let Some(etag) = &self.etag {
            head += &format!("ETag: {etag}\r\n");
        }
        if let Some(age) = self.snapshot_age {
            head += &format!("{}: {age}\r\n", machine::AGE_HEADER);
        }
        if self.status == 405 {
            head += "Allow: GET\r\n";
        }
        head += "\r\n";
        stream.write_all(&[head.as_bytes(), &self.body].concat())?;
        stream.flush()
    }
}

/// On every answer. Text in a tracker is written by people and agents, so the page
/// may run only its own files, and no other page may hold it in a frame or read it.
const HEADERS: &str = "Content-Security-Policy: default-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'\r\n\
    X-Content-Type-Options: nosniff\r\n\
    Referrer-Policy: no-referrer\r\n\
    Cross-Origin-Resource-Policy: same-origin\r\n\
    Cache-Control: private, no-cache\r\n\
    Connection: close\r\n";

fn reason(status: u16) -> String {
    let words = match status {
        200 => "OK",
        304 => "Not Modified",
        400 => "Bad Request",
        401 => "Unauthorized",
        403 => "Forbidden",
        404 => "Not Found",
        405 => "Method Not Allowed",
        431 => "Request Header Fields Too Large",
        503 => "Service Unavailable",
        _ => "Error",
    };
    format!("{status} {words}")
}

fn connection(host: &Host, stream: &TcpStream) -> io::Result<()> {
    stream.set_read_timeout(Some(Duration::from_secs(10)))?;
    stream.set_write_timeout(Some(Duration::from_secs(10)))?;
    let peer = stream.peer_addr()?;
    let mut reader = BufReader::new(stream);
    let head = match head::read_line(&mut reader)? {
        Ok(line) => head::read_headers(&mut reader)?.map(|headers| (line, headers)),
        Err(refusal) => Err(refusal),
    };
    let (line, headers) = match head {
        Ok(head) => head,
        Err((status, why)) => return Answer::error(status, why).write(stream),
    };
    let words: Vec<&str> = line.split(' ').collect();
    let [method, target, "HTTP/1.1" | "HTTP/1.0"] = words[..] else {
        return Answer::error(400, "malformed request line").write(stream);
    };
    // Before the path, so no route can ever take anything else.
    if method != "GET" {
        return Answer::error(405, "this is a read-only view: it answers only GET").write(stream);
    }
    // A page that points its own name at this machine would send that name.
    if !is_my_name(headers.get("host").map_or("", String::as_str), || host.me.get().dns_name) {
        return Answer::error(403, "the request is addressed to another machine").write(stream);
    }
    let held = headers.get("if-none-match");
    let path = target.split('?').next().unwrap_or(target);
    if path == "/health" {
        let body = json!({ "service": "chief-view", "status": "ok", "version": crate::VERSION });
        return Answer::unless_held("application/json", body.to_string().into_bytes(), held).write(stream);
    }
    if let Some((_, content_type, file)) = PAGE.iter().find(|(name, ..)| *name == path) {
        return Answer::unless_held(content_type, file.to_vec(), held).write(stream);
    }
    if !matches!(path, "/machine" | "/view" | "/view/events") {
        return Answer::error(404, "there is nothing here").write(stream);
    }

    let config = match host.config() {
        Ok(config) => config,
        Err(e) => {
            // It can name a folder, and nobody has been identified yet.
            eprintln!("chief-view: {e}");
            return Answer::error(503, "this machine's config.json has a mistake; its log says where").write(stream);
        }
    };
    if path == "/machine" {
        let device = match whois::resolve_peer(&Whois, peer, &headers) {
            Ok(device) => device,
            Err(e) => return Answer::error(e.status(), &e.to_string()).write(stream),
        };
        if device.node_id.is_empty() || !config.hosts.contains(&device.node_id) {
            return Answer::error(403, "this device is not one of this machine's hosts").write(stream);
        }
        let doc = host.own(&config);
        let body = serde_json::to_vec(&doc).unwrap_or_default();
        // Work in a repo that is not listed only moves these counts, and is no news.
        let mut news = doc.clone();
        news.observer.iter_mut().for_each(|o| o.left_out = Default::default());
        let etag = tag(&serde_json::to_vec(&news).unwrap_or_default());
        let mut answer = Answer::tagged("application/json", body, etag, held);
        // One from the future was written by another clock, and says nothing.
        answer.snapshot_age = doc.snapshot_at.map(|at| clock::now() - at).filter(|age| *age >= -clock::SKEW).map(|age| age.max(0));
        return answer.write(stream);
    }
    let login = match whois::resolve_caller(&Whois, peer, &headers) {
        Ok(who) => who.login_name,
        Err(e) => return Answer::error(e.status(), &e.to_string()).write(stream),
    };
    let Some((body, etag)) = view(host, &login) else {
        // Their own login, so that they can say who should be on the list.
        let mut answer = Answer::error(403, "");
        answer.body = json!({ "error": "you are not one of this view's readers", "login": login }).to_string().into_bytes();
        return answer.write(stream);
    };
    if path == "/view" {
        return Answer::tagged("application/json", body, etag, held).write(stream);
    }
    events(host, &login, etag, stream)
}

/// What `login` may see now, with its tag, or `None` for someone who may see nothing here.
fn view(host: &Host, login: &str) -> Option<(Vec<u8>, String)> {
    let config = host.config().ok()?;
    let may_read = config.may_read(login)?;
    let mut view = join::view(&host.sources(&config), may_read, clock::now());
    let body = view.to_string().into_bytes();
    // As in a machine's document, these counts are no news.
    for machine in view["machines"].as_array_mut().into_iter().flatten() {
        machine["observer"]["leftOut"].take();
    }
    Some((body, tag(view.to_string().as_bytes())))
}

/// Say that the view changed, each time it does. What it holds is asked for apart.
fn events(host: &Host, login: &str, mut seen: String, mut stream: &TcpStream) -> io::Result<()> {
    write!(stream, "HTTP/1.1 200 OK\r\n{HEADERS}Content-Type: text/event-stream\r\n\r\nretry: 5000\nevent: changed\ndata:\n\n")?;
    let began = Instant::now();
    while began.elapsed() < STREAM {
        thread::sleep(NEWS);
        // Someone taken off the list hears nothing more.
        let Some((_, now)) = view(host, login) else { return Ok(()) };
        if now == seen {
            // Also how a page that was closed is noticed.
            stream.write_all(b":\n\n")?;
        } else {
            stream.write_all(b"event: changed\ndata:\n\n")?;
            seen = now;
        }
    }
    Ok(())
}

/// Is `host` a name this machine goes by? Any port will do: `tailscale serve` has
/// its own.
fn is_my_name(host: &str, dns_name: impl FnOnce() -> String) -> bool {
    let name = match host.rsplit_once(':') {
        Some((name, port)) if !port.is_empty() && port.bytes().all(|b| b.is_ascii_digit()) => name,
        _ => host,
    };
    let name = name.to_lowercase();
    matches!(name.as_str(), "localhost" | "127.0.0.1" | "[::1]") || !name.is_empty() && name == dns_name()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_this_machines_names_are_answered_to() {
        let mine = |host: &str| is_my_name(host, || "mini.tail1.ts.net".into());
        for host in ["localhost", "localhost:8348", "127.0.0.1:8348", "[::1]:8348", "[::1]", "Mini.tail1.ts.net:8443"] {
            assert!(mine(host), "{host}");
        }
        for host in ["", ":", ":80", "evil.example", "mini.tail1.ts.net.evil.example", "mini", "localhost.evil", "mini.tail1.ts.net:x", "127.0.0.2"] {
            assert!(!mine(host), "{host}");
        }
        // With Tailscale off there is no name, and an empty one must not match it.
        assert!(!is_my_name("", String::new));
    }

    #[test]
    fn only_a_loopback_address_is_listened_on() {
        for addr in ["0.0.0.0:0", "[::]:0", "192.168.1.2:0", "100.64.0.1:0", "localhost:0", "8348"] {
            assert!(bind(addr).is_err(), "{addr}");
        }
        assert!(bind("127.0.0.1:0").is_ok());
    }
}
