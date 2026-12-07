//! Builds the Japanese dictionary database bundled with books (study mode:
//! word meanings, dictionary forms, kanji breakdowns) from the EDRDG's JMdict
//! and KANJIDIC2 files.

pub mod db;
pub mod jmdict;
pub mod kanjidic;

use std::fs::File;
use std::io::{BufRead, BufReader};
use std::path::Path;

use anyhow::{Context, Result};

/// Opens a file for reading, decompressing it when the name ends in `.gz`.
pub fn open(path: &Path) -> Result<Box<dyn BufRead>> {
    let file = File::open(path).with_context(|| format!("opening {}", path.display()))?;
    if path.extension().is_some_and(|e| e == "gz") {
        Ok(Box::new(BufReader::new(flate2::read::GzDecoder::new(file))))
    } else {
        Ok(Box::new(BufReader::new(file)))
    }
}
