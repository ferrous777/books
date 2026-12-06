//! Streaming parser for JMdict (the EDRDG Japanese–multilingual dictionary).

use std::collections::BTreeMap;
use std::io::BufRead;

use anyhow::{Context, Result};
use quick_xml::Reader;
use quick_xml::escape::unescape;
use quick_xml::events::Event;

/// A written form such as 食べる.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct KanjiForm {
    pub text: String,
    /// Priority markers such as `ichi1`, `news1`, `nf12`.
    pub priority: Vec<String>,
    pub info: Vec<String>,
}

/// A reading in kana such as たべる.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct Reading {
    pub text: String,
    pub priority: Vec<String>,
    /// Only applies to these kanji forms; empty means all.
    pub restricted_to: Vec<String>,
    /// True when the reading is not a true reading of the kanji (`re_nokanji`).
    pub no_kanji: bool,
    pub info: Vec<String>,
}

#[derive(Debug, Clone, Default, PartialEq)]
pub struct Sense {
    /// Part-of-speech codes, such as `v1` or `n`.
    pub pos: Vec<String>,
    /// Usage codes, such as `uk` (usually written in kana).
    pub misc: Vec<String>,
    /// Field codes, such as `food`.
    pub field: Vec<String>,
    pub dialect: Vec<String>,
    /// English glosses.
    pub glosses: Vec<String>,
    pub info: Vec<String>,
    /// Only applies to these kanji forms / readings; empty means all.
    pub restricted_to_kanji: Vec<String>,
    pub restricted_to_reading: Vec<String>,
}

#[derive(Debug, Clone, Default, PartialEq)]
pub struct Entry {
    pub id: u32,
    pub kanji: Vec<KanjiForm>,
    pub readings: Vec<Reading>,
    pub senses: Vec<Sense>,
}

impl Entry {
    /// A frequency rank: lower is more common. Entries with no priority markers sort last.
    pub fn rank(&self) -> u32 {
        let markers = self
            .kanji
            .iter()
            .flat_map(|k| &k.priority)
            .chain(self.readings.iter().flat_map(|r| &r.priority));
        markers
            .filter_map(|m| match m.as_str() {
                "ichi1" | "news1" | "spec1" | "gai1" => Some(1),
                "ichi2" | "news2" | "spec2" | "gai2" => Some(3),
                nf if nf.starts_with("nf") => {
                    nf[2..].parse::<u32>().ok().map(|n| n.div_ceil(12) + 1)
                }
                _ => None,
            })
            .min()
            .unwrap_or(99)
    }
}

/// Text that is exactly one DTD entity (`&v1;`) becomes the entity name; other
/// text is unescaped normally.
fn decode(raw: &[u8]) -> Result<String> {
    let s = std::str::from_utf8(raw)?;
    let t = s.trim();
    if let Some(name) = t.strip_prefix('&').and_then(|r| r.strip_suffix(';'))
        && !name.is_empty()
        && name
            .chars()
            .all(|c| c.is_alphanumeric() || c == '-' || c == '_')
        && !matches!(name, "amp" | "lt" | "gt" | "quot" | "apos")
    {
        return Ok(name.to_owned());
    }
    Ok(unescape(s)?.into_owned())
}

/// Entity definitions from the DTD: code → description.
pub fn parse_entities(doctype: &str) -> BTreeMap<String, String> {
    let mut out = BTreeMap::new();
    let mut rest = doctype;
    while let Some(i) = rest.find("<!ENTITY") {
        rest = &rest[i + 8..];
        let mut parts = rest.trim_start().splitn(2, char::is_whitespace);
        let (Some(name), Some(after)) = (parts.next(), parts.next()) else {
            break;
        };
        let after = after.trim_start();
        if let Some(body) = after.strip_prefix('"') {
            if let Some(end) = body.find('"') {
                out.insert(name.to_owned(), body[..end].to_owned());
            }
        }
    }
    out
}

/// Parsed JMdict: entries plus the code descriptions from its DTD.
#[derive(Debug, Default)]
pub struct JmDict {
    pub entries: Vec<Entry>,
    pub tags: BTreeMap<String, String>,
}

