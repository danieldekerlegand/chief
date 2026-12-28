//! Reading the head of an HTTP request: whole and in one way, or not at all.

use std::collections::HashMap;
use std::io::{self, BufRead, Read};

/// The status to refuse a request with, and why.
pub type Refusal = (u16, &'static str);

fn refuse(status: u16, why: &'static str) -> Refusal {
    (status, why)
}

/// Header lines accepted per request, and the longest one, line ending included.
/// A request that exceeds either is refused with a 431, never served from the
/// part that was read ([`read_headers`]).
pub const MAX_HEADERS: usize = 64;
pub const MAX_HEADER_BYTES: usize = 8 * 1024;

/// How much of an over-long `Cookie` is read past before giving up.
const MAX_COOKIE: usize = 1 << 20;

/// Headers that decide who is asking, from which page, or how much body follows.
/// Two of one is a request that can be read two ways, so it is refused.
const SINGLE_HEADERS: [&str; 5] =
    ["host", "origin", "x-forwarded-for", "tailscale-user-login", "content-length"];

/// Read one line of the request head, without its line ending. `Err` is a
/// ready-made refusal for a line that is too long or never ended.
///
/// An over-long `Cookie` is read to its end and dropped instead. Nothing here reads
/// cookies, and any program on this machine can set them for this program's page too, so
/// refusing them would let it lock the operator out.
pub fn read_line(reader: &mut impl BufRead) -> io::Result<Result<String, Refusal>> {
    let mut line = Vec::new();
    reader.by_ref().take(MAX_HEADER_BYTES as u64).read_until(b'\n', &mut line)?;
    let cookie = line.get(..7).is_some_and(|name| name.eq_ignore_ascii_case(b"cookie:"));
    if cookie && line.len() >= MAX_HEADER_BYTES && !line.ends_with(b"\n") {
        line.clear();
        reader.take(MAX_COOKIE as u64).read_until(b'\n', &mut line)?;
        if line.ends_with(b"\n") {
            return Ok(Ok("cookie:".to_string()));
        }
    }
    // A byte that is not UTF-8 becomes one no name or address here contains.
    let line = String::from_utf8_lossy(&line);
    Ok(match line.strip_suffix('\n') {
        Some(line) => Ok(line.strip_suffix('\r').unwrap_or(line).to_string()),
        None if line.len() >= MAX_HEADER_BYTES => Err(refuse(431, "a request line is too long")),
        None => Err(refuse(400, "the request ended early")),
    })
}

/// Read the request headers into a map keyed by lowercased name, up to the blank
/// line. `Err` is a ready-made refusal: a head that cannot be read whole and in
/// exactly one way is not acted on. A page can choose its own `Cookie`, and one
/// long enough to split would otherwise hide the `Origin` behind it.
pub fn read_headers(
    reader: &mut impl BufRead,
) -> io::Result<Result<HashMap<String, String>, Refusal>> {
    let mut out = HashMap::new();
    for _ in 0..=MAX_HEADERS {
        let line = match read_line(reader)? {
            Ok(line) => line,
            Err(refusal) => return Ok(Err(refusal)),
        };
        if line.is_empty() {
            return Ok(Ok(out));
        }
        let name = line.split_once(':').filter(|(k, _)| {
            !k.is_empty() && k.bytes().all(|b| b.is_ascii_graphic())
        });
        let Some((name, value)) = name else {
            return Ok(Err(refuse(400, "malformed request header")));
        };
        let name = name.to_ascii_lowercase();
        if name == "transfer-encoding" {
            // The body reader goes by `Content-Length`, so it would act on half a request.
            return Ok(Err(refuse(501, "send the body with a Content-Length")));
        }
        let single = SINGLE_HEADERS.contains(&name.as_str());
        if out.insert(name, value.trim().to_string()).is_some() && single {
            return Ok(Err(refuse(400, "a request header is repeated")));
        }
    }
    Ok(Err(refuse(431, "too many request headers")))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_request_head_is_read_whole_or_refused() {
        let read = |raw: &str| read_headers(&mut raw.as_bytes()).unwrap().map_err(|(status, _)| status);
        let long = |name: &str, bytes: usize| format!("{name}: {}\r\n", "a".repeat(bytes - name.len() - 4));
        let line = |bytes: usize| long("Accept", bytes);

        let whole = read(&format!("{}Origin: https://a\r\n\r\nbody", line(MAX_HEADER_BYTES))).unwrap();
        assert_eq!(whole["origin"], "https://a");
        // Longer by one byte, and by the exact multiple whose tail is a bare
        // line ending: that used to read as the end of the headers.
        for bytes in [MAX_HEADER_BYTES + 1, MAX_HEADER_BYTES + 2, 2 * MAX_HEADER_BYTES, 2 * MAX_HEADER_BYTES + 2] {
            assert_eq!(read(&format!("{}Origin: https://a\r\n\r\n", line(bytes))), Err(431), "{bytes}");
        }

        // A cookie of any length is skipped, and what follows it still read.
        for bytes in [MAX_HEADER_BYTES, MAX_HEADER_BYTES + 1, 2 * MAX_HEADER_BYTES + 2, 200_000] {
            let head = read(&format!("{}Origin: https://a\r\n\r\n", long("Cookie", bytes))).unwrap();
            assert_eq!(head["origin"], "https://a", "{bytes}");
        }
        assert_eq!(read(&long("Cookie", 2 * MAX_COOKIE)), Err(431));
        for name in SINGLE_HEADERS {
            assert_eq!(read(&format!("{name}: 1\r\n{name}: 1\r\n\r\n")), Err(400), "{name}");
        }
        assert_eq!(read("Transfer-Encoding: chunked\r\n\r\n"), Err(501));
        let latin1 = read_headers(&mut &b"Cookie: \xe9\r\nOrigin: https://a\r\n\r\n"[..]).unwrap();
        assert_eq!(latin1.unwrap()["origin"], "https://a");

        let many = |n: usize| (0..n).map(|i| format!("X-{i}: v\r\n")).collect::<String>() + "\r\n";
        assert_eq!(read(&many(MAX_HEADERS)).unwrap().len(), MAX_HEADERS);
        assert_eq!(read(&many(MAX_HEADERS + 1)), Err(431));

        for raw in [
            "",
            "Host: a",
            "Host: a\r\n",
            "Host: a\r\nOrigin: b\r\norigin: c\r\n\r\n",
            "X-Forwarded-For: 100.64.0.1\r\nX-Forwarded-For: 100.64.0.2\r\n\r\n",
            "Host: a\r\n folded: b\r\n\r\n",
            "Origin : a\r\n\r\n",
            "no colon\r\n\r\n",
            ": nameless\r\n\r\n",
            // Only a real line ending ends the headers.
            "Host: a\r\n\r\r\nOrigin: b\r\n\r\n",
        ] {
            assert_eq!(read(raw), Err(400), "{raw:?}");
        }
    }
}
