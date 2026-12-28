# Set up chief-view

> **Status:** Current · **Updated:** 2026-12-28 · **Owner:** chief · **Verified against:** `apps/view/`

`chief-view` shows the roadmaps and loops from all your machines on one page. It can only look: it has no way to
start, stop or edit anything. [The design](../explanation/read-only-view.md) says why, and what it carries.

It runs on every machine whose repos you want to see. One of them, best one that is always on, is also the
**host**: it collects from the others, reads GitHub if you let it, and serves the page. Any machine can be the
host, so you can start with the one you have and move later.

Not yet tried: a real tailnet, a Mac, and a small ARM machine.

## 1. Build it

For the machine you are on, with [Rust](https://rustup.rs) installed:

```bash
apps/view/build.sh
```

For a small Linux machine, which then needs no compiler. Use `aarch64` for ARM and `x86_64` for Intel or AMD:

```bash
apps/view/build.sh aarch64
```

Each makes a folder in `dist/`. Copy the folder to the machine it is for.

## 2. Install it on each machine

The machine needs `git`, `curl` and Tailscale, with HTTPS turned on for your tailnet. On a Mac with Tailscale from
the App Store or its download, install its CLI from the app's settings first. In the folder:

```bash
./install.sh
```

It installs as you, never as root, and is published to your tailnet on port 8443. If your tailnet policy lists
ports, add that one. On a Mac it starts each time you log in. On Linux, run these two once, before installing: the
first lets you publish it, and the second starts it at every boot, before anyone logs in:

```bash
sudo tailscale set --operator=$USER
```

```bash
sudo loginctl enable-linger $USER
```

It ends by printing what the machine shows, and the machine's id. This prints the same again:

```bash
~/.local/bin/chief-view check
```

## 3. Say what each machine shows

Nothing leaves a machine until you list it in `~/.chief-view/config.json`. A change needs no restart.

```json
{
  "repos": ["/home/me/alpha", "/home/me/beta"],
  "hosts": ["nABC123CNTRL"]
}
```

- `repos`: the repos to show, as full paths. Their `.github/roadmap/roadmap.json` is read from the folder and from
  every branch.
- `snapshot`: only if chief's observer writes its `snapshot.json` somewhere else than its desktop app does. It holds
  the sessions, chief runs and loop runs; only those of the listed repos leave the machine.
- `hosts`: the ids of the devices that may ask. That is the host's id, from `chief-view check` there.

## 4. Say what the host collects, and who may read it

On the host, in the same file:

```json
{
  "repos": ["/home/me/gamma"],
  "machines": [{ "name": "laptop", "url": "https://laptop.tail1234.ts.net:8443" }],
  "github": ["me/alpha"],
  "readers": { "you@example.com": ["github.com/me/alpha", "github.com/me/beta", "mini/gamma"] }
}
```

- `machines`: the others, by a name you choose and their address.
- `readers`: who may see which repos, by the login they use for Tailscale. A repo is named after its `origin`,
  as `host/owner/name` in lower case. One without an `origin` is `<machine>/<folder>`, with the name
  you chose in `machines`. `chief-view check` on the host prints the names, and says which of these match nothing.
- `github`: repos to read from GitHub too. This is how a loop in a cloud session shows up.

`github` needs a token. Make a [fine-grained one](https://github.com/settings/personal-access-tokens/new) for
those repos alone, with read-only access to **Contents**. It can read all the source of those repos, so only put it
on a machine you would trust with that. Save it as `~/.chief-view/github-token`, then:

```bash
chmod 600 ~/.chief-view/github-token
```

Open `https://<the host's name>.ts.net:8443` on any device signed in to your tailnet.

## Keep the host apart

- **Give it its own tag** in Tailscale, and let that tag reach only port 8443. An untagged machine signed in as you
  counts as you to everything else on your tailnet.
- **Remove Chief Cloud's old `chiefd`** from every machine that still has it: it can run code as you.

## Remove Chief Cloud's old chiefd

Only a machine that once ran Chief Cloud's own daemon has it. Chief's local observer is also called `chiefd`, and this
does not touch that one. In a clone of the Chief Cloud repository, which is private, on that machine:

```bash
git fetch origin && git show cfb4325:bin/chiefctl > /tmp/chiefctl
```

```bash
bash /tmp/chiefctl uninstall
```

It says `not installed` where there is nothing to remove, and leaves `~/.chief` alone.

## When something is missing

| The page or a request says | What to do |
|---|---|
| `it did not answer` | The machine is off, or Tailscale or `chief-view` is not running there. Its last copy stays, with when that was |
| `its answer was longer than this build reads` | Update `chief-view` there; every version keeps its answer under 4 MB |
| `it sent more records than this build reads` | Update `chief-view` there; every version sends no more than its hosts read |
| `chief's records on this machine took too long to read…` | A session or run happened on a disk that sleeps or is gone. It shows the rest by itself in a minute |
| `it refused the token` | The token in `~/.chief-view/github-token` on the host has run out or was taken back. Put a new one there |
| `it refused this host` | Put the host's id in `hosts` on that machine |
| `it runs another version of chief-view` | Update the older of the two |
| `you are not one of this view's readers` | Put your Tailscale login in `readers` on the host |
| `this machine's config.json has a mistake` | `chief-view check` there says where |
| `chief's observer is not running on this machine` | Start chief's desktop app there, or name its file in `snapshot`. The trackers need neither |
| `chief's snapshot on this machine is longer than 256 MB` | Clear old runs out of `~/.chief/runs` there |
| a repo shows no roadmap from a partial clone (`--filter`) | `git fetch --refetch --no-filter` in it, or let the host read it from GitHub |
| one repo shows twice | Its `origin` differs between machines, for instance an SSH alias like `git@github-work:…`. Use the real host name |
| a machine has repos that could not be read | `chief-view check` there says which, and why |

The log is `journalctl --user -u chief-view` on Linux and `~/.chief-view/log` on a Mac.

To remove it, keeping `~/.chief-view`:

```bash
./install.sh uninstall
```
