import XCTest
@testable import Slashpad

final class MarkdownTests: XCTestCase {
    func testBlocks() {
        let blocks = MarkdownBlock.parse("""
            # 제목
            첫 줄
            둘째 줄

            - 하나
              - 둘
            - 셋

            1. a
            2. b

            > 인용
            > - 안

            ---
            | 이름 | 값 |
            |:---|--:|
            | `a|b` | 1 \\| 2 |

            ```swift
            let a = 1

            # not a heading
            ```
            """)
        XCTAssertEqual(blocks, [
            .heading(level: 1, text: "제목"),
            .paragraph("첫 줄\n둘째 줄"),
            .list([.init(depth: 0, number: nil, text: "하나"), .init(depth: 1, number: nil, text: "둘"), .init(depth: 0, number: nil, text: "셋")]),
            .list([.init(depth: 0, number: 1, text: "a"), .init(depth: 0, number: 2, text: "b")]),
            .quote([.paragraph("인용"), .list([.init(depth: 0, number: nil, text: "안")])]),
            .rule,
            .table(header: ["이름", "값"], alignments: [.leading, .trailing], rows: [["`a|b`", "1 | 2"]]),
            .code(language: "swift", text: "let a = 1\n\n# not a heading", isClosed: true),
        ])
    }

    func testUnclosedFenceIsStillCode() {
        XCTAssertEqual(MarkdownBlock.parse("보기\n```sh\nlsof -i"),
                       [.paragraph("보기"), .code(language: "sh", text: "lsof -i", isClosed: false)])
        XCTAssertEqual(MarkdownBlock.parse("```"), [.code(language: "", text: "", isClosed: false)])
        XCTAssertEqual(MarkdownBlock.parse("1. 실행\n\n   ```\n   ls\n   ```"),
                       [.list([.init(depth: 0, number: 1, text: "실행")]), .code(language: "", text: "ls", isClosed: true)])
    }

    func testOnlyWebLinksOpen() {
        XCTAssertTrue(MarkdownBlock.isOpenableLink(URL(string: "https://a.example")!))
        XCTAssertFalse(MarkdownBlock.isOpenableLink(URL(string: "file:///etc/passwd")!))
    }
}
