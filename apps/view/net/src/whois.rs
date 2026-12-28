//! Who is calling, taken from Tailscale's own whois. `chief-view` brings the
//! [`WhoisClient`], because this crate starts no process.

use std::collections::HashMap;
use std::error::Error;
use std::fmt;
use std::net::{IpAddr, SocketAddr};

use serde::Deserialize;

/// The synthetic login tailscaled reports for a **tagged** (machine) node. A
/// tagged device has no human owner, so it is never a principal here.
const TAGGED_DEVICES: &str = "tagged-devices";

/// The caller behind a connection, as Tailscale sees them.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Principal {
    /// The tailnet user's login, e.g. `alice@example.com`. This is the key the
    /// view's `readers` are written against.
    pub login_name: String,
    /// The calling node's MagicDNS name, e.g. `laptop.tailnet-name.ts.net`
    /// (trailing dot trimmed).
    pub node: String,
    /// The calling node's ACL tags. Populated for the record; a node that
    /// actually carries tags is rejected by [`Principal::of`],
    /// since tagged devices have no user identity to hold a role.
    pub tags: Vec<String>,
}

/// Why a caller could not be identified. Every variant is a refusal — there is
/// no fallback principal.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum AuthError {
    /// whois failed, returned nothing parseable, or had no record for the peer:
    /// identity could not be established at all (401).
    Unresolved(String),
    /// whois resolved the peer, but it is not a tailnet *user* — a tagged
    /// device, or a record with no login name (403).
    NotAUser(String),
}

impl AuthError {
    /// The HTTP status this refusal answers with: 401 when identity could not
    /// be established, 403 when it was established and is not a user.
    pub fn status(&self) -> u16 {
        match self {
            AuthError::Unresolved(_) => 401,
            AuthError::NotAUser(_) => 403,
        }
    }
}

impl fmt::Display for AuthError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            AuthError::Unresolved(reason) => {
                write!(f, "could not identify caller: {reason}")
            }
            AuthError::NotAUser(reason) => {
                write!(f, "caller is not a tailnet user: {reason}")
            }
        }
    }
}

impl Error for AuthError {}

/// The seam over the Tailscale LocalAPI whois lookup. Returns the raw
/// `WhoIsResponse` JSON document for `peer`, which [`Peer::from_whois_json`]
/// parses — so production and tests share one parser and differ only in where
/// the bytes come from.
pub trait WhoisClient {
    /// Look up `peer` (the connection's remote `ip:port`). An error here is a
    /// refusal, never a fallback.
    fn whois(&self, peer: SocketAddr) -> Result<String, AuthError>;
}

/// The subset of Tailscale's `WhoIsResponse` we read. Both halves are optional
/// so an empty/`null` document (an unknown peer) parses into a refusal rather
/// than a deserialization panic.
#[derive(Deserialize)]
struct WhoisResponse {
    #[serde(rename = "Node")]
    node: Option<WhoisNode>,
    #[serde(rename = "UserProfile")]
    user_profile: Option<UserProfile>,
}

#[derive(Deserialize)]
struct WhoisNode {
    #[serde(rename = "StableID")]
    stable_id: Option<String>,
    #[serde(rename = "Name")]
    name: Option<String>,
    #[serde(rename = "Tags")]
    tags: Option<Vec<String>>,
}

#[derive(Deserialize)]
struct UserProfile {
    #[serde(rename = "LoginName")]
    login_name: Option<String>,
}

/// The device behind a connection: a person's or, for a tagged one, nobody's.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Peer {
    /// Tailscale's stable id for the device, as `tailscale status --json` gives a
    /// device its own (`Self.ID`). Empty when whois did not say.
    pub node_id: String,
    /// Its MagicDNS name, without the trailing dot.
    pub node: String,
    pub tags: Vec<String>,
    /// The login it is signed in as, or empty.
    pub login_name: String,
}

