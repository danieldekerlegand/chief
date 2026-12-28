//! One view out of every copy: `chief.view/v1`.

use std::cmp::Reverse;
use std::collections::{BTreeMap, BTreeSet};

use serde_json::{json, Map, Value};

use crate::clock::{self, SKEW};
use crate::machine::{Copy, Document, Repo};
use crate::pick::text;

pub const VERSION: &str = "chief.view/v1";
/// chief writes its snapshot every 30 seconds, and the host asks as often.
const CURRENT: i64 = 2 * 60;

/// What the host holds from one machine, or from GitHub.
#[derive(Clone, Debug, Default)]
pub struct Source {
    pub name: String,
    /// It answered when it was last asked.
    pub live: bool,
    /// When it last answered, by the host's own clock.
    pub heard_at: Option<i64>,
    pub problem: Option<String>,
    pub document: Option<Document>,
    /// What to say beside a repo, by its key.
    pub notes: BTreeMap<String, String>,
}

impl Source {
    /// Is what chief said about this machine still so? Only then is a session that it
    /// calls active running.
    fn snapshot_is_current(&self, now: i64) -> bool {
        let at = self.document.as_ref().and_then(|d| d.snapshot_at);
        self.live && at.is_some_and(|at| (-SKEW..CURRENT).contains(&(now - at)))
    }
}

/// Loop rows of one repo that are shown. Each names its source, so many small ones that
/// a machine sends would become many large ones here.
const LANES: usize = 200;

/// The one name a repo has here. One with no origin belongs to its machine alone.
pub fn key(machine: &str, repo: &Repo) -> String {
    repo.origin.clone().unwrap_or_else(|| format!("{machine}/{}", repo.folder).to_lowercase())
}

/// How far to believe a record's own time: one from the future loses to any other,
/// even to one with no time at all.
fn when(record: &Map<String, Value>, field: &str, now: i64) -> (u8, i64) {
    match text(record, field).and_then(clock::parse) {
        Some(at) if at > now + SKEW => (0, at),
        Some(at) => (2, at),
        None => (1, 0),
    }
}

/// The view as `may_read` allows it. A repo that is not listed there is not mentioned.
pub fn view(sources: &[Source], may_read: &[String], now: i64) -> Value {
    let mut repos: BTreeMap<String, Vec<(&Source, &Repo)>> = BTreeMap::new();
    for source in sources {
        for repo in source.document.iter().flat_map(|d| &d.repos) {
            let key = key(&source.name, repo);
            if may_read.contains(&key) {
                repos.entry(key).or_default().push((source, repo));
            }
        }
    }
    let shown: BTreeSet<&str> = repos.values().flatten().map(|(s, _)| s.name.as_str()).collect();
    // A machine is named when it holds a repo this reader may see, or when nothing is
    // known about it yet.
    let machines: Vec<Value> = (sources.iter())
        .filter(|s| s.document.is_none() || shown.contains(s.name.as_str()))
        .map(|s| {
            json!({
                "name": s.name,
                "live": s.live,
                // Left out while it answers, or the view would change with every round.
                "heardAt": s.heard_at.filter(|_| !s.live),
                "problem": s.problem,
                "program": s.document.as_ref().map(|d| &d.program),
                "observer": s.document.as_ref().and_then(|d| d.observer.as_ref()).map(|o| json!({
                    "problem": o.problem,
                    "current": s.snapshot_is_current(now),
                    // As with `heardAt`, only once it stands still.
                    "writtenAt": s.document.as_ref().and_then(|d| d.snapshot_at).filter(|_| !s.snapshot_is_current(now)),
                    "leftOut": o.left_out,
                })),
                "unreadRepos": s.document.as_ref().map_or(0, |d| d.problems.len()),
            })
        })
        .collect();
    let repos: Vec<Value> = repos.iter().map(|(key, held)| repo(key, held, now)).collect();
    json!({ "schemaVersion": VERSION, "machines": machines, "repos": repos })
}

