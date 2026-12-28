import XCTest

final class LocalizationTests: XCTestCase {
    /// Every string the app shows has a Korean entry.
    func testKoreanCoversEveryKey() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let table = try XCTUnwrap(NSDictionary(contentsOf: root.appendingPathComponent("Resources/ko.lproj/Localizable.strings")) as? [String: String])
        func normalized(_ key: String) -> String {
            key.replacingOccurrences(of: #"\\\((?:[^()]|\([^()]*\))*\)|%lld|%@|%d"#, with: "%", options: .regularExpression)
        }
        let known = Set(table.keys.map(normalized))
        let pattern = try NSRegularExpression(pattern: #"String\(localized: "((?:[^"\\]|\\\((?:[^()]|\([^()]*\))*\)|\\.)*)""#)
        let sources = root.appendingPathComponent("Sources/Slashpad")
        for file in try FileManager.default.contentsOfDirectory(at: sources, includingPropertiesForKeys: nil) {
            let text = try String(contentsOf: file, encoding: .utf8)
            for match in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                let key = String(text[Range(match.range(at: 1), in: text)!])
                XCTAssertTrue(known.contains(normalized(key)), "\(file.lastPathComponent): \(key)")
            }
        }
    }
}
