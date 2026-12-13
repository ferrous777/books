// Writes the table the app reads Aozora Bunko's notes on characters outside JIS X 0208
// with: every place in JIS X 0213 but those of JIS X 0208's kanji, and its character.
//
//     swift tools/jisx0213/make-table.swift > Books/Resources/jisx0213.tsv
//
// Run on a Mac: macOS can decode Shift_JIS-2004, which is how each place is turned into
// its character here. iOS cannot, which is why the app carries the table.
// Each line is plane-row-cell, a tab, and the character.

import Foundation

let shiftJIS2004 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
    CFStringEncoding(CFStringEncodings.shiftJIS_X0213.rawValue)))

func bytes(plane: Int, row: Int, cell: Int) -> [UInt8]? {
    let lead: Int
    switch plane {
    case 1:
        lead = row <= 62 ? (row + 0x101) / 2 : (row + 0x181) / 2
    case 2:
        switch row {
        case 1, 3, 4, 5, 8, 12, 13, 14, 15: lead = (row + 0x1DF) / 2 - (row / 8) * 3
        case 78...94: lead = (row + 0x19B) / 2
        default: return nil
        }
    default:
        return nil
    }
    let trail = row % 2 == 1 ? cell + (cell <= 63 ? 0x3F : 0x40) : cell + 0x9E
    return [UInt8(lead), UInt8(trail)]
}

var lines: [String] = []
for plane in 1...2 {
    for row in 1...94 {
        for cell in 1...94 {
            guard let bytes = bytes(plane: plane, row: row, cell: cell),
                  let character = String(data: Data(bytes), encoding: shiftJIS2004), character.count == 1,
                  // The kanji JIS X 0208 has, in rows 16 to 84, are typed as themselves in
                  // Aozora's files. Its symbols are kept: notes do point at rows 1 to 15.
                  !(plane == 1 && (16...84).contains(row) && String(data: Data(bytes), encoding: .shiftJIS) == character)
            else { continue }
            lines.append("\(plane)-\(row)-\(cell)\t\(character)")
        }
    }
}
print(lines.joined(separator: "\n"))
