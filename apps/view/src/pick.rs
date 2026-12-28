//! Copying named fields out of a record, and nothing else.
//!
//! What a machine publishes is decided by the tables here and not by what a file
//! holds: a field someone adds to a tracker later stays on the machine until it is
//! added here too. The host applies the same tables to what it receives, so a
//! machine that has been taken over can send wrong values but no new shapes.

use chief_net::sha256;
use serde_json::{Map, Value};

#[derive(Debug)]
pub struct Field(&'static str, Kind);

#[derive(Debug)]
pub enum Kind {
    /// Text, a number, or true/false.
    Plain,
    /// The name of a record, or a reference to one. One that holds a path is hashed.
    Id,
    /// A list of text.
    Texts,
    /// One record.
    Record(&'static [Field]),
    /// A list of records.
    List(&'static [Field]),
}

use Kind::{Id, List, Plain, Record, Texts};

/// Which fields this build knows, in short.
pub fn tables() -> String {
    let all = format!("{TRACKER:?}{SESSION:?}{RUN:?}{EVENT:?}{LOOP_RUN:?}");
    sha256::hex(all.as_bytes())[..16].into()
}

/// Records read from one list. A host holds what other machines send it in memory.
pub const LONGEST: usize = 2000;

/// The two have the same shape.
pub const TRACKER_VERSIONS: [&str; 2] = ["chief.readme-tracker/v0", "chief.readme-tracker/v1"];

/// `.github/roadmap/roadmap.json`.
pub const TRACKER: &[Field] = &[
    Field("title", Plain),
    Field("updated", Plain),
    Field("waves", List(&[Field("id", Id), Field("theme", Plain), Field("focus", Plain)])),
    Field("items", List(ITEM)),
    Field("loops", List(LOOP)),
];

const ITEM: &[Field] = &[
    Field("id", Id),
    Field("wave", Id),
    Field("title", Plain),
    Field("status", Plain),
    Field("category", Plain),
    Field("target", Plain),
    Field("note", Plain),
    Field("doneAt", Plain),
    Field("rounds", List(ROUND)),
    Field("shots", List(&[Field("before", Plain), Field("after", Plain), Field("caption", Plain)])),
];

const ROUND: &[Field] = &[
    Field("at", Plain),
    Field("score", Plain),
    Field("blockers", Plain),
    Field("majors", Plain),
    Field("note", Plain),
];

const LOOP: &[Field] = &[
    Field("id", Id),
    Field("title", Plain),
    Field("status", Plain),
    Field("item", Id),
    Field("stage", Plain),
    Field("round", Plain),
    Field("harness", Plain),
    Field("machine", Plain),
    Field("summary", Plain),
    Field("updatedAt", Plain),
];

/// An observation's own fields, and those from its `attributes`. They are carried as
/// one flat record.
#[derive(Debug)]
pub struct Observed {
    own: &'static [Field],
    attributes: &'static [Field],
}

/// Of kind `native-session`. Not when it changed: for Claude that is when chief looked.
pub const SESSION: &[Field] = &[
    Field("id", Id),
    Field("provider", Plain),
    Field("status", Plain),
    Field("title", Plain),
    Field("startedAt", Plain),
    Field("endedAt", Plain),
];

/// Of kind `legacy-run`: one `chief run`.
pub const RUN: Observed = Observed {
    own: &[
        Field("id", Id),
        Field("status", Plain),
        Field("title", Plain),
        Field("startedAt", Plain),
        Field("updatedAt", Plain),
    ],
    attributes: &[
        Field("processAlive", Plain),
        Field("lastEvent", Plain),
        Field("model", Plain),
        Field("tasklists", Texts),
    ],
};

/// Of kind `activity-event`.
pub const EVENT: Observed = Observed {
    own: &[Field("id", Id), Field("status", Plain), Field("updatedAt", Plain)],
    attributes: &[
        Field("runId", Id),
        Field("event", Plain),
        Field("tasklist", Plain),
        Field("story", Plain),
        // One of three words; `detail` beside it is free text and stays.
        Field("refusal", Plain),
    ],
};

/// `chief.loop-run/v1`.
pub const LOOP_RUN: &[Field] = &[
    Field("id", Id),
    Field("title", Plain),
    Field("status", Plain),
    Field("observedAt", Plain),
    Field("startedAt", Plain),
    Field("startedAtPrecision", Plain),
    Field("runtime", Record(RUNTIME)),
    Field("lanes", List(LANE)),
    Field("findings", List(FINDING)),
    Field("operatorDecisions", List(DECISION)),
];

const RUNTIME: &[Field] = &[
    Field("activeSeconds", Plain),
    Field("activeApproximate", Plain),
    Field("pausedSeconds", Plain),
    Field("pausedSecondsKnown", Plain),
    Field("pauseReasons", Texts),
    Field("summary", Plain),
];

const LANE: &[Field] = &[
    Field("id", Id),
    Field("title", Plain),
    Field("status", Plain),
    Field("estimate", Plain),
    Field("dependsOn", List(PLACE)),
    Field("summary", Plain),
    Field("progress", Record(PROGRESS)),
    Field("stages", List(STAGE)),
];

const PROGRESS: &[Field] = &[
    Field("metric", Plain),
    Field("completed", Plain),
    Field("total", Plain),
    Field("percent", Plain),
    Field("passed", Plain),
    Field("capped", Plain),
];

const STAGE: &[Field] = &[
    Field("id", Id),
    Field("title", Plain),
    Field("status", Plain),
    Field("estimate", Plain),
    Field("dependsOn", List(PLACE)),
    Field("roundSummary", Record(ROUNDS)),
    Field("result", Record(&[Field("summary", Plain)])),
    Field("rounds", List(LOOP_ROUND)),
];

const ROUNDS: &[Field] = &[
    Field("observed", Plain),
    Field("void", Plain),
    Field("current", Plain),
    Field("cap", Plain),
];

const LOOP_ROUND: &[Field] = &[
    Field("id", Id),
    Field("number", Plain),
    Field("status", Plain),
    Field("phase", Plain),
    Field("startedAt", Plain),
    Field("completedAt", Plain),
    Field("summary", Plain),
];

const FINDING: &[Field] = &[
    Field("id", Id),
    Field("kind", Plain),
    Field("severity", Plain),
    Field("status", Plain),
    Field("title", Plain),
    Field("summary", Plain),
    Field("links", Record(PLACE)),
];

const DECISION: &[Field] = &[
    Field("id", Id),
    Field("status", Plain),
    Field("title", Plain),
    Field("question", Plain),
    Field("requestedAt", Plain),
    Field("resolvedAt", Plain),
    Field("links", Record(PLACE)),
];

const PLACE: &[Field] = &[Field("laneId", Id), Field("stageId", Id), Field("roundId", Id)];

/// The named fields of `record`. A value of another shape is left out, and so is a
/// listed record that is not one.
pub fn pick(record: &Map<String, Value>, fields: &[Field]) -> Map<String, Value> {
    let mut out = Map::new();
    for Field(name, kind) in fields {
        let picked = match (kind, record.get(*name)) {
            (Id, Some(Value::String(id))) if id.contains(['/', '\\']) => Value::String(hashed(id)),
            (Plain | Id, Some(v @ (Value::String(_) | Value::Number(_) | Value::Bool(_)))) => v.clone(),
            (Texts, Some(Value::Array(texts))) => texts.iter().take(LONGEST).filter(|t| t.is_string()).cloned().collect(),
            (Record(of), Some(Value::Object(one))) => Value::Object(pick(one, of)),
            (List(of), Some(Value::Array(records))) => {
                records.iter().take(LONGEST).filter_map(Value::as_object).map(|r| Value::Object(pick(r, of))).collect()
            }
            _ => continue,
        };
        out.insert((*name).to_string(), picked);
    }
    out
}

/// An observation as it may leave the machine. The host reads the flat record that
/// this makes with `attributes` the record itself.
pub fn observed(record: &Map<String, Value>, fields: &Observed) -> Map<String, Value> {
    let attributes = record.get("attributes").and_then(Value::as_object).unwrap_or(record);
    let mut out = pick(attributes, fields.attributes);
    out.extend(pick(record, fields.own));
    out
}

/// An id that holds a path. A prefix like `chief:` stays, as chief names a run with it
/// in one place and without it in another.
fn hashed(id: &str) -> String {
    let plain = |p: &str| p.len() > 1 && p.bytes().all(|b| b.is_ascii_lowercase() || b == b'-');
    match id.split_once(':') {
        Some((prefix, rest)) if plain(prefix) => format!("{prefix}:{}", sha256::hex(rest.as_bytes())),
        _ => sha256::hex(id.as_bytes()),
    }
}

/// About how much memory the values in `bytes` take once they are parsed, besides the
/// text in them: a record, a list, and one more value in either.
pub fn weight(bytes: &[u8]) -> usize {
    let (mut count, mut in_text, mut escaped) = (0, false, false);
    for byte in bytes {
        match byte {
            _ if escaped => escaped = false,
            b'\\' => escaped = in_text,
            b'"' => in_text = !in_text,
            b'{' if !in_text => count += 1200,
            b'[' if !in_text => count += 150,
            b',' if !in_text => count += 60,
            _ => {}
        }
    }
    count
}

/// What reading `bytes` takes, the text included.
pub fn cost(bytes: &[u8]) -> usize {
    weight(bytes) + bytes.len()
}

/// The heaviest tracker that is read; this repo's own weighs a fortieth of it. Whoever can
/// push to a branch can write one.
pub const HEAVIEST: usize = 8 << 20;

/// A tracker file as it may leave the machine, or `None` for one this build cannot read.
pub fn tracker(bytes: &[u8]) -> Option<Map<String, Value>> {
    if cost(bytes) > HEAVIEST {
        return None;
    }
    let file: Map<String, Value> = serde_json::from_slice(bytes).ok()?;
    TRACKER_VERSIONS.contains(&file.get("schemaVersion")?.as_str()?).then(|| pick(&file, TRACKER))
}

/// Text at `key`, or nothing.
pub fn text<'a>(record: &'a Map<String, Value>, key: &str) -> Option<&'a str> {
    record.get(key)?.as_str()
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    /// `like` with a secret beside every field, at every level, and inside every
    /// value of a shape the table does not expect.
    fn salted(like: Value) -> Value {
        match like {
            Value::Object(mut o) => {
                o.values_mut().for_each(|v| *v = salted(v.take()));
                o.insert("extra".into(), json!("SECRET"));
                o.insert("nested".into(), json!({ "id": "SECRET", "title": ["SECRET"] }));
                Value::Object(o)
            }
            Value::Array(mut a) => {
                a.iter_mut().for_each(|v| *v = salted(v.take()));
                a.push(json!("SECRET"));
                a.push(json!(["SECRET"]));
                Value::Array(a)
            }
            plain => plain,
        }
    }

    #[test]
    fn only_the_named_fields_leave() {
        let file = json!({
            "schemaVersion": TRACKER_VERSIONS[1],
            "title": "alpha", "updated": "2026-12-25T00:00:00Z",
            "waves": [{ "id": 1, "theme": "t", "focus": "f" }],
            "items": [{
                "id": "a", "wave": 1, "title": "A", "status": "done", "category": "fix", "target": "x", "note": "n",
                "doneAt": "2026-12-25T00:00:00Z",
                "rounds": [{ "at": "2026-12-25T00:00:00Z", "score": 9, "blockers": 0, "majors": 0, "note": "ok" }],
                "shots": [{ "before": "b.jpg", "after": "a.jpg", "caption": "c" }],
            }],
            "loops": [{
                "id": "l", "title": "L", "status": "active", "item": "a", "stage": "build", "round": 2,
                "harness": "h", "machine": "m", "summary": "s", "updatedAt": "2026-12-25T00:00:00Z",
            }],
        });
        let mut whole = file.as_object().unwrap().clone();
        whole.remove("schemaVersion");
        let out = tracker(salted(file).to_string().as_bytes()).unwrap();
        assert_eq!(out, whole, "every named field, and no other");

        // A listed field that holds something else is no way out either.
        for field in ["title", "waves", "items", "loops"] {
            let odd = json!({ "schemaVersion": TRACKER_VERSIONS[1], field: { "deep": ["SECRET"] } });
            assert!(tracker(odd.to_string().as_bytes()).unwrap().is_empty(), "{field}");
        }
    }

    #[test]
    fn an_id_that_is_a_path_is_hashed_wherever_it_is_used() {
        let file = json!({
            "schemaVersion": TRACKER_VERSIONS[1],
            "items": [{ "id": "/Users/me/x" }],
            "loops": [{ "id": "C:\\me", "item": "/Users/me/x" }],
        });
        let out = tracker(file.to_string().as_bytes()).unwrap();
        assert_eq!(out["items"][0]["id"], out["loops"][0]["item"]);
        assert_eq!(out["items"][0]["id"], sha256::hex(b"/Users/me/x"));
        assert_eq!(pick(&out, TRACKER), out, "the host reads it unchanged");
        assert!(!Value::Object(out).to_string().contains("me"));
    }

    #[test]
    fn a_run_and_its_events_are_still_one_after_hashing() {
        let run = json!({ "id": "chief:/Users/me/run" });
        let event = json!({ "id": "chief-event:/Users/me/run:3", "attributes": { "runId": "/Users/me/run" } });
        let run = observed(run.as_object().unwrap(), &RUN);
        let event = observed(event.as_object().unwrap(), &EVENT);
        assert_eq!(run["id"], format!("chief:{}", event["runId"].as_str().unwrap()));
        assert!(!format!("{run:?}{event:?}").contains("Users"));
        assert_eq!(observed(&event, &EVENT), event, "the host reads it unchanged");
    }

    #[test]
    fn another_version_is_not_read() {
        for file in ["", "[]", "{}", r#"{"schemaVersion":1}"#, r#"{"schemaVersion":"chief.readme-tracker/v2"}"#] {
            assert!(tracker(file.as_bytes()).is_none(), "{file}");
        }
    }
}
