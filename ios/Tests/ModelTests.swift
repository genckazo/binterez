// Logic tests for the shared code: the board file round-trip, masonry
// placement, Pinterest URL upgrading and page-image extraction.
// Run with: xcodebuild test -project Binterez.xcodeproj -scheme Binterez -destination 'platform=iOS Simulator,name=<device>'
import XCTest

final class ModelTests: XCTestCase {
    /// Spec-shaped JSON with unknown fields at both levels and missing optionals.
    private let sample = """
    {
      "version": 2,
      "id": "6F1C0000-0000-4000-8000-000000000001",
      "name": "Moodboard",
      "sort": 1.5,
      "modified": 1795680000.25,
      "cornerRadius": 9,
      "futureBoardField": {"nested": [1, "two", null, true]},
      "items": [
        {"id": "A", "file": "a.jpg", "x": 0, "y": 0, "w": 280, "h": 200},
        {"id": "B", "kind": "image", "file": "b.png", "x": 294, "y": 0, "w": 280, "h": 400,
         "rotation": 12.5, "flipH": true, "crop": {"x": 0.1, "y": 0.2, "w": 0.5, "h": 0.6},
         "source": "https://www.pinterest.com/pin/1/", "tags": ["warm", "wood"], "futureItemField": 7},
        {"id": "C", "kind": "video", "file": "c.mp4", "poster": "c.jpg", "x": 588, "y": 0, "w": 280, "h": 158},
        {"id": "D", "kind": "note", "text": "hello", "x": 0, "y": 214, "w": 280, "h": 60},
        {"id": "E", "kind": "note", "text": "coloured", "fontSize": 20, "color": "#FFE08A", "x": 0, "y": 300, "w": 280, "h": 60},
        {"id": "F", "kind": "swatch", "color": "#E60023", "x": 882, "y": 0, "w": 120, "h": 120},
        {"id": "G", "kind": "frame", "text": "Group", "x": -20, "y": -40, "w": 600, "h": 500},
        {"id": "H", "kind": "hologram", "x": 1, "y": 2, "w": 3, "h": 4, "depth": 9},
        "not an item"
      ]
    }
    """

    func testDecodesSpecShapedBoard() throws {
        let board = try Board.decode(Data(sample.utf8))
        XCTAssertEqual(board.name, "Moodboard")
        XCTAssertEqual(board.sort, 1.5)
        XCTAssertEqual(board.modified, 1795680000.25)
        XCTAssertNil(board.background)
        XCTAssertNil(board.gap)
        XCTAssertEqual(board.effectiveGap, 14)
        XCTAssertEqual(board.effectiveCornerRadius, 9)
        XCTAssertEqual(board.items.count, 8, "the string element is skipped, everything else kept")
        XCTAssertEqual(board.items.map(\.kind), [.image, .image, .video, .note, .note, .swatch, .frame, .unknown])
        XCTAssertNil(board.items[0].kindRaw, "absent kind means image")
        XCTAssertNil(board.items[0].rotation)
        XCTAssertEqual(board.items[1].crop, Crop(x: 0.1, y: 0.2, w: 0.5, h: 0.6))
        XCTAssertEqual(board.items[1].flipH, true)
        XCTAssertNil(board.items[1].flipV)
        XCTAssertEqual(board.items[1].tags, ["warm", "wood"])
        XCTAssertEqual(board.items[2].poster, "c.jpg")
        XCTAssertNil(board.items[3].color)
        XCTAssertEqual(board.items[4].fontSize, 20)
        XCTAssertEqual(board.drawOrder.first?.id, "G", "frames are drawn behind")
    }

    func testRoundTripKeepsEverythingIncludingUnknownFields() throws {
        let first = try Board.decode(Data(sample.utf8))
        let data = try first.encoded()
        let second = try Board.decode(data)
        XCTAssertEqual(first, second)

        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertNotNil(json["futureBoardField"], "unknown board fields survive a rewrite")
        XCTAssertEqual(json["version"] as? Int, 2)
        XCTAssertNil(json["background"], "absent optionals stay absent")
        let items = try XCTUnwrap(json["items"] as? [[String: Any]])
        XCTAssertEqual(items[1]["futureItemField"] as? Int, 7)
        XCTAssertEqual(items[7]["kind"] as? String, "hologram", "unknown kinds are preserved")
        XCTAssertEqual(items[7]["depth"] as? Int, 9)
        XCTAssertNil(items[0]["kind"], "an absent kind is not invented on rewrite")
        XCTAssertNil(items[0]["rotation"])
    }

