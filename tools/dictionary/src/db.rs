//! Writes the dictionary SQLite database that ships inside the books app.
//!
//! Lookups the app makes:
//! - a dictionary form (from word splitting) → entries, via `forms`
//! - an English word → entries, via the `glosses_fts` full-text index (full build only)
//! - a kanji → readings, meanings, grade, strokes, via `kanji`
//! - a kanji → common words written with it, via `kanji_words` (app build only)

use std::collections::{BTreeMap, HashSet};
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

/// The English full-text index. Left out of the app build: the app never searches by English.
const FTS_SCHEMA: &str = "CREATE VIRTUAL TABLE glosses_fts \
    USING fts5 (gloss, entry_id UNINDEXED, tokenize = 'porter unicode61');";
const FTS_INSERT: &str = "INSERT INTO glosses_fts (gloss, entry_id) VALUES (?1, ?2)";

/// The commonest words written with each kanji, most common first, for kanji breakdowns.
/// Only in the app build. word: the written form that holds the kanji.
const KANJI_WORDS_SCHEMA: &str = "CREATE TABLE kanji_words (
    literal   TEXT NOT NULL,
    position  INTEGER NOT NULL,
    entry_id  INTEGER NOT NULL REFERENCES entries(id),
    word      TEXT NOT NULL,
    PRIMARY KEY (literal, position)
) WITHOUT ROWID;";

/// How many words are kept for each kanji in `kanji_words`.
pub const WORDS_PER_KANJI: usize = 6;

/// Which database to build.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub enum Variant {
    /// Everything, including the English full-text index.
    #[default]
    Full,
    /// The copy bundled in the app: no English full-text index, which the app does not
    /// use and which is a fifth of the file, plus `kanji_words`, so a kanji's common words
    /// are a keyed lookup and not a scan of every written form.
    App,
}

impl Variant {
    pub fn name(self) -> &'static str {
        match self {
            Variant::Full => "full",
            Variant::App => "app",
        }
    }
}

fn json(list: &[String]) -> String {
    serde_json::to_string(list).expect("strings serialize")
}

fn is_common(priority: &[String]) -> bool {
    priority
        .iter()
        .any(|p| matches!(p.as_str(), "ichi1" | "news1" | "spec1" | "spec2" | "gai1"))
}

/// Builds the full database at `path`, replacing any file already there.
pub fn write(
    path: &Path,
    dict: &JmDict,
    kanji: &[Kanji],
    sources: &[(&str, String)],
) -> Result<()> {
    write_variant(path, dict, kanji, sources, Variant::Full)
}

/// A word that could be listed for a kanji: (not common, rank, length, entry id, written
/// form). Sorting these puts common words first, then the commoner, then the shorter.
type Candidate = (bool, u32, usize, u32, String);

/// The commonest words written with each kanji that has an entry in `kanji`: for each,
/// up to `WORDS_PER_KANJI` (entry id, written form), most common first. Only words with a
/// frequency marker count, so a rare kanji may have none.
fn kanji_words(dict: &JmDict, kanji: &[Kanji]) -> BTreeMap<String, Vec<(u32, String)>> {
    let known: HashSet<&str> = kanji.iter().map(|k| k.literal.as_str()).collect();
    let mut candidates: BTreeMap<String, Vec<Candidate>> = BTreeMap::new();
    for e in &dict.entries {
        let rank = e.rank();
        if rank >= 99 {
            continue;
        }
        let mut seen: HashSet<char> = HashSet::new();
        for form in &e.kanji {
            for ch in form.text.chars() {
                let mut buffer = [0u8; 4];
                let literal: &str = ch.encode_utf8(&mut buffer);
                // The first written form holding the kanji is the one shown.
                if !known.contains(literal) || !seen.insert(ch) {
                    continue;
                }
                candidates.entry(literal.to_owned()).or_default().push((
                    !is_common(&form.priority),
                    rank,
                    form.text.chars().count(),
                    e.id,
                    form.text.clone(),
                ));
            }
        }
    }
    candidates
        .into_iter()
        .map(|(literal, mut words)| {
            words.sort();
            words.truncate(WORDS_PER_KANJI);
            let words = words.into_iter().map(|w| (w.3, w.4)).collect();
            (literal, words)
        })
        .collect()
}

/// Builds the database at `path`, replacing any file already there.
pub fn write_variant(
    path: &Path,
    dict: &JmDict,
    kanji: &[Kanji],
    sources: &[(&str, String)],
    variant: Variant,
) -> Result<()> {
    if path.exists() {
        std::fs::remove_file(path).with_context(|| format!("removing old {}", path.display()))?;
    }
    let mut conn = Connection::open(path)?;
    conn.execute_batch("PRAGMA journal_mode = OFF; PRAGMA synchronous = OFF;")?;
    conn.execute_batch(SCHEMA)?;
    conn.execute_batch(match variant {
        Variant::Full => FTS_SCHEMA,
        Variant::App => KANJI_WORDS_SCHEMA,
    })?;

    let tx = conn.transaction()?;
    {
        let mut meta = tx.prepare("INSERT INTO meta (key, value) VALUES (?1, ?2)")?;
        meta.execute(params!["schema_version", SCHEMA_VERSION.to_string()])?;
        meta.execute(params!["variant", variant.name()])?;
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
        let mut fts = if variant == Variant::Full {
            Some(tx.prepare(FTS_INSERT)?)
        } else {
            None
        };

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
                if let Some(fts) = fts.as_mut() {
                    fts.execute(params![s.glosses.join("; "), e.id])?;
                }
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

        if variant == Variant::App {
            let mut word = tx.prepare(
                "INSERT INTO kanji_words (literal, position, entry_id, word) VALUES (?1, ?2, ?3, ?4)",
            )?;
            for (literal, words) in kanji_words(dict, kanji) {
                for (position, (entry_id, form)) in words.iter().enumerate() {
                    word.execute(params![literal, position, entry_id, form])?;
                }
            }
        }
    }
    tx.commit()?;
    if variant == Variant::Full {
        conn.execute_batch("INSERT INTO glosses_fts (glosses_fts) VALUES ('optimize');")?;
    }
    conn.execute_batch("VACUUM; ANALYZE;")?;
    Ok(())
}
