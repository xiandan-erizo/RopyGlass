import AppKit
import Testing
@testable import RopyGlass

@MainActor
private func flush(_ state: AppState) async {
    await withCheckedContinuation { continuation in
        state.afterPendingWrites { continuation.resume() }
    }
    await state.reloadTask?.value
}

@Suite(.serialized) @MainActor
struct InteractionTests {
    @Test func startupWithSavedCapacityDoesNotScheduleAWrite() async throws {
        let history = try TestHistory()
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        defaults.register(defaults: ["maxRegularRecords": 250])
        try history.add("first")
        let state = AppState(database: history.db, defaults: defaults)
        #expect(!state.isUpdatingList)
        state.prepareForDisplay()
        await state.reloadTask?.value
        #expect(state.selectedItem?.plainText == "first")
    }

    @Test func staleResultsCannotPasteOrDelete() async throws {
        let history = try TestHistory()
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let state = AppState(database: history.db)
        state.monitor = ClipboardMonitor(appState: state, pasteboard: board)
        try history.add("wanted")
        try history.add("unrelated")
        state.prepareForDisplay()
        await state.reloadTask?.value
        #expect(state.selectedItem?.plainText == "unrelated")
        state.searchQuery = "wanted"
        state.deleteSelectedOrItem()
        state.confirmSelection(indexOverride: 0)
        await state.reloadTask?.value
        await state.pasteTask?.value
        #expect(board.string(forType: .string) == "wanted")
        #expect(try history.db.fetchClips(SearchCriteria()).count == 2)
        let changeCount = board.changeCount
        state.confirmSelection(indexOverride: 5)
        #expect(board.changeCount == changeCount)
        state.searchQuery = "unrelated"
        state.confirmSelection()
        state.searchQuery = "absent"
        await state.reloadTask?.value
        #expect(state.items.isEmpty)
        #expect(board.changeCount == changeCount)
    }

    @Test func captureClearBarrierAndHiddenPanel() async throws {
        let history = try TestHistory()
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let state = AppState(database: history.db)
        let monitor = ClipboardMonitor(appState: state, pasteboard: board)
        state.monitor = monitor
        board.clearContents()
        board.setString(String(repeating: "a", count: 8 * 1024 * 1024), forType: .string)
        monitor.pollPasteboard()
        state.clearHistory(.all)
        board.clearContents()
        board.setString("after clear", forType: .string)
        monitor.pollPasteboard()
        await flush(state)
        #expect(state.errorMessage == nil)
        #expect(state.reloadTask == nil)
        #expect(try history.db.fetchClips(SearchCriteria()).map(\.plainText) == ["after clear"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: history.db.sidecarDirectory.path).isEmpty)
        state.prepareForDisplay()
        await state.reloadTask?.value
        #expect(state.items.map(\.plainText) == ["after clear"])
        state.deleteSelectedOrItem()
        await flush(state)
        #expect(state.items.isEmpty)
        #expect(try history.db.fetchClips(SearchCriteria()).isEmpty)
    }

    @Test func missingPayloadLeavesClipboardIntact() async throws {
        let history = try TestHistory()
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("before", forType: .string)
        try history.add(String(repeating: "x", count: 65537))
        let state = AppState(database: history.db)
        state.monitor = ClipboardMonitor(appState: state, pasteboard: board)
        state.prepareForDisplay()
        await state.reloadTask?.value
        let name = try #require(state.selectedItem?.sidecarFilename)
        try FileManager.default.removeItem(at: history.db.sidecarURL(for: name))
        state.confirmSelection()
        await state.pasteTask?.value
        #expect(state.errorMessage != nil)
        #expect(board.string(forType: .string) == "before")
    }

    @Test func latestClipboardChangeWinsAndConcealedIsIgnored() async throws {
        let history = try TestHistory()
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let state = AppState(database: history.db)
        let monitor = ClipboardMonitor(appState: state, pasteboard: board)
        state.monitor = monitor
        try history.add("paste this")
        state.prepareForDisplay()
        await state.reloadTask?.value
        state.confirmSelection()
        board.clearContents()
        board.setString("newer", forType: .string)
        board.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
        monitor.pollPasteboard()
        await state.pasteTask?.value
        await flush(state)
        #expect(board.string(forType: .string) == "newer")
        #expect(try history.db.fetchClips(SearchCriteria()).count == 1)
    }

