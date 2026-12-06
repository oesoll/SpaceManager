import AppKit
import SwiftUI
import Vision
import XCTest
@testable import SpaceManager

final class WaitingSectionPresentationTests: XCTestCase {
    @MainActor
    func testPreviewOpensFullQuestionInNativeSheetAndCloses() throws {
        let window = try host()
        defer { close(window) }

        let preview = try checkPreview(in: window)
        try save(preview, as: "preview")
        try click("QA Atlas", in: window, frame: preview)

        let sheet = try attachedSheet(of: window)
        let answer = try checkAnswer(in: sheet, for: firstQuestion)
        XCTAssertFalse(try snapshot(window).contains("답 쓰기"), "No inline composer")
        try save(answer, as: "answer-direct")
        try click("닫기", in: sheet, frame: answer)
        try until("direct answer closes") { window.attachedSheet == nil }
        _ = try checkPreview(in: window)
    }

    @MainActor
    func testFullListAndAnswerStayInSameSheetThroughBackAndClose() throws {
        let window = try host()
        defer { close(window) }

        try click("내 차례", in: window, frame: checkPreview(in: window))
        let sheet = try attachedSheet(of: window)
        let list = try checkList(in: sheet)
        try save(list, as: "list")

        // Quartz is fourth: the user cannot enter this question from the preview.
        try click("QA Quartz", in: sheet, frame: list)
        let answer = try checkAnswer(in: sheet, for: listQuestion)
        XCTAssertTrue(window.attachedSheet === sheet)
        XCTAssertEqual(window.sheets.count, 1)
        XCTAssertNil(sheet.attachedSheet)
        try save(answer, as: "answer-from-list")

        // The unlabeled-on-screen chevron sits between the left padding and the answer title.
        let title = try XCTUnwrap(answer.box(for: "답변하기"))
        try click(at: NSPoint(x: 32, y: title.midY), in: sheet, frame: answer)
        let restored = try checkList(in: sheet)
        XCTAssertTrue(window.attachedSheet === sheet)
        try click("닫기", in: sheet, frame: restored)
        try until("list closes") { window.attachedSheet == nil }
        _ = try checkPreview(in: window)
    }

    @MainActor
    func testCollapsedRailOpensListWithoutInlineRows() throws {
        let window = try host(rail: true)
        defer { close(window) }

        let rail = try waitForFrame(in: window, showing: ["5"])
        for entryName in names { XCTAssertFalse(rail.contains(entryName)) }
        try click("5", in: window, frame: rail)
        let sheet = try attachedSheet(of: window)
        let list = try checkList(in: sheet)
        try click("닫기", in: sheet, frame: list)
        try until("rail list closes") { window.attachedSheet == nil }
    }

    private let names = ["QA Atlas", "QA Beacon", "QA Cirrus", "QA Quartz", "QA Cedar"]
    private var firstQuestion: AttentionItem {
        item(0, "Can the synthetic preview use the patch release?\nKeep the second line visible.\nEnd marker: Atlas ready.")
    }
    private var listQuestion: AttentionItem {
        item(3, "Which synthetic scenario should the test display?\nShow every word here.\nEnd marker: Quartz ready.")
    }

    private var entries: [WaitingEntry] {
        [.question(firstQuestion), .notice(item(1, "Synthetic permission review.")),
         .notice(item(2, "Synthetic review pending.")), .question(listQuestion),
         .notice(item(4, "Synthetic final notice."))]
    }

    private func item(_ index: Int, _ message: String) -> AttentionItem {
        let id = "waiting-qa-\(index)"
        return AttentionItem(id: id, key: id, host: "qa.invalid", source: "qa:\(id)", fingerprint: "waiting-qa",
                             title: names[index], message: message, state: .waiting,
                             updatedAt: Date().addingTimeInterval(-120))
    }

