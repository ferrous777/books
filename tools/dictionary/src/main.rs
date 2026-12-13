//! books-dictionary: JMdict + KANJIDIC2 → dictionary.sqlite for the books app.

use std::path::PathBuf;
use std::process::ExitCode;

use anyhow::Result;
use clap::Parser;

use books_dictionary::{db, jmdict, kanjidic, open};

/// Build the books dictionary database from JMdict and KANJIDIC2.
///
/// Download the source files from the EDRDG first:
///   https://www.edrdg.org/jmdict/edict_doc.html  (JMdict_e.gz, English only)
///   https://www.edrdg.org/kanjidic/kanjd2index_legacy.html  (kanjidic2.xml.gz)
#[derive(Parser, Debug)]
#[command(version)]
struct Args {
    /// JMdict file (JMdict_e or JMdict, plain or .gz).
    #[arg(long)]
    jmdict: PathBuf,

    /// KANJIDIC2 file (kanjidic2.xml, plain or .gz).
    #[arg(long)]
    kanjidic: PathBuf,

    /// Database to write.
    #[arg(long, default_value = "dictionary.sqlite")]
    out: PathBuf,

    /// Build the copy bundled in the app: without the English full-text index, which the
    /// app does not use, and with the commonest words for each kanji.
    #[arg(long)]
    app: bool,
}

fn run(args: Args) -> Result<()> {
    eprintln!("Reading {} …", args.jmdict.display());
    let dict = jmdict::parse(open(&args.jmdict)?)?;
    eprintln!(
        "  {} entries, {} tag codes",
        dict.entries.len(),
        dict.tags.len()
    );

    eprintln!("Reading {} …", args.kanjidic.display());
    let (kanji, version) = kanjidic::parse(open(&args.kanjidic)?)?;
    eprintln!("  {} kanji", kanji.len());

    let file_name = |p: &PathBuf| {
        p.file_name()
            .map(|n| n.to_string_lossy().into_owned())
            .unwrap_or_default()
    };
    let mut sources = vec![
        ("jmdict_file", file_name(&args.jmdict)),
        ("kanjidic_file", file_name(&args.kanjidic)),
    ];
    if let Some(v) = version {
        sources.push(("kanjidic_version", v));
    }

    eprintln!("Writing {} …", args.out.display());
    let variant = if args.app {
        db::Variant::App
    } else {
        db::Variant::Full
    };
    db::write_variant(&args.out, &dict, &kanji, &sources, variant)?;
    let size = std::fs::metadata(&args.out)?.len();
    eprintln!("Done: {:.1} MB", size as f64 / 1_000_000.0);
    Ok(())
}

fn main() -> ExitCode {
    match run(Args::parse()) {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            eprintln!("Error: {e:#}");
            ExitCode::FAILURE
        }
    }
}