    @Test func rapidHoverAndClosingCancelPendingWork() async throws {
        let history = try TestHistory()
        for i in 0...30 { try history.add("row \(i)") }
        let state = AppState(database: history.db)
        state.prepareForDisplay()
        await state.reloadTask?.value
        try #require(state.items.count == 31)
        for i in 1...30 {
            state.handleHoverPreview(for: state.items[i], index: i, hovering: true)
        }
        await state.hoverTask?.value
        await state.previewTask?.value
        #expect(state.selectedID == state.items[30].id)
        guard case .boundedText(let text) = state.currentPreview else { Issue.record("Expected last hovered row"); return }
        #expect(text.chunks.joined() == state.items[30].plainText)
        state.handleHoverPreview(for: state.items[3], index: 3, hovering: true)
        state.handleHoverPreview(for: state.items[3], index: 3, hovering: false)
        await state.hoverTask?.value
        #expect(state.selectedID == state.items[30].id)
        state.searchQuery = "row 15"
        state.willHidePanel()
        await state.reloadTask?.value
        #expect(state.items.count == 31)
    }

    @Test func leavingRowOrPreviewDismissesOnlyHoverOpenedPreview() async throws {
        let history = try TestHistory()
        for i in 1...3 { try history.add("item \(i)") }
        let state = AppState(database: history.db)
        state.prepareForDisplay()
        await state.reloadTask?.value
        try #require(state.items.count == 3)
        let a = state.items[1], b = state.items[2]
        state.handleHoverPreview(for: a, index: 1, hovering: true)
        await state.hoverTask?.value
        #expect(state.isPreviewOpen)
        state.handleHoverPreview(for: a, index: 1, hovering: false)
        await state.hoverDismissTask?.value
        #expect(!state.isPreviewOpen)

        state.handleHoverPreview(for: a, index: 1, hovering: true)
        await state.hoverTask?.value
        state.handleHoverPreview(for: a, index: 1, hovering: false)
        state.handleHoverPreview(for: b, index: 2, hovering: true)
        await state.hoverTask?.value
        #expect(state.selectedID == b.id)
        state.handleHoverPreview(for: b, index: 2, hovering: false)
        state.handlePreviewHover(true)
        await state.hoverDismissTask?.value
        #expect(state.isPreviewOpen)
        state.handlePreviewHover(false)
        await state.hoverDismissTask?.value
        #expect(!state.isPreviewOpen)

        state.isPreviewOpen = true
        state.handleHoverPreview(for: a, index: 1, hovering: true)
        await state.hoverTask?.value
        state.handleHoverPreview(for: a, index: 1, hovering: false)
        await state.hoverDismissTask?.value
        #expect(state.isPreviewOpen)
    }