impl Peer {
    /// Parse a `tailscale whois --json` / LocalAPI `WhoIsResponse` document.
    pub fn from_whois_json(json: &str) -> Result<Peer, AuthError> {
        let resp: WhoisResponse = serde_json::from_str(json)
            .map_err(|e| AuthError::Unresolved(format!("whois response did not parse: {e}")))?;
        let node = resp
            .node
            .ok_or_else(|| AuthError::Unresolved("whois returned no node for peer".to_string()))?;
        let profile = resp.user_profile.ok_or_else(|| {
            AuthError::Unresolved("whois returned no user profile for peer".to_string())
        })?;
        Ok(Peer {
            node_id: node.stable_id.unwrap_or_default(),
            node: node.name.unwrap_or_default().trim_end_matches('.').to_string(),
            tags: node.tags.unwrap_or_default(),
            login_name: profile.login_name.unwrap_or_default().trim().to_string(),
        })
    }
}

impl Principal {
    /// The person behind a [`Peer`]. Denies (rather than defaults) on a tagged node
    /// and on a missing/empty `LoginName`.
    pub fn of(peer: Peer) -> Result<Principal, AuthError> {
        let Peer { node, tags, login_name, .. } = peer;
        if !tags.is_empty() {
            return Err(AuthError::NotAUser(format!(
                "node {node} is tagged ({}) and has no user identity",
                tags.join(","),
            )));
        }
        if login_name.is_empty() || login_name == TAGGED_DEVICES {
            return Err(AuthError::NotAUser(format!("node {node} has no login name")));
        }
        Ok(Principal { login_name, node, tags })
    }
}

/// The header `tailscale serve` appends the requesting node's tailnet IP to.
const FORWARDED_FOR: &str = "x-forwarded-for";
/// The header `tailscale serve` writes its own answer for "who is calling" into.
/// Never trusted on its own — only cross-checked against whois.
const USER_LOGIN: &str = "tailscale-user-login";
/// Set by tailscaled on a **Funnel** (public-internet) request. The installer never
/// turns Funnel on, so a request claiming to be one is refused rather than identified.
const FUNNEL_REQUEST: &str = "tailscale-funnel-request";

/// Resolve the principal behind a request, whether it arrived directly on the
/// loopback listener or through the `tailscale serve` reverse proxy.
///
/// The socket peer alone is not enough once a proxy is in front of it: behind
/// `tailscale serve` every request comes from loopback. Behaviour:
///
/// * a Funnel-marked request is refused outright — it carries no identity;
/// * with `X-Forwarded-For`, the **last** entry is whois'd, and must be a tailnet
///   address; a `Tailscale-User-Login` that disagrees with the whois answer is a
///   refusal, not an override;
/// * with neither, `peer` itself is whois'd.
pub fn resolve_caller<C: WhoisClient + ?Sized>(
    client: &C,
    peer: SocketAddr,
    headers: &HashMap<String, String>,
) -> Result<Principal, AuthError> {
    let peer = resolve_peer(client, peer, headers)?;
    let from = peer.node.clone();
    let principal = Principal::of(peer)?;
    // Serve told us who it thinks this is; whois told us who it is. Agreement is
    // required, so neither a forged header nor a stale proxy mapping can name a
    // principal the LocalAPI would not.
    if headers.contains_key(FORWARDED_FOR) {
        let claimed = headers.get(USER_LOGIN).map(|v| v.trim()).filter(|v| !v.is_empty());
        if let Some(claimed) = claimed {
            if !claimed.eq_ignore_ascii_case(&principal.login_name) {
                return Err(AuthError::NotAUser(format!(
                    "forwarded login {claimed} does not match whois for {from}",
                )));
            }
        }
    }
    Ok(principal)
}

/// The device behind a request, tagged or not: [`resolve_caller`] without the
/// demand that a person be signed in on it.
pub fn resolve_peer<C: WhoisClient + ?Sized>(
    client: &C,
    peer: SocketAddr,
    headers: &HashMap<String, String>,
) -> Result<Peer, AuthError> {
    if headers.contains_key(FUNNEL_REQUEST) {
        return Err(AuthError::Unresolved(
            "request arrived over Funnel, which carries no tailnet identity".to_string(),
        ));
    }
    let asked = forwarded_peer(headers)?.unwrap_or(peer);
    Peer::from_whois_json(&client.whois(asked)?)
}

