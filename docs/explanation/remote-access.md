# Remote access an operator can trust — the security property, stated

> **Status:** Current · **Updated:** 2026-12-28 · **Owner:** chief · **Verified against:** `apps/view/`

The point is not "the page is reachable from a phone". It is **seeing your own runs from a phone without exposing
them**, which is a claim about who can read the bytes. A tunnel that terminates TLS on somebody else's server works just
as well, and shows a private codebase's titles and notes to a company you never chose.

So [`chief-view`](read-only-view.md) is published only on the tailnet, and not over mDNS or a public tunnel.

## The path, hop by hop

A phone opens `https://<host>.<tailnet>.ts.net:8443`. The host asks the other machines over the same kind of
connection. Each is two nested encryptions:

| Hop | Encrypted by | Ends | Can read what is shown |
|---|---|---|---|
| device to device | **WireGuard**, keyed by device | on the two devices | only those two |
| the HTTPS inside it | **TLS**, for the machine's own tailnet name | on that machine, in `tailscaled` | only that machine |
| a DERP relay, when no direct path exists | carries the above | nowhere, it forwards | **no** |
| the coordination server | — | — | **no**: it never carries the traffic |

- **Encrypted between your own devices.** Each device makes its own WireGuard key and keeps it. The coordination server
  hands out public keys and the policy.
- **Nothing in front of it.** The certificate's key is made on the machine and stays there. There is no load balancer
  and no proxy run by anyone else.
- **Not on the public internet.** `apps/view/install.sh` runs `tailscale serve`, never Funnel, and a request that
  Tailscale marks as coming from Funnel is refused.

## What a third party sees

- **Tailscale's coordination server** holds public keys, device names, tags and the policy. If that is too much, run
  Headscale yourself.
- **DERP** forwards packets it cannot read. You can run your own.
- **GitHub**, only if you list repos in `github`: the host asks it for the trackers of those repos, which it already has.

`chief-view` starts `git`, `tailscale` and `curl` and nothing else, and `curl` calls only the machines in its config
and GitHub. There is no telemetry and no update check.

This does **not** claim that a machine is safe from someone holding one of your signed-in devices. That person is you, as
far as the tailnet can tell, and sees what your login may see.

## When the connection is down

A phone showing yesterday's list as if it were live is worse than one showing an error. The page keeps the last
document from each machine and says when it last heard from it.

`decide-relay` is still open: whether a self-hosted encrypted relay should replace the tailnet. It would change only how
the host is published.
