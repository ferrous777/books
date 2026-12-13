//! Builds a database from the sample files and checks the lookups the app makes.

use std::path::{Path, PathBuf};
use std::process::Command;

use books_dictionary::{db, jmdict, kanjidic, open};
use rusqlite::Connection;

fn fixture(name: &str) -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("tests/fixtures")
        .join(name)
}

fn build() -> (tempfile::TempDir, Connection) {
    let dict = jmdict::parse(open(&fixture("JMdict_sample.xml")).unwrap()).unwrap();
    let (kanji, version) =
        kanjidic::parse(open(&fixture("kanjidic2_sample.xml")).unwrap()).unwrap();
    assert_eq!(version.as_deref(), Some("2026-340"));
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("dictionary.sqlite");
    db::write(
        &path,
        &dict,
        &kanji,
        &[("kanjidic_version", version.unwrap())],
    )
    .unwrap();
    let conn = Connection::open(&path).unwrap();
    (dir, conn)
}

#[test]
fn parses_jmdict() {
    let dict = jmdict::parse(open(&fixture("JMdict_sample.xml")).unwrap()).unwrap();
    assert_eq!(dict.entries.len(), 3);
    assert_eq!(dict.tags["v1"], "Ichidan verb");

    let taberu = &dict.entries[0];
    assert_eq!(taberu.id, 1358280);
    assert_eq!(taberu.kanji[0].text, "食べる");
    assert_eq!(taberu.kanji[0].priority, ["ichi1", "news1"]);
    assert_eq!(taberu.readings[0].text, "たべる");
    assert_eq!(taberu.senses[0].pos, ["v1", "vt"]);
    // The second sense inherits the part of speech.
    assert_eq!(taberu.senses[1].pos, ["v1", "vt"]);
    assert_eq!(taberu.senses[1].glosses.len(), 3);
    assert_eq!(taberu.rank(), 1);

    let iku = &dict.entries[1];
    assert_eq!(iku.readings[1].restricted_to, ["行く"]);
    assert_eq!(iku.senses[1].misc, ["uk"]);
    // Non-English glosses are dropped.
    assert_eq!(iku.senses[1].glosses, ["to proceed"]);

    let anko = &dict.entries[2];
    assert!(anko.kanji.is_empty());
    assert_eq!(anko.senses[0].field, ["food"]);
    assert_eq!(anko.senses[0].info, ["often used in wagashi"]);
    assert_eq!(anko.rank(), 99);
}

#[test]
fn parses_kanjidic() {
    let (kanji, _) = kanjidic::parse(open(&fixture("kanjidic2_sample.xml")).unwrap()).unwrap();
    assert_eq!(kanji.len(), 2);
    let k = &kanji[0];
    assert_eq!(k.literal, "食");
    assert_eq!(
        (k.grade, k.strokes, k.frequency, k.jlpt, k.radical),
        (Some(2), Some(9), Some(328), Some(4), Some(184))
    );
    assert_eq!(k.on, ["ショク", "ジキ"]);
    assert_eq!(k.kun, ["く.う", "た.べる"]);
    assert_eq!(k.meanings, ["eat", "food"]);
    assert_eq!(k.nanori, ["け"]);
    assert_eq!(kanji[1].grade, None);
}