/// The address to whois for a proxied request, or `None` when the request was
/// not proxied.
///
/// The **last** `X-Forwarded-For` entry is the hop the nearest proxy observed
/// and appended; earlier entries are whatever the caller sent, so taking the
/// first would let any tailnet peer prepend an identity of its choosing. The
/// result must be a tailnet address — the only thing whois can answer for — so a
/// header naming a loopback or public IP is a refusal rather than a lookup.
fn forwarded_peer(headers: &HashMap<String, String>) -> Result<Option<SocketAddr>, AuthError> {
    let Some(raw) = headers.get(FORWARDED_FOR) else {
        return Ok(None);
    };
    let last = raw
        .rsplit(',')
        .map(str::trim)
        .find(|s| !s.is_empty())
        .ok_or_else(|| AuthError::Unresolved("X-Forwarded-For was empty".to_string()))?;
    let ip = parse_forwarded_ip(last).ok_or_else(|| {
        AuthError::Unresolved(format!("X-Forwarded-For {last} is not an IP address"))
    })?;
    if !is_tailnet_addr(&ip) {
        return Err(AuthError::Unresolved(format!(
            "forwarded address {ip} is not a tailnet address",
        )));
    }
    // Port 0: a forwarding header carries an IP, and whois is keyed by address.
    Ok(Some(SocketAddr::new(ip, 0)))
}

/// Parse one `X-Forwarded-For` entry: a bare IP, an `ip:port`, or a bracketed
/// IPv6 `[::1]:443`. Anything else (a hostname, `unknown`) is `None`.
fn parse_forwarded_ip(entry: &str) -> Option<IpAddr> {
    if let Ok(ip) = entry.parse::<IpAddr>() {
        return Some(ip);
    }
    if let Ok(sock) = entry.parse::<SocketAddr>() {
        return Some(sock.ip());
    }
    // `ip:port` for IPv4 is covered by SocketAddr above; a bare bracketed IPv6
    // without a port is not.
    entry
        .strip_prefix('[')
        .and_then(|rest| rest.strip_suffix(']'))
        .and_then(|inner| inner.parse::<IpAddr>().ok())
}