fn repo(key: &str, held: &[(&Source, &Repo)], now: i64) -> Value {
    let mut copies: Vec<(&Source, &Copy)> = held.iter().flat_map(|(s, r)| r.copies.iter().map(move |c| (*s, c))).collect();
    // In the order that settles a tie, so the first of the newest is the one.
    copies.sort_by_key(|(source, copy)| (!copy.default, &copy.branches, copy.working_tree, &source.name));
    let newest = |only_default: bool| {
        let of = copies.iter().filter(|(_, c)| c.default || !only_default);
        of.min_by_key(|(_, c)| Reverse(when(&c.tracker, "updated", now))).copied()
    };
    let (chosen, default) = (newest(false), newest(true));

    // Loop rows carry a time of their own, so each comes from its own newest copy.
    let mut lanes = Vec::new();
    for (n, (source, copy)) in copies.iter().enumerate() {
        for row in copy.tracker.get("loops").and_then(Value::as_array).into_iter().flatten().filter_map(Value::as_object) {
            let at = when(row, "updatedAt", now);
            let lane = row.get("id").map(Value::to_string).unwrap_or_default();
            lanes.push(((lane, Reverse(at), n), at.0 == 0, row, source, copy));
        }
    }
    lanes.sort_by(|a, b| a.0.cmp(&b.0));
    lanes.dedup_by(|a, b| a.0 .0 == b.0 .0);
    let loops_left_out = lanes.len().saturating_sub(LANES);
    if loops_left_out > 0 {
        // The newest are the ones that somebody looks for.
        lanes.sort_by_key(|lane| lane.0 .1);
        lanes.truncate(LANES);
        lanes.sort_by(|a, b| a.0.cmp(&b.0));
    }
    let loops: Vec<Value> = (lanes.into_iter())
        .map(|(_, ahead, row, source, copy)| {
            let mut row = row.clone();
            row.insert("clockAhead".into(), ahead.into());
            row.insert("source".into(), from(&source.name, copy, 1));
            Value::Object(row)
        })
        .collect();

    // A manifest can reach two machines through git, so the newest of each speaks.
    let mut loop_runs = Vec::new();
    for (source, repo) in held {
        for run in &repo.loop_runs {
            let at = when(run, "observedAt", now);
            let id = run.get("id").map(Value::to_string).unwrap_or_default();
            loop_runs.push((id, Reverse(at), &source.name, run));
        }
    }
    loop_runs.sort_by(|a, b| (&a.0, a.1, a.2).cmp(&(&b.0, b.1, b.2)));
    loop_runs.dedup_by(|a, b| a.0 == b.0);
    let loop_runs: Vec<Value> = (loop_runs.into_iter())
        .map(|(_, Reverse(at), machine, run)| {
            let mut run = on(machine, run);
            run["clockAhead"] = (at.0 == 0).into();
            run
        })
        .collect();
    // These happened on one machine each.
    let all = |of: fn(&Repo) -> &Vec<Map<String, Value>>| -> Vec<Value> {
        held.iter().flat_map(|(s, r)| of(r).iter().map(|record| on(&s.name, record))).collect()
    };

    // What a person would call different: not the time, nor the loop rows.
    let items = |copy: &Copy| {
        let mut tracker = copy.tracker.clone();
        tracker.retain(|k, _| k != "updated" && k != "loops");
        tracker
    };
    json!({
        "key": key,
        "tracker": chosen.map(|(_, c)| {
            let mut tracker = c.tracker.clone();
            tracker.remove("loops");
            tracker
        }),
        "source": chosen.map(|(s, c)| from(&s.name, c, 5)),
        "clockAhead": chosen.is_some_and(|(_, c)| when(&c.tracker, "updated", now).0 == 0),
        "defaultBranch": held.iter().find_map(|(_, r)| r.default_branch.clone()),
        // `null` when no machine has the default branch's own copy.
        "defaultDiffers": default.zip(chosen).map(|((_, d), (_, c))| items(d) != items(c)),
        "loops": loops,
        "loopsLeftOut": loops_left_out,
        "sessions": all(|r| &r.sessions),
        "runs": all(|r| &r.runs),
        "events": all(|r| &r.events),
        "recordsLeftOut": held.iter().map(|(_, r)| r.records_left_out).sum::<usize>(),
        "loopRuns": loop_runs,
        "machines": held.iter().map(|(s, _)| &s.name).collect::<BTreeSet<_>>(),
        "leftOut": held.iter().map(|(_, r)| r.left_out).sum::<usize>(),
        "unreadable": held.iter().filter(|(_, r)| !r.unreadable.is_empty())
            .map(|(s, r)| json!({ "machine": s.name, "branches": r.unreadable })).collect::<Vec<_>>(),
        "notes": held.iter().filter_map(|(s, _)| s.notes.get(key)).collect::<Vec<_>>(),
    })
}