    func testMinimalBoardAndFileNameWins() throws {
        let board = try Board.decode(Data(#"{"items":[{}]}"#.utf8), fileID: "ABC")
        XCTAssertEqual(board.id, "ABC")
        XCTAssertEqual(board.name, "Untitled")
        XCTAssertEqual(board.items.count, 1)
        XCTAssertEqual(board.items[0].kind, .image)
        XCTAssertEqual(board.items[0].w, 280)
        XCTAssertFalse(board.items[0].id.isEmpty)
        XCTAssertNoThrow(try Board.decode(Data("{}".utf8)))
        XCTAssertThrowsError(try Board.decode(Data("[]".utf8)))
    }

    func testMasonryFillsShortestColumn() {
        var items: [Item] = []
        func add(aspect: Double) -> Item {
            var item = Item.image(file: "\(items.count).jpg", pixelSize: CGSize(width: 100, height: 100 * aspect), source: nil)
            Masonry.place(&item, in: items, gap: 14)
            items.append(item)
            return item
        }
        // First four fill the columns left to right at y 0.
        XCTAssertEqual(add(aspect: 2.0).rect, CGRect(x: 0, y: 0, width: 280, height: 560))
        XCTAssertEqual(add(aspect: 1.0).rect, CGRect(x: 294, y: 0, width: 280, height: 280))
        XCTAssertEqual(add(aspect: 0.5).rect, CGRect(x: 588, y: 0, width: 280, height: 140))
        XCTAssertEqual(add(aspect: 1.5).rect, CGRect(x: 882, y: 0, width: 280, height: 420))
        // Fifth goes under the shortest (third) column, one gap below it.
        XCTAssertEqual(add(aspect: 1.0).rect, CGRect(x: 588, y: 154, width: 280, height: 280))
        // Sixth: column 2 (bottom 294) is now the shortest.
        XCTAssertEqual(add(aspect: 1.0).rect, CGRect(x: 294, y: 294, width: 280, height: 280))
    }

    func testMasonryUsesBoardGapAndIgnoresFrames() {
        var frame = Item()
        frame.kindRaw = "frame"
        frame.x = 0; frame.y = 0; frame.w = 2000; frame.h = 2000
        XCTAssertEqual(Masonry.nextSpot(in: [frame], gap: 20), .zero)

        var a = Item(); a.x = 0; a.y = 0; a.w = 280; a.h = 100
        var b = Item(); b.x = 300; b.y = 0; b.w = 280; b.h = 50
        var c = Item(); c.x = 600; c.y = 0; c.w = 280; c.h = 70
        var d = Item(); d.x = 900; d.y = 0; d.w = 280; d.h = 90
        XCTAssertEqual(Masonry.nextSpot(in: [a, b, c, d], gap: 20), CGPoint(x: 300, y: 70))
    }

    func testTidy() {
        var items: [Item] = []
        for (index, size) in [(560.0, 280.0), (100.0, 100.0), (280.0, 560.0), (140.0, 70.0), (280.0, 280.0)].enumerated() {
            var item = Item()
            item.id = "\(index)"
            item.x = 999; item.y = -999; item.w = size.0; item.h = size.1; item.rotation = 30
            items.append(item)
        }
        var frame = Item(); frame.kindRaw = "frame"; frame.x = 5; frame.y = 6; frame.w = 7; frame.h = 8
        items.insert(frame, at: 2)

        let tidy = Masonry.tidy(items, gap: 14)
        XCTAssertEqual(tidy[2], frame, "frames are not moved")
        let placed = tidy.filter { $0.kind != .frame }
        XCTAssertEqual(placed.map(\.rect), [
            CGRect(x: 0, y: 0, width: 280, height: 140),
            CGRect(x: 294, y: 0, width: 280, height: 280),
            CGRect(x: 588, y: 0, width: 280, height: 560),
            CGRect(x: 882, y: 0, width: 280, height: 140),
            CGRect(x: 0, y: 154, width: 280, height: 280),
        ])
        XCTAssertTrue(placed.allSatisfy { $0.rotation == nil })
    }

    func testGeometry() {
        var item = Item()
        item.x = 0; item.y = 0; item.w = 200; item.h = 100; item.rotation = 90
        // Rotated 90°, the 200×100 box occupies x 50…150, y -50…150.
        XCTAssertEqual(item.bounds.minX, 50, accuracy: 0.001)
        XCTAssertEqual(item.bounds.maxY, 150, accuracy: 0.001)
        XCTAssertTrue(item.contains(CGPoint(x: 100, y: 140)))
        XCTAssertFalse(item.contains(CGPoint(x: 10, y: 50)))

        var frame = Item(); frame.kindRaw = "frame"; frame.x = 0; frame.y = 0; frame.w = 400; frame.h = 400
        XCTAssertFalse(frame.frameEdgeContains(CGPoint(x: 200, y: 200), band: 24), "inside of a frame is not a hit")
        XCTAssertTrue(frame.frameEdgeContains(CGPoint(x: 2, y: 200), band: 24))
        XCTAssertTrue(frame.frameEdgeContains(CGPoint(x: 60, y: -14), band: 24), "title above the top edge")
    }

    func testColours() {
        XCTAssertEqual(RGB(hex: "#E60023")?.hex, "#E60023")
        XCTAssertEqual(RGB(hex: "fff")?.hex, "#FFFFFF")
        XCTAssertEqual(RGB(hex: "#11223344")?.hex, "#112233")
        XCTAssertNil(RGB(hex: "red"))
        XCTAssertNil(RGB(hex: nil))
        XCTAssertTrue(RGB(hex: "#17171A")!.isDark)
    }

    func testPinterestCandidates() {
        let thumb = URL(string: "https://i.pinimg.com/236x/ab/cd/ef/abcdef.jpg")!
        XCTAssertEqual(Importer.candidates(for: thumb).map(\.absoluteString), [
            "https://i.pinimg.com/originals/ab/cd/ef/abcdef.jpg",
            "https://i.pinimg.com/736x/ab/cd/ef/abcdef.jpg",
            "https://i.pinimg.com/236x/ab/cd/ef/abcdef.jpg",
        ])
        let big = URL(string: "https://i.pinimg.com/736x/ab/cd/ef/abcdef.jpg")!
        XCTAssertEqual(Importer.candidates(for: big).map(\.absoluteString), [
            "https://i.pinimg.com/originals/ab/cd/ef/abcdef.jpg",
            "https://i.pinimg.com/736x/ab/cd/ef/abcdef.jpg",
        ])
        let original = URL(string: "https://i.pinimg.com/originals/ab/cd/ef/abcdef.jpg")!
        XCTAssertEqual(Importer.candidates(for: original), [original])
        let other = URL(string: "https://example.com/236x/a.jpg")!
        XCTAssertEqual(Importer.candidates(for: other), [other])
    }

    func testPageImageExtraction() {
        let base = URL(string: "https://www.pinterest.com/pin/123/")!
        let html = """
        <html><head>
        <meta name="twitter:image" content="https://i.pinimg.com/236x/tw/it/te/r.jpg">
        <meta content='https://i.pinimg.com/736x/aa/bb/cc/x.jpg?a=1&amp;b=2' property='og:image' data-x="1"/>
        </head></html>
        """
        XCTAssertEqual(PageImage.find(in: html, base: base)?.absoluteString,
                       "https://i.pinimg.com/736x/aa/bb/cc/x.jpg?a=1&b=2", "og:image wins, any attribute order")
        let twitterOnly = #"<META NAME="twitter:image" CONTENT="/img/cover.png">"#
        XCTAssertEqual(PageImage.find(in: twitterOnly, base: base)?.absoluteString, "https://www.pinterest.com/img/cover.png")
        XCTAssertNil(PageImage.find(in: "<html><body>nothing</body></html>", base: base))
        let generic = #"<meta property="og:image" content="https://s.pinimg.com/images/facebook_share_image.png">"#
        XCTAssertNil(PageImage.find(in: generic, base: base), "Pinterest's placeholder logo is not a pin image")
    }

    func testLinksAndSources() {
        XCTAssertEqual(Importer.firstLink(in: "Look at this https://pin.it/abc123 !")?.absoluteString, "https://pin.it/abc123")
        XCTAssertNil(Importer.firstLink(in: "no link here"))
        XCTAssertTrue(Importer.looksLikeImage(URL(string: "https://example.com/a.JPG")!))
        XCTAssertFalse(Importer.looksLikeImage(URL(string: "https://pin.it/abc")!))
        XCTAssertEqual(Importer.cleanSource(URL(string: "https://www.pinterest.com/pin/123/?invite_code=x&sender=y")!),
                       "https://www.pinterest.com/pin/123/")
    }

    func testInboxRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let first = try Inbox.add(Data([1, 2, 3]), ext: "jpg", source: "https://pin.it/a", board: "B1", in: dir)
        var second = try Inbox.add(Data([4]), ext: "png", source: nil, board: nil, in: dir)
        second.board = "B2"
        try Inbox.write(second, in: dir)

        let pending = Inbox.pending(in: dir)
        XCTAssertEqual(pending.count, 2)
        XCTAssertEqual(pending.first { $0.file == first.file }?.source, "https://pin.it/a")
        XCTAssertEqual(pending.first { $0.file == second.file }?.board, "B2")
        pending.forEach { Inbox.remove($0, in: dir) }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), [])
    }
}
