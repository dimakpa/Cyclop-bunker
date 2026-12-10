import AppKit
import Testing
@testable import Cyclop

@MainActor
struct ClipboardStoreTests {
    private func image(_ value: UInt8, format: NSBitmapImageRep.FileType = .png) throws -> Data {
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 1, pixelsHigh: 1,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 4, bitsPerPixel: 32
        ))
        let pixels = try #require(bitmap.bitmapData)
        pixels[0] = value; pixels[1] = 0; pixels[2] = 0; pixels[3] = 255
        return try #require(bitmap.representation(using: format, properties: [:]))
    }

    private func waitForImage(_ received: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while !received() && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(received())
    }

    @Test func repeatedImageAfterTextIsNotDeliveredAgain() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let store = ClipboardStore(pasteboard: board)
        var images: [Data] = []
        store.onImage = { images.append($0) }
        store.start()
        defer { store.stop() }
        let png = try image(10), marker = try image(20)
        board.clearContents(); board.setData(png, forType: .png)
        store.poll()
        board.clearContents(); board.setString("text", forType: .string)
        store.poll()
        board.clearContents(); board.setData(png, forType: .png)
        store.poll()
        board.clearContents(); board.setData(marker, forType: .png)
        store.poll()
        try await waitForImage { images.last == marker }
        #expect(images == [png, marker])
        #expect(store.items.count == 1)
    }

    @Test func differentImageIsStillDelivered() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let store = ClipboardStore(pasteboard: board)
        var images: [Data] = []
        store.onImage = { images.append($0) }
        store.start()
        defer { store.stop() }
        let first = try image(10), second = try image(20), marker = try image(30)
        for png in [first, first, second, second, marker] {
            board.clearContents(); board.setData(png, forType: .png)
            store.poll()
        }
        try await waitForImage { images.last == marker }
        #expect(images == [first, second, marker])
    }

    @Test func pngDoesNotOvertakeAnEarlierTiff() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let store = ClipboardStore(pasteboard: board)
        var images: [Data] = []
        store.onImage = { images.append($0) }
        store.start()
        defer { store.stop() }

        let tiff = try image(10, format: .tiff), png = try image(20)
        let converted = try #require(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))
        board.clearContents(); board.setData(tiff, forType: .tiff)
        store.poll()
        board.clearContents(); board.setData(png, forType: .png)
        store.poll()

        try await waitForImage { images.count == 2 }
        #expect(images == [converted, png])
    }

    @Test func delayedImageDoesNotArriveAfterRestart() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let store = ClipboardStore(pasteboard: board)
        var count = 0
        store.onImage = { _ in count += 1 }
        store.start()
        defer { store.stop() }
        board.declareTypes([.png], owner: nil)
        store.poll()
        store.stop()
        store.start()
        store.wantsImages = { false }
        board.setData(try image(10), forType: .png)
        try await Task.sleep(for: .milliseconds(650))
        #expect(count == 0)
    }
}
