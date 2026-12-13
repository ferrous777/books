# books-dictionary

Builds `dictionary.sqlite`, the Japanese dictionary bundled with books for study mode: word meanings and dictionary forms from **JMdict**, and kanji readings, meanings, grade and stroke counts from **KANJIDIC2**.

## Build the database

1. Download the source files from the Electronic Dictionary Research and Development Group (EDRDG):
   - `JMdict_e.gz` (English-only JMdict): https://www.edrdg.org/jmdict/edict_doc.html
   - `kanjidic2.xml.gz`: https://www.edrdg.org/kanjidic/kanjd2index_legacy.html
2. Run:

```bash
cargo run --release -- --jmdict JMdict_e.gz --kanjidic kanjidic2.xml.gz --out dictionary.sqlite
```

Both plain and gzipped files work. The output replaces any existing file.

For the copy bundled in the app, add `--app` and write to `Books/Resources/dictionary.sqlite`:

```bash
cargo run --release -- --jmdict JMdict_e.gz --kanjidic kanjidic2.xml.gz \
  --out ../../Books/Resources/dictionary.sqlite --app
```

`--app` leaves out `glosses_fts`, which the app does not use and which is a fifth of the file, and adds `kanji_words`. `meta.variant` says which build a file is: `full` or `app`.

## What's in the database

| Table | Holds | The app uses it to |
| --- | --- | --- |
| `forms` | Every written form and kana reading of each entry, with common-word flags | Look up a dictionary form from word splitting |
| `senses` | Meanings: English glosses, part of speech, usage, field and dialect codes (JSON arrays) | Show what a word means and how it conjugates |
| `glosses_fts` | Full-text index over the glosses (Porter stemming). Full build only | Search by English (not used by the app) |
| `kanji_words` | Up to six of the commonest words written with each kanji, commonest first. App build only | List common words in a kanji breakdown |
| `entries` | One row per JMdict entry with a frequency rank (lower is more common) | Order results |
| `tags` | Descriptions for every code, from the JMdict DTD (`v1` → "Ichidan verb") | Explain codes in the grammar lesson |
| `kanji` | On and kun readings, meanings, nanori, grade, strokes, frequency, JLPT level, radical | Kanji breakdowns |
| `meta` | Schema version, source file names, KANJIDIC2 version, and the attribution text | Show the required credit |

## Licence

JMdict and KANJIDIC2 are the property of the EDRDG and are used under its licence (Creative Commons Attribution-ShareAlike 4.0). The app must show the attribution stored in `meta.attribution`, for example on an About screen. See https://www.edrdg.org/edrdg/licence.html.

## Tests

```bash
cargo test
```

`tests/fixtures/` holds small files in the JMdict and KANJIDIC2 formats, written for the tests.