/// Reads a whole JMdict file. Only English glosses are kept.
pub fn parse<R: BufRead>(input: R) -> Result<JmDict> {
    let mut reader = Reader::from_reader(input);
    reader.config_mut().trim_text(true);
    reader.config_mut().check_end_names = false;

    let mut out = JmDict::default();
    let mut buf = Vec::new();
    let mut path: Vec<String> = Vec::new();
    let mut entry = Entry::default();
    let mut kanji = KanjiForm::default();
    let mut reading = Reading::default();
    let mut sense = Sense::default();
    let mut gloss_english = true;

    loop {
        let event = reader
            .read_event_into(&mut buf)
            .with_context(|| format!("JMdict XML error at byte {}", reader.buffer_position()))?;
        match event {
            Event::DocType(d) => {
                out.tags = parse_entities(&String::from_utf8_lossy(&d));
            }
            Event::Start(e) => {
                let name = String::from_utf8_lossy(e.name().as_ref()).into_owned();
                match name.as_str() {
                    "entry" => entry = Entry::default(),
                    "k_ele" => kanji = KanjiForm::default(),
                    "r_ele" => reading = Reading::default(),
                    "sense" => sense = Sense::default(),
                    "gloss" => {
                        gloss_english = e
                            .attributes()
                            .flatten()
                            .find(|a| a.key.as_ref() == b"xml:lang")
                            .is_none_or(|a| a.value.as_ref() == b"eng");
                    }
                    _ => {}
                }
                path.push(name);
            }
            Event::Empty(e) => {
                if e.name().as_ref() == b"re_nokanji" {
                    reading.no_kanji = true;
                }
            }
            Event::Text(t) => {
                let text = decode(&t)?;
                match path.last().map(String::as_str) {
                    Some("ent_seq") => entry.id = text.parse().context("bad ent_seq")?,
                    Some("keb") => kanji.text = text,
                    Some("ke_pri") => kanji.priority.push(text),
                    Some("ke_inf") => kanji.info.push(text),
                    Some("reb") => reading.text = text,
                    Some("re_pri") => reading.priority.push(text),
                    Some("re_restr") => reading.restricted_to.push(text),
                    Some("re_inf") => reading.info.push(text),
                    Some("pos") => sense.pos.push(text),
                    Some("misc") => sense.misc.push(text),
                    Some("field") => sense.field.push(text),
                    Some("dial") => sense.dialect.push(text),
                    Some("s_inf") => sense.info.push(text),
                    Some("stagk") => sense.restricted_to_kanji.push(text),
                    Some("stagr") => sense.restricted_to_reading.push(text),
                    Some("gloss") if gloss_english => sense.glosses.push(text),
                    _ => {}
                }
            }
            Event::End(e) => {
                match e.name().as_ref() {
                    b"k_ele" => entry.kanji.push(std::mem::take(&mut kanji)),
                    b"r_ele" => entry.readings.push(std::mem::take(&mut reading)),
                    b"sense" => {
                        // JMdict leaves pos off later senses when it is the same as the one before.
                        if sense.pos.is_empty() {
                            if let Some(prev) = entry.senses.last() {
                                sense.pos = prev.pos.clone();
                            }
                        }
                        if !sense.glosses.is_empty() {
                            entry.senses.push(std::mem::take(&mut sense));
                        }
                    }
                    b"entry" => out.entries.push(std::mem::take(&mut entry)),
                    _ => {}
                }
                path.pop();
            }
            Event::Eof => break,
            _ => {}
        }
        buf.clear();
    }
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn entities_from_doctype() {
        let tags = parse_entities(
            r#"JMdict [ <!ENTITY v1 "Ichidan verb"> <!ENTITY v5k-s "Godan verb - Iku/Yuku special class"> ]"#,
        );
        assert_eq!(tags["v1"], "Ichidan verb");
        assert_eq!(tags["v5k-s"], "Godan verb - Iku/Yuku special class");
    }

    #[test]
    fn decoding() {
        assert_eq!(decode(b"&v1;").unwrap(), "v1");
        assert_eq!(decode(b"salt &amp; pepper").unwrap(), "salt & pepper");
        assert_eq!(decode(b"&amp;").unwrap(), "&");
    }

    #[test]
    fn ranks() {
        let e = Entry {
            kanji: vec![KanjiForm {
                priority: vec!["nf24".into()],
                ..Default::default()
            }],
            ..Default::default()
        };
        assert_eq!(e.rank(), 3);
        assert_eq!(Entry::default().rank(), 99);
    }
}
