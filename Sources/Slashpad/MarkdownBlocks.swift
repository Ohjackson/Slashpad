import Foundation

struct MarkdownListItem: Equatable, Sendable {
    /// Nesting level, 0 for the outermost.
    var depth: Int
    /// nil for a bullet.
    var number: Int?
    var text: String
}

enum MarkdownAlignment: Equatable, Sendable {
    case leading, center, trailing
}

/// An answer cut into the blocks the chat views draw. Inline styling stays in the text.
enum MarkdownBlock: Equatable, Sendable {
    case heading(level: Int, text: String)
    case paragraph(String)
    case list([MarkdownListItem])
    case quote([MarkdownBlock])
    case table(header: [String], alignments: [MarkdownAlignment], rows: [[String]])
    /// `isClosed` is false while the closing fence hasn't arrived.
    case code(language: String, text: String, isClosed: Bool)
    case rule

    static func parse(_ markdown: String) -> [MarkdownBlock] {
        parse(lines: markdown.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false).map(String.init), depth: 0)
    }

    /// Only web links are opened from an answer.
    static func isOpenableLink(_ url: URL) -> Bool {
        ["http", "https"].contains(url.scheme?.lowercased() ?? "")
    }

    private static func parse(lines: [String], depth: Int) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var paragraph: [String] = []
        var index = 0

        func endParagraph() {
            if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: "\n"))) }
            paragraph = []
        }

        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if let fence = Fence(line) {
                endParagraph()
                index += 1
                var code: [String] = []
                var closed = false
                while index < lines.count {
                    if fence.isClosed(by: lines[index]) {
                        closed = true
                        index += 1
                        break
                    }
                    code.append(fence.unindent(lines[index]))
                    index += 1
                }
                blocks.append(.code(language: fence.language, text: code.joined(separator: "\n"), isClosed: closed))
            } else if trimmed.isEmpty {
                endParagraph()
                index += 1
            } else if let heading = heading(trimmed) {
                endParagraph()
                blocks.append(heading)
                index += 1
            } else if isRule(trimmed) {
                endParagraph()
                blocks.append(.rule)
                index += 1
            } else if trimmed.hasPrefix(">"), depth < 8 {
                endParagraph()
                var quoted: [String] = []
                while index < lines.count {
                    let next = lines[index].trimmingCharacters(in: .whitespaces)
                    guard next.hasPrefix(">") else { break }
                    let body = next.dropFirst()
                    quoted.append(String(body.hasPrefix(" ") ? body.dropFirst() : body))
                    index += 1
                }
                blocks.append(.quote(parse(lines: quoted, depth: depth + 1)))
            } else if index + 1 < lines.count, trimmed.contains("|"),
                      let alignments = separator(lines[index + 1]), alignments.count == cells(trimmed).count {
                endParagraph()
                let header = cells(trimmed)
                var rows: [[String]] = []
                index += 2
                while index < lines.count, lines[index].contains("|") {
                    var row = cells(lines[index])
                    row += Array(repeating: "", count: max(0, header.count - row.count))
                    rows.append(Array(row.prefix(header.count)))
                    index += 1
                }
                blocks.append(.table(header: header, alignments: alignments, rows: rows))
            } else if listItem(line) != nil {
                endParagraph()
                blocks.append(.list(list(lines, from: &index)))
            } else {
                paragraph.append(trimmed)
                index += 1
            }
        }
        endParagraph()
        return blocks
    }

    private struct Fence {
        let marker: Character
        let length: Int
        let indent: Int
        let language: String

        init?(_ line: String) {
            let body = line.drop { $0 == " " }
            guard let marker = body.first, marker == "`" || marker == "~" else { return nil }
            let length = body.prefix { $0 == marker }.count
            guard length >= 3 else { return nil }
            let info = body.dropFirst(length).trimmingCharacters(in: .whitespaces)
            // "```a```" on one line is inline code, not a fence.
            if marker == "`", info.contains("`") { return nil }
            self.marker = marker
            self.length = length
            indent = line.count - body.count
            language = String(info.prefix { !$0.isWhitespace })
        }

        func isClosed(by line: String) -> Bool {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            return trimmed.count >= length && trimmed.allSatisfy { $0 == marker }
        }

        func unindent(_ line: String) -> String {
            String(line.dropFirst(min(indent, line.prefix { $0 == " " }.count)))
        }
    }

    private static func heading(_ line: String) -> MarkdownBlock? {
        let level = line.prefix { $0 == "#" }.count
        guard (1...6).contains(level), line.dropFirst(level).first == " " else { return nil }
        return .heading(level: level, text: line.dropFirst(level).trimmingCharacters(in: .whitespaces))
    }

    private static func isRule(_ line: String) -> Bool {
        let marks = line.filter { $0 != " " }
        guard marks.count >= 3, let first = marks.first, "-*_".contains(first) else { return false }
        return marks.allSatisfy { $0 == first }
    }

    private static func listItem(_ line: String) -> (indent: Int, number: Int?, text: String)? {
        let body = line.drop { $0 == " " || $0 == "\t" }
        let indent = line.prefix(line.count - body.count).reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
        if let first = body.first, "-*+".contains(first), body.dropFirst().first == " " {
            return (indent, nil, body.dropFirst(2).trimmingCharacters(in: .whitespaces))
        }
        let digits = body.prefix { $0.isASCII && $0.isNumber }
        guard !digits.isEmpty, digits.count <= 9, let number = Int(digits) else { return nil }
        let rest = body.dropFirst(digits.count)
        guard let dot = rest.first, dot == "." || dot == ")", rest.dropFirst().first == " " else { return nil }
        return (indent, number, rest.dropFirst(2).trimmingCharacters(in: .whitespaces))
    }

    /// Consecutive items, with indented continuation lines joined to the item above.
    private static func list(_ lines: [String], from index: inout Int) -> [MarkdownListItem] {
        var items: [MarkdownListItem] = []
        var indents: [Int] = []
        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let item = listItem(line), !isRule(trimmed) {
                // Bullets turning into numbers (or back) at the top level start another list.
                if let first = items.first, item.indent <= indents[0], (item.number == nil) != (first.number == nil) { break }
                while let last = indents.last, item.indent < last { indents.removeLast() }
                if indents.last.map({ item.indent >= $0 + 2 }) ?? true { indents.append(item.indent) }
                items.append(MarkdownListItem(depth: indents.count - 1, number: item.number, text: item.text))
            } else if trimmed.isEmpty {
                // A blank line stays in the list only when another item follows.
                guard index + 1 < lines.count, listItem(lines[index + 1]) != nil else { break }
            } else if line.hasPrefix("  "), Fence(line) == nil, !items.isEmpty {
                items[items.count - 1].text += "\n" + trimmed
            } else {
                break
            }
            index += 1
        }
        return items
    }

    private static func cells(_ line: String) -> [String] {
        var body = Substring(line.trimmingCharacters(in: .whitespaces))
        if body.hasPrefix("|") { body = body.dropFirst() }
        if body.hasSuffix("|"), !body.hasSuffix("\\|") { body = body.dropLast() }
        var cells: [String] = []
        var cell = ""
        var escaped = false
        var inCode = false
        for character in body {
            if escaped {
                if character != "|" { cell.append("\\") }
                cell.append(character)
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else if character == "|", !inCode {
                cells.append(cell.trimmingCharacters(in: .whitespaces))
                cell = ""
            } else {
                if character == "`" { inCode.toggle() }
                cell.append(character)
            }
        }
        if escaped { cell.append("\\") }
        cells.append(cell.trimmingCharacters(in: .whitespaces))
        return cells
    }

    private static func separator(_ line: String) -> [MarkdownAlignment]? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("-"), trimmed.contains("|"), trimmed.allSatisfy({ "|-: ".contains($0) }) else { return nil }
        var alignments: [MarkdownAlignment] = []
        for cell in cells(trimmed) {
            guard cell.contains("-") else { return nil }
            alignments.append(cell.hasSuffix(":") ? (cell.hasPrefix(":") ? .center : .trailing) : .leading)
        }
        return alignments
    }
}