    @MainActor
    private func host(rail: Bool = false) throws -> NSWindow {
        let env = ProcessInfo.processInfo.environment
        try XCTSkipUnless(env["SM_CAPTURE"] == "1", "set SM_CAPTURE=1 for native window tests")
        // WaitingRow observes the shared peer directory. Its initial hostname lookup must use the empty test home.
        let home = URL(fileURLWithPath: NSHomeDirectory()).standardizedFileURL
        try XCTSkipUnless(
            env["CFFIXED_USER_HOME"].map { URL(fileURLWithPath: $0).standardizedFileURL } == home
                && home.lastPathComponent.hasPrefix("spacemanager-tests."),
            "run through scripts/test-isolated.sh"
        )

        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        let width: CGFloat = rail ? Sidebar.compactWidth : 220
        // Host only the component; do not launch the app, notifier, or peer refresh.
        let window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 620, height: 400),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = NSHostingView(rootView:
            WaitingSection(entries: entries, isCompact: rail)
                .frame(width: width)
                .background(Color(Chrome.sidebar))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                .background(Color(nsColor: .windowBackgroundColor))
        )
        window.orderFrontRegardless()
        window.makeKey()
        return window
    }

    @MainActor
    private func close(_ window: NSWindow) {
        if let sheet = window.attachedSheet { window.endSheet(sheet) }
        window.close()
    }

    @MainActor
    private func checkPreview(in window: NSWindow) throws -> Frame {
        let frame = try waitForFrame(in: window, showing: ["내 차례"] + names.prefix(3))
        for name in names.dropFirst(3) { XCTAssertFalse(frame.contains(name), "Preview shows a fourth or later row") }
        let baselines = try names.prefix(3).map { name in try XCTUnwrap(frame.box(for: name)).midY }
        for (upper, lower) in zip(baselines, baselines.dropFirst()) {
            XCTAssertEqual(upper - lower, 24, accuracy: 2, "Preview rows must each occupy one line")
        }
        XCTAssertFalse(frame.contains("답 쓰기"))
        XCTAssertFalse(frame.contains("synthetic"))
        return frame
    }

    @MainActor
    private func checkList(in sheet: NSWindow) throws -> Frame {
        let frame = try waitForFrame(in: sheet, showing: names + ["내 차례 · 5", "닫기"])
        XCTAssertFalse(frame.contains("답 쓰기"))
        return frame
    }

    @MainActor
    private func checkAnswer(in sheet: NSWindow, for item: AttentionItem) throws -> Frame {
        let fullQuestion = item.message.split(separator: "\n").map(String.init)
        return try waitForFrame(in: sheet, showing: fullQuestion + [item.title, "답변하기", "답 쓰기", "닫기"])
    }

    @MainActor
    private func attachedSheet(of window: NSWindow) throws -> NSWindow {
        try until("one native sheet is attached") {
            window.attachedSheet?.sheetParent === window
        }
        XCTAssertEqual(window.sheets.count, 1)
        return try XCTUnwrap(window.attachedSheet)
    }

    @MainActor
    private func until(_ expectation: String, condition: () throws -> Bool) throws {
        let deadline = ProcessInfo.processInfo.systemUptime + 4
        while try !condition() {
            guard ProcessInfo.processInfo.systemUptime < deadline else {
                throw PresentationError.timeout(expectation)
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.025))
        }
    }

    private enum PresentationError: Error { case timeout(String) }

    private struct Frame {
        let png: Data
        let rect: NSRect
        let tokens: [(text: String, box: CGRect)]

        // Normalize OCR spacing and punctuation, but require complete content words.
        private func normalized(_ text: String) -> String {
            String(text.lowercased().filter { $0.isLetter || $0.isNumber })
        }

        func contains(_ text: String) -> Bool { box(for: text) != nil }

        func box(for text: String) -> CGRect? {
            let target = normalized(text)
            return tokens.first { normalized($0.text).contains(target) }.map { token in
                CGRect(x: token.box.minX * rect.width, y: token.box.minY * rect.height,
                       width: token.box.width * rect.width, height: token.box.height * rect.height)
            }
        }
    }

    @MainActor
    private func waitForFrame(in window: NSWindow, showing expected: [String]) throws -> Frame {
        var frame: Frame?
        do {
            try until("render \(expected)") {
                let candidate = try snapshot(window)
                frame = candidate
                return expected.allSatisfy(candidate.contains)
            }
        } catch {
            if let frame { try save(frame, as: "unmatched-\(UUID().uuidString)") }
            XCTFail("Expected \(expected); rendered \(frame?.tokens.map(\.text) ?? [])")
            throw error
        }
        return try XCTUnwrap(frame)
    }

    @MainActor
    private func snapshot(_ window: NSWindow) throws -> Frame {
        let view = try XCTUnwrap(window.contentView)
        view.layoutSubtreeIfNeeded()
        let rect = view.bounds
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: rect))
        view.cacheDisplay(in: rect, to: bitmap)
        let content = try XCTUnwrap(bitmap.cgImage)
        // The native sheet's backing material is not part of the content-view bitmap.
        // Flatten onto an opaque light surface before OCR, so dark labels remain visible.
        let composite = try XCTUnwrap(CGContext(data: nil, width: content.width, height: content.height,
                                               bitsPerComponent: 8, bytesPerRow: 0,
                                               space: CGColorSpaceCreateDeviceRGB(),
                                               bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let pixels = CGRect(x: 0, y: 0, width: content.width, height: content.height)
        composite.setFillColor(CGColor(gray: 0.97, alpha: 1))
        composite.fill(pixels)
        composite.draw(content, in: pixels)
        let image = try XCTUnwrap(composite.makeImage())
        let request = VNRecognizeTextRequest()
        request.recognitionLanguages = ["ko-KR", "en-US"]
        try VNImageRequestHandler(cgImage: image).perform([request])
        let tokens = (request.results ?? []).compactMap { row in row.topCandidates(1).first.map { ($0.string, row.boundingBox) } }
        let png = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        return Frame(png: png, rect: rect, tokens: tokens)
    }

    @MainActor
    private func click(_ text: String, in window: NSWindow, frame: Frame) throws {
        let box = try XCTUnwrap(frame.box(for: text))
        try click(at: NSPoint(x: box.midX, y: box.midY), in: window, frame: frame)
    }

    @MainActor
    private func click(at imagePoint: NSPoint, in window: NSWindow, frame: Frame) throws {
        let view = try XCTUnwrap(window.contentView)
        let y = view.isFlipped ? frame.rect.maxY - imagePoint.y : frame.rect.minY + imagePoint.y
        let point = view.convert(NSPoint(x: frame.rect.minX + imagePoint.x, y: y), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                                        timestamp: ProcessInfo.processInfo.systemUptime,
                                                        windowNumber: window.windowNumber, context: nil,
                                                        eventNumber: 0, clickCount: 1, pressure: 1))
            window.sendEvent(event)
        }
    }

    private func save(_ frame: Frame, as name: String) throws {
        guard let output = ProcessInfo.processInfo.environment["SM_WAITING_CAPTURE_DIR"] else { return }
        let directory = URL(fileURLWithPath: output, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try frame.png.write(to: directory.appendingPathComponent("\(name).png"), options: .atomic)
    }
}