/// Is this one of Tailscale's own addresses — CGNAT `100.64.0.0/10` for IPv4, or
/// the `fd7a:115c:a1e0::/48` ULA prefix for IPv6?
fn is_tailnet_addr(ip: &IpAddr) -> bool {
    match ip {
        IpAddr::V4(v4) => {
            let [a, b, ..] = v4.octets();
            a == 100 && (64..=127).contains(&b)
        }
        IpAddr::V6(v6) => {
            let s = v6.segments();
            s[0] == 0xfd7a && s[1] == 0x115c && s[2] == 0xa1e0
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A whois client returning a canned LocalAPI document (or a canned
    /// refusal), so resolution is exercised without a live tailnet.
    struct FakeWhois(Result<String, AuthError>);

    impl WhoisClient for FakeWhois {
        fn whois(&self, _peer: SocketAddr) -> Result<String, AuthError> {
            self.0.clone()
        }
    }

    /// A request that came straight to the listener.
    fn resolve_principal(client: &FakeWhois, peer: SocketAddr) -> Result<Principal, AuthError> {
        resolve_caller(client, peer, &HashMap::new())
    }

    fn peer() -> SocketAddr {
        "127.0.0.1:54321".parse().unwrap()
    }

    /// A representative `tailscale whois --json` document (trailing dot on
    /// `Name` included, as tailscale emits it), unrelated fields elided.
    const WHOIS_FIXTURE: &str = r#"{
        "Node": {
            "ID": 4242,
            "Name": "laptop.tailnet-name.ts.net.",
            "Tags": null
        },
        "UserProfile": {
            "ID": 7,
            "LoginName": "alice@example.com",
            "DisplayName": "Alice"
        }
    }"#;

    /// A whois client that answers per address, so the forwarded path can be
    /// told apart from the socket peer it arrived on.
    struct AddrWhois(Vec<(String, String)>);

    impl WhoisClient for AddrWhois {
        fn whois(&self, peer: SocketAddr) -> Result<String, AuthError> {
            let key = if peer.port() == 0 {
                peer.ip().to_string()
            } else {
                peer.to_string()
            };
            self.0
                .iter()
                .find(|(a, _)| *a == key)
                .map(|(_, doc)| doc.clone())
                .ok_or_else(|| AuthError::Unresolved(format!("no whois record for {key}")))
        }
    }

    fn headers(pairs: &[(&str, &str)]) -> HashMap<String, String> {
        pairs
            .iter()
            .map(|(k, v)| (k.to_string(), v.to_string()))
            .collect()
    }

    /// The tailnet address the fixture's node holds — what `tailscale serve`
    /// puts in `X-Forwarded-For` when alice's phone calls through it.
    const ALICE_TAILNET_IP: &str = "100.64.7.9";

    #[test]
    fn resolves_principal_from_injected_whois() {
        let p = resolve_principal(&FakeWhois(Ok(WHOIS_FIXTURE.to_string())), peer())
            .expect("a whois record for a tailnet user must resolve");
        assert_eq!(p.login_name, "alice@example.com");
        // Node name is the MagicDNS name with tailscale's trailing dot trimmed.
        assert_eq!(p.node, "laptop.tailnet-name.ts.net");
        assert!(!p.node.ends_with('.'));
        assert!(p.tags.is_empty());
    }

    #[test]
    fn whois_failure_is_denied_401() {
        let err = resolve_principal(
            &FakeWhois(Err(AuthError::Unresolved("tailscaled is down".to_string()))),
            peer(),
        )
        .expect_err("a whois failure must never yield a principal");
        assert_eq!(err.status(), 401);
    }

    #[test]
    fn unparseable_or_unknown_peer_is_denied_401() {
        // Garbage document.
        let err = resolve_principal(&FakeWhois(Ok("not json".to_string())), peer()).unwrap_err();
        assert!(matches!(err, AuthError::Unresolved(_)), "got: {err}");
        assert_eq!(err.status(), 401);

        // Well-formed but empty: whois had no record for this peer.
        let err = resolve_principal(&FakeWhois(Ok("{}".to_string())), peer()).unwrap_err();
        assert!(matches!(err, AuthError::Unresolved(_)), "got: {err}");
        assert_eq!(err.status(), 401);
    }

    #[test]
    fn missing_login_name_is_denied_403() {
        let json = r#"{"Node":{"Name":"box.tailnet.ts.net."},"UserProfile":{"DisplayName":"?"}}"#;
        let err = resolve_principal(&FakeWhois(Ok(json.to_string())), peer()).unwrap_err();
        assert!(matches!(err, AuthError::NotAUser(_)), "got: {err}");
        assert_eq!(err.status(), 403);

        // An explicitly empty login is the same refusal, not an empty principal.
        let json = r#"{"Node":{"Name":"box."},"UserProfile":{"LoginName":"  "}}"#;
        assert!(matches!(
            resolve_principal(&FakeWhois(Ok(json.to_string())), peer()),
            Err(AuthError::NotAUser(_)),
        ));
    }

    #[test]
    fn tagged_node_is_denied_403() {
        // A tagged device has no human owner: both the ACL tags and the
        // synthetic `tagged-devices` login are refusals.
        let json = r#"{"Node":{"Name":"ci.tailnet.ts.net.","Tags":["tag:ci"]},
                       "UserProfile":{"LoginName":"tagged-devices"}}"#;
        let err = resolve_principal(&FakeWhois(Ok(json.to_string())), peer()).unwrap_err();
        assert!(matches!(err, AuthError::NotAUser(_)), "got: {err}");
        assert_eq!(err.status(), 403);

        let json = r#"{"Node":{"Name":"ci."},"UserProfile":{"LoginName":"tagged-devices"}}"#;
        assert!(matches!(
            resolve_principal(&FakeWhois(Ok(json.to_string())), peer()),
            Err(AuthError::NotAUser(_)),
        ));
    }

    #[test]
    fn a_proxied_request_is_identified_by_its_forwarded_tailnet_address() {
        // Through `tailscale serve` the socket peer is loopback and names
        // nobody; the forwarded tailnet IP is the caller.
        let client = AddrWhois(vec![(ALICE_TAILNET_IP.to_string(), WHOIS_FIXTURE.to_string())]);
        let p = resolve_caller(
            &client,
            peer(),
            &headers(&[
                ("x-forwarded-for", ALICE_TAILNET_IP),
                ("x-forwarded-proto", "https"),
                ("tailscale-user-login", "alice@example.com"),
            ]),
        )
        .expect("a serve-proxied request must identify the forwarded caller");
        assert_eq!(p.login_name, "alice@example.com");
        assert_eq!(p.node, "laptop.tailnet-name.ts.net");

        // The same connection WITHOUT the proxy headers is the loopback peer,
        // which this client has no record for: the header path is what changed,
        // not the trust in the socket.
        assert!(resolve_caller(&client, peer(), &headers(&[])).is_err());
    }

    #[test]
    fn the_last_forwarded_entry_wins_so_a_caller_cannot_prepend_one() {
        // A tailnet peer that sends its own X-Forwarded-For has serve append the
        // address it actually observed; the appended (last) entry is the honest
        // one, and mallory's prepended claim must be ignored.
        let client = AddrWhois(vec![
            (ALICE_TAILNET_IP.to_string(), WHOIS_FIXTURE.to_string()),
            (
                "100.64.1.1".to_string(),
                r#"{"Node":{"Name":"mallory-box."},
                    "UserProfile":{"LoginName":"mallory@example.com"}}"#
                    .to_string(),
            ),
        ]);
        let p = resolve_caller(
            &client,
            peer(),
            &headers(&[("x-forwarded-for", "100.64.1.1, 100.64.7.9")]),
        )
        .expect("the appended entry must resolve");
        assert_eq!(
            p.login_name, "alice@example.com",
            "the last (proxy-appended) entry identifies the caller",
        );
    }

    #[test]
    fn a_forwarded_address_outside_the_tailnet_is_refused() {
        let client = AddrWhois(vec![("127.0.0.1".to_string(), WHOIS_FIXTURE.to_string())]);
        for bogus in ["127.0.0.1", "8.8.8.8", "192.168.1.4", "not-an-ip", "::1"] {
            let err = resolve_caller(&client, peer(), &headers(&[("x-forwarded-for", bogus)]))
                .expect_err("{bogus} must not identify a caller");
            assert_eq!(err.status(), 401, "{bogus}: {err}");
        }
    }

    #[test]
    fn a_login_header_disagreeing_with_whois_is_refused() {
        let client = AddrWhois(vec![(ALICE_TAILNET_IP.to_string(), WHOIS_FIXTURE.to_string())]);
        let err = resolve_caller(
            &client,
            peer(),
            &headers(&[
                ("x-forwarded-for", ALICE_TAILNET_IP),
                ("tailscale-user-login", "root@example.com"),
            ]),
        )
        .expect_err("a login header must never override whois");
        assert!(matches!(err, AuthError::NotAUser(_)), "got: {err}");
        assert_eq!(err.status(), 403);
    }

    #[test]
    fn a_funnel_marked_request_is_refused_before_any_lookup() {
        let client = AddrWhois(vec![(ALICE_TAILNET_IP.to_string(), WHOIS_FIXTURE.to_string())]);
        let err = resolve_caller(
            &client,
            peer(),
            &headers(&[
                ("x-forwarded-for", ALICE_TAILNET_IP),
                ("tailscale-funnel-request", "?1"),
            ]),
        )
        .expect_err("Funnel carries no identity and must never be identified");
        assert_eq!(err.status(), 401, "{err}");
    }
}
