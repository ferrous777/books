//! Writes the dictionary SQLite database that ships inside the books app.
//!
//! Lookups the app makes:
//! - a dictionary form (from word splitting) → entries, via `forms`
//! - an English word → entries, via the `glosses_fts` full-text index
//! - a kanji → readings, meanings, grade, strokes, via `kanji`

use std::path::Path;

use anyhow::{Context, Result};
use rusqlite::{Connection, params};

use crate::jmdict::JmDict;
use crate::kanjidic::Kanji;

pub const SCHEMA_VERSION: i64 = 1;

const SCHEMA: &str = r#"
CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);

-- One row per JMdict entry. rank: lower is more common (99 = no frequency data).
CREATE TABLE entries (id INTEGER PRIMARY KEY, rank INTEGER NOT NULL);

-- Every written form and reading of an entry, for lookup by surface text.
-- kind: 'kanji' or 'reading'. applies_to: JSON array of kanji forms a reading is limited to.
CREATE TABLE forms (
    entry_id    INTEGER NOT NULL REFERENCES entries(id),
    kind        TEXT NOT NULL CHECK (kind IN ('kanji', 'reading')),
    text        TEXT NOT NULL,
    position    INTEGER NOT NULL,
    common      INTEGER NOT NULL,
    applies_to  TEXT NOT NULL DEFAULT '[]',
    info        TEXT NOT NULL DEFAULT '[]'
);
CREATE INDEX forms_text ON forms (text);
CREATE INDEX forms_entry ON forms (entry_id, kind, position);

-- Meanings. pos, misc, field, dialect: JSON arrays of tag codes (see tags).
CREATE TABLE senses (
    entry_id    INTEGER NOT NULL REFERENCES entries(id),
    position    INTEGER NOT NULL,
    pos         TEXT NOT NULL,
    misc        TEXT NOT NULL,
    field       TEXT NOT NULL,
    dialect     TEXT NOT NULL,
    glosses     TEXT NOT NULL,
    info        TEXT NOT NULL,
    only_kanji  TEXT NOT NULL,
    only_reading TEXT NOT NULL,
    PRIMARY KEY (entry_id, position)
);

CREATE VIRTUAL TABLE glosses_fts USING fts5 (gloss, entry_id UNINDEXED, tokenize = 'porter unicode61');

-- Tag codes used in senses and forms, with their descriptions from the JMdict DTD.
CREATE TABLE tags (code TEXT PRIMARY KEY, description TEXT NOT NULL);

CREATE TABLE kanji (
    literal    TEXT PRIMARY KEY,
    grade      INTEGER,
    strokes    INTEGER,
    frequency  INTEGER,
    jlpt       INTEGER,
    radical    INTEGER,
    onyomi     TEXT NOT NULL,
    kunyomi    TEXT NOT NULL,
    nanori     TEXT NOT NULL,
    meanings   TEXT NOT NULL
);
"#;

fn json(list: &[String]) -> String {
    serde_json::to_string(list).expect("strings serialize")
}

fn is_common(priority: &[String]) -> bool {
    priority
        .iter()
        .any(|p| matches!(p.as_str(), "ichi1" | "news1" | "spec1" | "spec2" | "gai1"))
}

/// Builds the database at `path`, replacing any file already there.
pub fn write(
    path: &Path,
    dict: &JmDict,
    kanji: &[Kanji],
    sources: &[(&str, String)],
) -> Result<()> {
    if path.exists() {
        std::fs::remove_file(path).with_context(|| format!("removing old {}", path.display()))?;
    }
    let mut conn = Connection::open(path)?;
    conn.execute_batch("PRAGMA journal_mode = OFF; PRAGMA synchronous = OFF;")?;
    conn.execute_batch(SCHEMA)?;

    let tx = conn.transaction()?;
    {
        let mut meta = tx.prepare("INSERT INTO meta (key, value) VALUES (?1, ?2)")?;
        meta.execute(params!["schema_version", SCHEMA_VERSION.to_string()])?;
        meta.execute(params![
            "attribution",
            "This app uses the JMdict and KANJIDIC2 dictionary files. These files are the \
             property of the Electronic Dictionary Research and Development Group, and are used \
             in conformance with the Group's licence (https://www.edrdg.org/edrdg/licence.html)."
        ])?;
        for (key, value) in sources {
            meta.execute(params![key, value])?;
        }

        let mut tag = tx.prepare("INSERT INTO tags (code, description) VALUES (?1, ?2)")?;
        for (code, description) in &dict.tags {
            tag.execute(params![code, description])?;
        }

        let mut entry_stmt = tx.prepare("INSERT INTO entries (id, rank) VALUES (?1, ?2)")?;
        let mut form = tx.prepare(
            "INSERT INTO forms (entry_id, kind, text, position, common, applies_to, info) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)",
        )?;
        let mut sense = tx.prepare(
            "INSERT INTO senses (entry_id, position, pos, misc, field, dialect, glosses, info, only_kanji, only_reading)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10)",
        )?;
        let mut fts = tx.prepare("INSERT INTO glosses_fts (gloss, entry_id) VALUES (?1, ?2)")?;

        for e in &dict.entries {
            entry_stmt.execute(params![e.id, e.rank()])?;
            for (i, k) in e.kanji.iter().enumerate() {
                form.execute(params![
                    e.id,
                    "kanji",
                    k.text,
                    i,
                    is_common(&k.priority),
                    "[]",
                    json(&k.info)
                ])?;
            }
            for (i, r) in e.readings.iter().enumerate() {
                let applies_to = if r.no_kanji {
                    "[\"\"]".to_owned()
                } else {
                    json(&r.restricted_to)
                };
                form.execute(params![
                    e.id,
                    "reading",
                    r.text,
                    i,
                    is_common(&r.priority),
                    applies_to,
                    json(&r.info)
                ])?;
            }
            for (i, s) in e.senses.iter().enumerate() {
                sense.execute(params![
                    e.id,
                    i,
                    json(&s.pos),
                    json(&s.misc),
                    json(&s.field),
                    json(&s.dialect),
                    json(&s.glosses),
                    json(&s.info),
                    json(&s.restricted_to_kanji),
                    json(&s.restricted_to_reading),
                ])?;
                fts.execute(params![s.glosses.join("; "), e.id])?;
            }
        }

        let mut k_stmt = tx.prepare(
            "INSERT INTO kanji (literal, grade, strokes, frequency, jlpt, radical, onyomi, kunyomi, nanori, meanings)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10)",
        )?;
        for k in kanji {
            k_stmt.execute(params![
                k.literal,
                k.grade,
                k.strokes,
                k.frequency,
                k.jlpt,
                k.radical,
                json(&k.on),
                json(&k.kun),
                json(&k.nanori),
                json(&k.meanings)
            ])?;
        }
    }
    tx.commit()?;
    conn.execute_batch(
        "INSERT INTO glosses_fts (glosses_fts) VALUES ('optimize'); VACUUM; ANALYZE;",
    )?;
    Ok(())
}
