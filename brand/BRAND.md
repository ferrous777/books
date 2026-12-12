# Brand

A reader for public-domain books that can read them aloud. The look borrows from an old
library binding: oxblood leather, gilt tooling, and a page you can read for hours.

## Mark

An open book in gilt line, with a ribbon bookmark hanging from the spine and the arcs of
a voice beside it: a book you can listen to. `icon.svg` is the source; the PNGs in the app's
asset catalog are rendered from it with `rsvg-convert -w 1024`.

| File | Use |
| --- | --- |
| `icon.svg` / `icon.png` | App icon, light |
| `icon-dark.svg` / `icon-dark.png` | App icon, dark appearance (near-black binding) |
| `icon-tinted.svg` / `icon-tinted.png` | App icon, tinted appearance (white on black, iOS tints it) |

Keep the mark gilt on oxblood or on near-black. Don't put it on the paper colour, and don't
recolour the ribbon apart from the book.

## Colour

| Role | Light | Dark | Notes |
| --- | --- | --- | --- |
| Primary (oxblood) | `#6E2130` | `#D98A96` | Buttons, the app's tint |
| Secondary (gilt) | `#8A6A1F` | `#D9B45A` | Selected states; the mark |
| Accent (verdigris) | `#2E6B6B` | `#7FB8B3` | Links, read-aloud highlight |
| Paper | `#F5F0E8` | `#141011` | Background |
| Ink | `#2A1E20` | `#EDE6DE` | Text |

The asset catalog's accent colour is oxblood in light mode and gilt in dark mode.
Once SwiftUIKit 1.1.0 is tagged, the app switches from `.theme(.washi)` to
`.theme(.brand(.books, headingDesign: .serif))` with these values.

## Type

Book text is set in the reader's chosen face. App chrome uses the system sans; headings
use the system serif (New York), which suits a reader and pairs with the gilt.

## Voice

Plain and quiet, like a good librarian: "Read aloud", "Add to library", "No books match.
Try fewer filters." No exclamation marks, no cleverness.
