//! Streaming parser for KANJIDIC2 (the EDRDG kanji dictionary).

use std::io::BufRead;

use anyhow::{Context, Result};
use quick_xml::Reader;
use quick_xml::events::Event;

#[derive(Debug, Clone, Default, PartialEq)]
pub struct Kanji {
    pub literal: String,
    pub grade: Option<u8>,
    pub strokes: Option<u8>,
    /// Newspaper frequency rank, 1 = most common, among the 2,500 most used.
    pub frequency: Option<u16>,
    /// Old JLPT level (4 = easiest, 1 = hardest).
    pub jlpt: Option<u8>,
    pub radical: Option<u16>,
    /// On'yomi in katakana.
    pub on: Vec<String>,
    /// Kun'yomi in hiragana; a dot marks where okurigana start (た.べる).
    pub kun: Vec<String>,
    /// Name readings.
    pub nanori: Vec<String>,
    /// English meanings.
    pub meanings: Vec<String>,
}

/// Reads every character in a KANJIDIC2 file. Returns the characters and the
/// database version from the header.
pub fn parse<R: BufRead>(input: R) -> Result<(Vec<Kanji>, Option<String>)> {
    let mut reader = Reader::from_reader(input);
    reader.config_mut().trim_text(true);

    let mut out = Vec::new();
    let mut version = None;
    let mut buf = Vec::new();
    let mut path: Vec<Vec<u8>> = Vec::new();
    let mut k = Kanji::default();
    let mut r_type = String::new();
    let mut m_english = true;
    let mut rad_classical = false;

    loop {
        let event = reader
            .read_event_into(&mut buf)
            .with_context(|| format!("KANJIDIC2 XML error at byte {}", reader.buffer_position()))?;
        match event {
            Event::Start(e) => {
                let attr = |name: &[u8]| {
                    e.attributes()
                        .flatten()
                        .find(|a| a.key.as_ref() == name)
                        .map(|a| String::from_utf8_lossy(&a.value).into_owned())
                };
                match e.name().as_ref() {
                    b"character" => k = Kanji::default(),
                    b"reading" => r_type = attr(b"r_type").unwrap_or_default(),
                    b"meaning" => m_english = attr(b"m_lang").is_none_or(|l| l == "en"),
                    b"rad_value" => {
                        rad_classical = attr(b"rad_type").as_deref() == Some("classical")
                    }
                    _ => {}
                }
                path.push(e.name().as_ref().to_vec());
            }
            Event::Text(t) => {
                let text = t.unescape()?.into_owned();
                match path.last().map(Vec::as_slice) {
                    Some(b"literal") => k.literal = text,
                    Some(b"grade") => k.grade = text.parse().ok(),
                    Some(b"stroke_count") if k.strokes.is_none() => k.strokes = text.parse().ok(),
                    Some(b"freq") => k.frequency = text.parse().ok(),
                    Some(b"jlpt") => k.jlpt = text.parse().ok(),
                    Some(b"rad_value") if rad_classical => k.radical = text.parse().ok(),
                    Some(b"reading") if r_type == "ja_on" => k.on.push(text),
                    Some(b"reading") if r_type == "ja_kun" => k.kun.push(text),
                    Some(b"nanori") => k.nanori.push(text),
                    Some(b"meaning") if m_english => k.meanings.push(text),
                    Some(b"database_version") => version = Some(text),
                    _ => {}
                }
            }
            Event::End(e) => {
                if e.name().as_ref() == b"character" {
                    out.push(std::mem::take(&mut k));
                }
                path.pop();
            }
            Event::Eof => break,
            _ => {}
        }
        buf.clear();
    }
    Ok((out, version))
}