/// `record`, with the machine it is about.
fn on(machine: &str, record: &Map<String, Value>) -> Value {
    let mut record = record.clone();
    record.insert("machine".into(), machine.into());
    Value::Object(record)
}

/// Where a copy came from, with up to `most` of its branches by name.
fn from(machine: &str, copy: &Copy, most: usize) -> Value {
    let named = copy.branches.len().min(most);
    let mut from = json!({ "machine": machine, "branches": copy.branches[..named], "workingTree": copy.working_tree });
    if copy.branches.len() > named {
        from["moreBranches"] = (copy.branches.len() - named).into();
    }
    from
}

#[cfg(test)]
mod tests {
    use super::*;

    const NOW: i64 = 1_800_000_000;

    /// `at` seconds before now, as a tracker would write it.
    fn ago(at: i64) -> String {
        let day = (NOW - at) / 86_400 - 20_820; // since 2027-01-02
        let of_day = (NOW - at).rem_euclid(86_400);
        format!("2027-01-{:02}T{:02}:{:02}:{:02}Z", 2 + day, of_day / 3600, of_day / 60 % 60, of_day % 60)
    }

    fn copy(branch: &str, updated: Option<i64>, title: &str, loops: &[(&str, i64, &str)]) -> Copy {
        let rows: Vec<Value> = loops
            .iter()
            .map(|(id, at, stage)| json!({ "id": id, "updatedAt": ago(*at), "stage": stage }))
            .collect();
        let mut tracker = json!({ "title": title, "items": [{ "id": title }], "loops": rows });
        if let Some(at) = updated {
            tracker["updated"] = ago(at).into();
        }
        let tracker = tracker.as_object().unwrap().clone();
        Copy { branches: vec![branch.into()], default: branch == "main", tracker, ..Copy::default() }
    }

    fn source(name: &str, origin: Option<&str>, copies: Vec<Copy>) -> Source {
        let repo = Repo { origin: origin.map(str::to_string), folder: "alpha".into(), copies, ..Repo::default() };
        let document = Some(Document { repos: vec![repo], ..Document::default() });
        Source { name: name.into(), live: true, heard_at: Some(NOW), document, ..Source::default() }
    }

    const ALPHA: &str = "github.com/me/alpha";

    fn seen(sources: &[Source]) -> Value {
        view(sources, &[ALPHA.to_string()], NOW)
    }

    #[test]
    fn the_test_clock_is_right() {
        for at in [0, 3600, 86_400, -86_400] {
            assert_eq!(clock::parse(&ago(at)), Some(NOW - at));
        }
    }

    #[test]
    fn a_snapshot_is_current_only_while_its_machine_answers() {
        let mut laptop = source("laptop", Some(ALPHA), vec![]);
        for (live, at, current) in [(true, Some(NOW), true), (false, Some(NOW), false), (true, Some(NOW - CURRENT), false), (true, None, false)] {
            laptop.live = live;
            laptop.document.as_mut().unwrap().snapshot_at = at;
            assert_eq!(laptop.snapshot_is_current(NOW), current, "{live} {at:?}");
        }
    }

    #[test]
    fn two_machines_on_two_branches_are_one_repo() {
        let v = seen(&[
            source("laptop", Some(ALPHA), vec![copy("main", Some(900), "old", &[("a", 900, "a-old"), ("b", 50, "b-new")])]),
            source("mini", Some(ALPHA), vec![copy("work", Some(60), "new", &[("a", 60, "a-new"), ("b", 800, "b-old")])]),
        ]);
        let repos = v["repos"].as_array().unwrap();
        assert_eq!(repos.len(), 1);
        let repo = &repos[0];
        assert_eq!(repo["tracker"]["title"], "new");
        assert_eq!(repo["source"], json!({ "machine": "mini", "branches": ["work"], "workingTree": false }));
        assert_eq!(repo["defaultDiffers"], true);
        assert_eq!(repo["machines"], json!(["laptop", "mini"]));
        assert!(repo["tracker"].get("loops").is_none(), "rows are chosen one by one");
        let rows: Vec<_> = repo["loops"].as_array().unwrap().iter()
            .map(|r| (r["stage"].as_str().unwrap(), r["source"]["machine"].as_str().unwrap())).collect();
        assert_eq!(rows, [("a-new", "mini"), ("b-new", "laptop")]);
    }