#[test]
fn looks_up_a_dictionary_form() {
    let (_dir, conn) = build();
    let (id, reading): (i64, String) = conn
        .query_row(
            "SELECT f.entry_id, r.text FROM forms f
             JOIN forms r ON r.entry_id = f.entry_id AND r.kind = 'reading' AND r.position = 0
             WHERE f.text = '食べる'",
            [],
            |row| Ok((row.get(0)?, row.get(1)?)),
        )
        .unwrap();
    assert_eq!((id, reading.as_str()), (1358280, "たべる"));

    let glosses: String = conn
        .query_row(
            "SELECT glosses FROM senses WHERE entry_id = ?1 AND position = 0",
            [id],
            |r| r.get(0),
        )
        .unwrap();
    assert_eq!(glosses, r#"["to eat"]"#);

    // Readings find entries too.
    let by_reading: i64 = conn
        .query_row(
            "SELECT entry_id FROM forms WHERE text = 'あんこ'",
            [],
            |r| r.get(0),
        )
        .unwrap();
    assert_eq!(by_reading, 1000420);
}

#[test]
fn english_search_and_tags() {
    let (_dir, conn) = build();
    let hits: Vec<i64> = conn
        .prepare("SELECT entry_id FROM glosses_fts WHERE glosses_fts MATCH 'eating' ORDER BY rank")
        .unwrap()
        .query_map([], |r| r.get(0))
        .unwrap()
        .map(Result::unwrap)
        .collect();
    assert_eq!(hits, [1358280], "porter stemming matches 'eating' to 'eat'");
    let desc: String = conn
        .query_row("SELECT description FROM tags WHERE code = 'uk'", [], |r| {
            r.get(0)
        })
        .unwrap();
    assert_eq!(desc, "word usually written using kana alone");
}

#[test]
fn kanji_and_meta() {
    let (_dir, conn) = build();
    let (kun, strokes): (String, i64) = conn
        .query_row(
            "SELECT kunyomi, strokes FROM kanji WHERE literal = '食'",
            [],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .unwrap();
    assert_eq!((kun.as_str(), strokes), (r#"["く.う","た.べる"]"#, 9));
    let attribution: String = conn
        .query_row(
            "SELECT value FROM meta WHERE key = 'attribution'",
            [],
            |r| r.get(0),
        )
        .unwrap();
    assert!(attribution.contains("Electronic Dictionary Research and Development Group"));
}

#[test]
fn command_line_with_gzip() {
    let dir = tempfile::tempdir().unwrap();
    let gz = dir.path().join("JMdict_e.gz");
    {
        use std::io::Write;
        let mut enc = flate2::write::GzEncoder::new(
            std::fs::File::create(&gz).unwrap(),
            flate2::Compression::default(),
        );
        enc.write_all(&std::fs::read(fixture("JMdict_sample.xml")).unwrap())
            .unwrap();
        enc.finish().unwrap();
    }
    let out = dir.path().join("dict.sqlite");
    let status = Command::new(env!("CARGO_BIN_EXE_books-dictionary"))
        .arg("--jmdict")
        .arg(&gz)
        .arg("--kanjidic")
        .arg(fixture("kanjidic2_sample.xml"))
        .arg("--out")
        .arg(&out)
        .status()
        .unwrap();
    assert!(status.success());
    let n: i64 = Connection::open(&out)
        .unwrap()
        .query_row("SELECT count(*) FROM entries", [], |r| r.get(0))
        .unwrap();
    assert_eq!(n, 3);
}

#[test]
fn app_build_drops_the_english_index_and_lists_words_for_each_kanji() {
    let dir = tempfile::tempdir().unwrap();
    let out = dir.path().join("app.sqlite");
    let status = Command::new(env!("CARGO_BIN_EXE_books-dictionary"))
        .arg("--jmdict")
        .arg(fixture("JMdict_sample.xml"))
        .arg("--kanjidic")
        .arg(fixture("kanjidic2_sample.xml"))
        .arg("--out")
        .arg(&out)
        .arg("--app")
        .status()
        .unwrap();
    assert!(status.success());
    let conn = Connection::open(&out).unwrap();

    let tables: Vec<String> = conn
        .prepare("SELECT name FROM sqlite_schema WHERE name LIKE 'glosses_fts%'")
        .unwrap()
        .query_map([], |r| r.get(0))
        .unwrap()
        .map(Result::unwrap)
        .collect();
    assert!(tables.is_empty(), "no English index: {tables:?}");
    let variant: String = conn
        .query_row("SELECT value FROM meta WHERE key = 'variant'", [], |r| {
            r.get(0)
        })
        .unwrap();
    assert_eq!(variant, "app");

    // 食 is in the kanji table and 食べる has a frequency marker; 行 is not in the sample
    // kanji table, so it gets no words.
    let words: Vec<(String, i64, i64, String)> = conn
        .prepare(
            "SELECT literal, position, entry_id, word FROM kanji_words ORDER BY literal, position",
        )
        .unwrap()
        .query_map([], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)))
        .unwrap()
        .map(Result::unwrap)
        .collect();
    assert_eq!(words, [("食".to_owned(), 0, 1358280, "食べる".to_owned())]);

    // The dictionary-form lookup is unchanged.
    let n: i64 = conn
        .query_row(
            "SELECT count(*) FROM forms WHERE text = '食べる'",
            [],
            |r| r.get(0),
        )
        .unwrap();
    assert_eq!(n, 1);
}

#[test]
fn full_build_says_so() {
    let (_dir, conn) = build();
    let variant: String = conn
        .query_row("SELECT value FROM meta WHERE key = 'variant'", [], |r| {
            r.get(0)
        })
        .unwrap();
    assert_eq!(variant, "full");
}
