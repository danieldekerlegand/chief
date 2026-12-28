//! What Tailscale says: who is calling, and what this machine is called.

use std::net::SocketAddr;
use std::sync::Mutex;
use std::time::{Duration, Instant};

use chief_net::whois::{AuthError, WhoisClient};
use serde_json::Value;

use crate::proc::{Program, Run};

fn tailscale(args: &[&str]) -> Result<Vec<u8>, String> {
    let time = Duration::from_secs(5);
    Run { program: Program::Tailscale, args, env: &[], stdin: Vec::new(), time, bytes: 16 << 20 }.output()
}

pub struct Whois;

impl WhoisClient for Whois {
    fn whois(&self, peer: SocketAddr) -> Result<String, AuthError> {
        // Port 0 is an address from a header, which has no port to ask about.
        let peer = if peer.port() == 0 { peer.ip().to_string() } else { peer.to_string() };
        let answer = tailscale(&["whois", "--json", &peer]).map_err(AuthError::Unresolved)?;
        String::from_utf8(answer).map_err(|_| AuthError::Unresolved("whois did not answer in UTF-8".into()))
    }
}

/// This machine on its tailnet. All empty while Tailscale is off.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Me {
    /// The id another machine lists under `hosts`.
    pub node_id: String,
    /// `mini.tail1234.ts.net`, in lower case.
    pub dns_name: String,
}

impl Me {
    pub fn ask() -> Me {
        let status = tailscale(&["status", "--json", "--peers=false"]);
        let status: Value = status.ok().and_then(|s| serde_json::from_slice(&s).ok()).unwrap_or_default();
        let field = |name: &str| status["Self"][name].as_str().unwrap_or_default().to_string();
        Me { node_id: field("ID"), dns_name: field("DNSName").trim_end_matches('.').to_lowercase() }
    }

    /// `mini`, or a name for a machine that has none.
    pub fn name(&self) -> &str {
        self.dns_name.split('.').next().filter(|n| !n.is_empty()).unwrap_or("this machine")
    }
}

/// [`Me::ask`], remembered: a machine is seldom renamed, and Tailscale may start late.
#[derive(Default)]
pub struct Remembered(Mutex<Option<(Instant, Me)>>);

impl Remembered {
    pub fn get(&self) -> Me {
        let mut held = self.0.lock().unwrap_or_else(|e| e.into_inner());
        if let Some((asked, me)) = &*held {
            let good_for = if me.dns_name.is_empty() { 5 } else { 300 };
            if asked.elapsed() < Duration::from_secs(good_for) {
                return me.clone();
            }
        }
        let me = Me::ask();
        *held = Some((Instant::now(), me.clone()));
        me
    }
}