    @Test func imageFilesOfferNativeAndOnDemandFormats() async throws {
        let history = try TestHistory()
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let state = AppState(database: history.db)
        let monitor = ClipboardMonitor(appState: state, pasteboard: board)
        let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8,
            bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 24, bitsPerPixel: 24))
        let data = try #require(bitmap.bitmapData)
        memset(data, 0, 192)
        let jpeg = try #require(bitmap.representation(using: .jpeg, properties: [:]))
        let file = history.root.appending(path: "photo.jpg")
        try jpeg.write(to: file)
        let input = try #require(ClipboardSnapshot.files([file.path]).payload())
        try history.db.upsert(input, maxRegularRecords: 300)
        let item = try #require(history.db.fetchClips(SearchCriteria()).first)
        let prepared = try await PasteService.prepare(item: item, database: history.db, plainOnly: false)
        try PasteService.publish(prepared, monitor: monitor)
        #expect(board.string(forType: .fileURL) == file.absoluteString)
        #expect(board.data(forType: .tiff) != nil)
        let png = try #require(board.data(forType: .png))
        let image = try #require(ClipboardSnapshot.image(png, fallback: [file.path]).payload())
        #expect(image.kind == .image)
        #expect(image.imageData == png)
        #expect(image.imageWidth == 8)
    }

    @Test func missingFileLeavesClipboardIntactAndPlainOnlyStillCopiesPath() async throws {
        let history = try TestHistory()
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("before", forType: .string)
        let missing = history.root.appending(path: "deleted.pdf").path
        let payload = try #require(ClipboardSnapshot.files([missing]).payload())
        try history.db.upsert(payload, maxRegularRecords: 300)
        let state = AppState(database: history.db)
        state.monitor = ClipboardMonitor(appState: state, pasteboard: board)
        state.prepareForDisplay()
        await state.reloadTask?.value
        state.confirmSelection(asPlainTextOnly: false)
        await state.pasteTask?.value
        #expect(state.errorMessage != nil)
        #expect(!state.errorRequiresFullDiskAccess)
        #expect(state.errorFallbackPaths == [missing])
        #expect(board.string(forType: .string) == "before")

        state.confirmSelection(asPlainTextOnly: true)
        await state.pasteTask?.value
        #expect(state.errorMessage == nil)
        #expect(board.string(forType: .string) == missing)
    }

    @Test func unreadableFileReportsPermissionAndLeavesClipboardIntact() async throws {
        let history = try TestHistory()
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("before", forType: .string)
        let restricted = history.root.appending(path: "locked.mp4")
        try Data("video".utf8).write(to: restricted)
        try #require(chmod(restricted.path, 0) == 0)
        defer { _ = chmod(restricted.path, 0o644) }

        let payload = try #require(ClipboardSnapshot.files([restricted.path]).payload())
        try history.db.upsert(payload, maxRegularRecords: 300)
        let state = AppState(database: history.db)
        state.monitor = ClipboardMonitor(appState: state, pasteboard: board)
        state.prepareForDisplay()
        await state.reloadTask?.value
        state.confirmSelection(asPlainTextOnly: false)
        await state.pasteTask?.value
        #expect(state.errorMessage != nil)
        #expect(state.errorRequiresFullDiskAccess)
        #expect(state.errorFallbackPaths == [restricted.path])
        #expect(board.string(forType: .string) == "before")

        state.copyFallbackPaths()
        #expect(state.errorMessage == nil)
        #expect(!state.errorRequiresFullDiskAccess)
        #expect(board.string(forType: .string) == restricted.path)
    }

    @Test func multiFileAndDirectoryPublishSynthesizeFilenames() async throws {
        let history = try TestHistory()
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let state = AppState(database: history.db)
        let monitor = ClipboardMonitor(appState: state, pasteboard: board)

        let a = history.root.appending(path: "alpha.txt")
        let b = history.root.appending(path: "beta.txt")
        let dir = history.root.appending(path: "folder", directoryHint: .isDirectory)
        try Data("a".utf8).write(to: a)
        try Data("b".utf8).write(to: b)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let multiPayload = try #require(ClipboardSnapshot.files([a.path, b.path]).payload())
        try history.db.upsert(multiPayload, maxRegularRecords: 300)
        let multiItem = try #require(history.db.fetchClips(SearchCriteria()).first)
        let preparedMulti = try await PasteService.prepare(item: multiItem, database: history.db, plainOnly: false)
        try PasteService.publish(preparedMulti, monitor: monitor)
        let readMulti = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        #expect(readMulti?.map(\.path) == [a.path, b.path])
        let plistPaths = board.propertyList(forType: .init("NSFilenamesPboardType")) as? [String]
        #expect(plistPaths == [a.path, b.path])

        let dirPayload = try #require(ClipboardSnapshot.files([dir.path]).payload())
        try history.db.upsert(dirPayload, maxRegularRecords: 300)
        let dirItem = try #require(history.db.fetchClips(SearchCriteria()).first { $0.filePaths == [dir.path] })
        let preparedDir = try await PasteService.prepare(item: dirItem, database: history.db, plainOnly: false)
        try PasteService.publish(preparedDir, monitor: monitor)
        let readDir = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        #expect(readDir?.map(\.path) == [dir.path])
    }

    @Test func fileReferenceURLUsesFilenamesFallbackDuringCapture() async throws {
        let history = try TestHistory()
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let state = AppState(database: history.db)
        let monitor = ClipboardMonitor(appState: state, pasteboard: board)
        let realPath = history.root.appending(path: "doc.pdf").path

        let item = NSPasteboardItem()
        item.setString("file:///.file/id=6571367.12345678", forType: .fileURL)
        board.clearContents()
        board.writeObjects([item])
        board.setPropertyList([realPath], forType: .init("NSFilenamesPboardType"))
        monitor.pollPasteboard()
        await flush(state)

        let saved = try #require(history.db.fetchClips(SearchCriteria()).first)
        #expect(saved.kind == .file)
        #expect(saved.filePaths == [realPath])
    }
}
