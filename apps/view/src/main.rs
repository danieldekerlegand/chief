//! `chief-view`: see the library, and `docs/explanation/read-only-view.md`.

use std::path::Path;
use std::process::ExitCode;
use std::sync::{Arc, Mutex};
use std::thread;

use chief_view::config::Config;
use chief_view::host::{self, Host};
use chief_view::snapshot::{Reader, Runs};
use chief_view::tailnet::Me;
use chief_view::{http, join, machine, VERSION};

const USAGE: &str = "\
chief-view — a read-only view of the roadmaps and loops on your machines.

Usage:
  chief-view             answer on 127.0.0.1:8348 until stopped
  chief-view check       say what this machine shows, and to whom
  chief-view --version   print this build's version

Settings: ~/.chief-view/config.json, read again whenever it is used.
  CHIEF_VIEW_ADDR        another loopback address to answer on
";

fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let Some(dir) = host::default_dir() else {
        eprintln!("chief-view: HOME is not set");
        return ExitCode::FAILURE;
    };
    match args.iter().map(String::as_str).collect::<Vec<_>>()[..] {
        [] => {}
        ["--version" | "-V"] => {
            println!("chief-view {VERSION}");
            return ExitCode::SUCCESS;
        }
        ["--help" | "-h"] => {
            print!("{USAGE}");
            return ExitCode::SUCCESS;
        }
        ["check"] => {
            return match Config::load(&dir) {
                Ok(config) => {
                    check(&dir, &config);
                    ExitCode::SUCCESS
                }
                Err(e) => {
                    eprintln!("chief-view: {e}");
                    ExitCode::FAILURE
                }
            }
        }
        _ => {
            eprint!("{USAGE}");
            return ExitCode::from(2);
        }
    }
    let addr = std::env::var("CHIEF_VIEW_ADDR").unwrap_or_else(|_| http::DEFAULT_ADDR.into());
    let listener = match http::bind(&addr) {
        Ok(listener) => listener,
        Err(e) => {
            eprintln!("chief-view: {e}");
            return ExitCode::FAILURE;
        }
    };
    eprintln!("chief-view {VERSION} answers on http://{addr}");
    let host = Arc::new(Host::new(dir));
    let (machines, github) = (Arc::clone(&host), Arc::clone(&host));
    thread::spawn(move || machines.follow_machines());
    thread::spawn(move || github.follow_github());
    http::serve(&host, &listener);
    ExitCode::SUCCESS
}

fn check(dir: &Path, config: &Config) {
    let me = Me::ask();
    let id = if me.node_id.is_empty() { "unknown: Tailscale did not answer" } else { &me.node_id };
    println!("this machine     {}", me.name());
    println!("its id           {id}   (for \"hosts\" on the machines that it should show)");
    // What it learns about runs is not kept: a running chief-view is keeping it.
    let doc = machine::collect(config, &Arc::new(Mutex::new((Runs::load(dir), Reader::default()))), None);
    println!("repos it shows   {}", doc.repos.len());
    for repo in &doc.repos {
        println!("  {}: {} copies of its tracker", join::key(me.name(), repo), repo.copies.len());
        if repo.origin.is_none() {
            println!("    it has no origin; another host calls it <the name it gives this machine>/{}", repo.folder.to_lowercase());
        }
        println!(
            "    {} sessions, {} chief runs, {} events, {} loop runs",
            repo.sessions.len(), repo.runs.len(), repo.events.len(), repo.loop_runs.len()
        );
        if !repo.unreadable.is_empty() {
            println!("    not readable on: {}", repo.unreadable.join(", "));
        }
    }
    if let Some(observer) = &doc.observer {
        let left = &observer.left_out;
        match &observer.problem {
            Some(problem) => println!("  ⚠ {problem}"),
            None => println!(
                "of no listed repo, and kept here: {} sessions, {} chief runs, {} events, {} loop runs",
                left.sessions, left.runs, left.events, left.loop_runs
            ),
        }
    }
    doc.problems.iter().for_each(|p| println!("  ⚠ {p}"));
    println!("who may ask      {} devices", config.hosts.len());
    if !config.readers.is_empty() || !config.machines.is_empty() || !config.github.is_empty() {
        println!("as a host it asks {} machines and reads {} repos from GitHub, for:", config.machines.len(), config.github.len());
        // As this host last kept them; this machine's own were just read.
        let others = Host::new(dir.into()).sources(&Config { repos: Vec::new(), ..config.clone() });
        let held: Vec<String> = (others.iter().flat_map(|s| s.document.iter().flat_map(|d| &d.repos).map(|r| join::key(&s.name, r))))
            .chain(doc.repos.iter().map(|r| join::key(me.name(), r)))
            .collect();
        for (who, repos) in &config.readers {
            println!("  {who}: {}", repos.join(", "));
            for repo in repos.iter().filter(|r| !held.contains(r)) {
                println!("    ⚠ nothing read so far is called {repo}");
            }
        }
    }
}
