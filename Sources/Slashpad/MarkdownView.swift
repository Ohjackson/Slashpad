import SwiftUI

/// Parsed answers, so that only the one still being written is parsed again.
@MainActor
private enum MarkdownCache {
    final class Box {
        let blocks: [MarkdownBlock]
        init(_ blocks: [MarkdownBlock]) { self.blocks = blocks }
    }

    final class Inline {
        let text: AttributedString
        init(_ text: AttributedString) { self.text = text }
    }

    static let blocks: NSCache<NSString, Box> = {
        let cache = NSCache<NSString, Box>()
        cache.countLimit = 500
        return cache
    }()
    static let inline: NSCache<NSString, Inline> = {
        let cache = NSCache<NSString, Inline>()
        cache.countLimit = 3000
        return cache
    }()

    static func parse(_ text: String, keep: Bool) -> [MarkdownBlock] {
        if let box = blocks.object(forKey: text as NSString) { return box.blocks }
        let parsed = MarkdownBlock.parse(text)
        if keep { blocks.setObject(Box(parsed), forKey: text as NSString) }
        return parsed
    }

    static func styled(_ text: String) -> AttributedString {
        if let cached = inline.object(forKey: text as NSString) { return cached.text }
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace,
                                                              failurePolicy: .returnPartiallyParsedIfPossible)
        let styled = (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
        inline.setObject(Inline(styled), forKey: text as NSString)
        return styled
    }
}

struct MarkdownView: View {
    let text: String
    var isStreaming = false

    var body: some View {
        BlocksView(blocks: MarkdownCache.parse(text, keep: !isStreaming))
            .font(.system(size: 14))
            .textSelection(.enabled)
            .environment(\.openURL, OpenURLAction { MarkdownBlock.isOpenableLink($0) ? .systemAction : .discarded })
    }
}

private struct BlocksView: View {
    let blocks: [MarkdownBlock]

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                BlockView(block: block)
            }
        }
    }
}

private struct BlockView: View {
    let block: MarkdownBlock

    var body: some View {
        switch block {
        case .heading(let level, let text):
            inline(text)
                .font(.system(size: level == 1 ? 19 : level == 2 ? 17 : 15, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
        case .paragraph(let text):
            inline(text)
        case .list(let items):
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(verbatim: item.number.map { "\($0)." } ?? "•")
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 14, alignment: .trailing)
                        inline(item.text)
                    }
                    .padding(.leading, CGFloat(item.depth) * 18)
                }
            }
        case .quote(let blocks):
            BlocksView(blocks: blocks)
                .foregroundStyle(.secondary)
                .padding(.leading, 12)
                .overlay(alignment: .leading) { Rectangle().fill(Theme.border).frame(width: 3) }
        case .table(let header, let alignments, let rows):
            table(header: header, alignments: alignments, rows: rows)
        case .code(let language, let text, _):
            CodeBox(language: language, code: text)
        case .rule:
            Divider()
        }
    }

    private func inline(_ text: String) -> some View {
        Text(MarkdownCache.styled(text))
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func table(header: [String], alignments: [MarkdownAlignment], rows: [[String]]) -> some View {
        let grid = Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
            ForEach(Array(([header] + rows).enumerated()), id: \.offset) { index, row in
                GridRow {
                    ForEach(Array(row.enumerated()), id: \.offset) { column, cell in
                        Text(MarkdownCache.styled(cell))
                            .fontWeight(index == 0 ? .semibold : .regular)
                            .gridColumnAlignment(alignment(alignments[safe: column]))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                    }
                }
                if index < rows.count { Divider() }
            }
        }
        return ScrollView(.horizontal, showsIndicators: false) {
            grid.fixedSize()
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.border))
        }
    }

    private func alignment(_ value: MarkdownAlignment?) -> HorizontalAlignment {
        value == .center ? .center : value == .trailing ? .trailing : .leading
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

private struct CodeBox: View {
    let language: String
    let code: String
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(verbatim: language).font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
                IconButton(symbol: copied ? "checkmark" : "doc.on.doc",
                           label: copied ? String(localized: "Copied") : String(localized: "Copy code"), size: 11) {
                    AppModel.copy(code)
                    copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        copied = false
                    }
                }
            }
            .padding(.leading, 10)
            .padding(.trailing, 4)
            ScrollView(.horizontal, showsIndicators: false) {
                Text(verbatim: code)
                    .font(.system(size: 12, design: .monospaced))
                    .fixedSize()
                    .padding(.horizontal, 10)
                    .padding(.bottom, 9)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.codeBox, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.border))
    }
}