    #[test]
    fn a_copy_from_the_future_loses_even_to_one_with_no_time() {
        for honest in [Some(9_000), None] {
            let v = seen(&[
                source("laptop", Some(ALPHA), vec![copy("main", honest, "honest", &[("a", 9_000, "honest")])]),
                source("mini", Some(ALPHA), vec![copy("work", Some(-86_400), "wrong", &[("a", -86_400, "wrong")])]),
            ]);
            let repo = &v["repos"][0];
            assert_eq!((&repo["tracker"]["title"], &repo["clockAhead"]), (&json!("honest"), &json!(false)));
            assert_eq!((&repo["loops"][0]["stage"], &repo["loops"][0]["clockAhead"]), (&json!("honest"), &json!(false)));
        }
        // Alone it is shown, and marked. A few minutes ahead is only a clock.
        let v = seen(&[source("mini", Some(ALPHA), vec![copy("work", Some(-86_400), "wrong", &[("a", -240, "fine")])])]);
        assert_eq!(v["repos"][0]["clockAhead"], true);
        assert_eq!(v["repos"][0]["loops"][0]["clockAhead"], false);
    }

    #[test]
    fn a_tie_goes_to_the_default_branch_then_the_first_name() {
        let tied = |branch: &str| copy(branch, Some(60), branch, &[]);
        let v = seen(&[source("a", Some(ALPHA), vec![tied("early"), tied("main"), tied("late")])]);
        assert_eq!((&v["repos"][0]["tracker"]["title"], &v["repos"][0]["defaultDiffers"]), (&json!("main"), &json!(false)));
        let v = seen(&[source("a", Some(ALPHA), vec![tied("late")]), source("b", Some(ALPHA), vec![tied("early")])]);
        assert_eq!((&v["repos"][0]["tracker"]["title"], &v["repos"][0]["defaultDiffers"]), (&json!("early"), &Value::Null));
    }

    #[test]
    fn repos_without_an_origin_are_never_joined() {
        let sources = [source("Laptop", None, vec![copy("main", Some(1), "x", &[])]), source("mini", None, vec![])];
        let v = view(&sources, &["laptop/alpha".into(), "mini/alpha".into()], NOW);
        let keys: Vec<_> = v["repos"].as_array().unwrap().iter().map(|r| r["key"].clone()).collect();
        assert_eq!(keys, ["laptop/alpha", "mini/alpha"]);
        assert_eq!(v["repos"][1]["tracker"], Value::Null);
    }

    #[test]
    fn a_reader_is_told_nothing_about_other_repos() {
        let sources = [
            source("laptop", Some(ALPHA), vec![copy("main", Some(1), "alpha", &[])]),
            source("secret-box", Some("github.com/me/secret"), vec![copy("main", Some(1), "secret", &[])]),
        ];
        let v = seen(&sources).to_string();
        assert!(v.contains("alpha") && !v.contains("secret"), "{v}");
        assert_eq!(view(&sources, &[], NOW)["repos"], json!([]));
    }

    #[test]
    fn a_machine_that_is_off_keeps_its_last_copy_and_says_when() {
        let mut off = source("laptop", Some(ALPHA), vec![copy("main", Some(9_000), "alpha", &[])]);
        (off.live, off.heard_at) = (false, Some(NOW - 8_000));
        let v = seen(&[off]);
        assert_eq!((&v["machines"][0]["live"], &v["machines"][0]["heardAt"]), (&json!(false), &json!(NOW - 8_000)));
        assert_eq!(v["repos"][0]["tracker"]["title"], "alpha");
        // While it answers, the time is left out: it would change the view every round.
        let v = seen(&[source("laptop", Some(ALPHA), vec![])]);
        assert_eq!(v["machines"][0]["heardAt"], Value::Null);
    }
}
