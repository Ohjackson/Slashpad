import XCTest
@testable import Slashpad

@MainActor
final class InputTests: XCTestCase {
    func testReturnWhileComposingDoesNotSend() {
        let view = ChatInputTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 40))
        var sent = 0
        view.submit = { sent += 1 }
        view.setMarkedText("한", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: 0, length: 0))
        view.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(sent, 0)
        view.unmarkText()
        view.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(sent, 1)
        XCTAssertEqual(view.string, "한")
    }

    func testAttachedImagesAreScaledDown() throws {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 4000, pixelsHigh: 1000, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        let scaled = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(ImageScaling.prepare(png))))
        XCTAssertEqual(scaled.pixelsWide, ImageScaling.maxSide)
        XCTAssertEqual(scaled.pixelsHigh, 392)
        XCTAssertNil(ImageScaling.prepare(Data("not a picture".utf8)))
    }
}
