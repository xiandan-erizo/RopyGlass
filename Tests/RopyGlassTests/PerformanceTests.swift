import AppKit
import Testing
@testable import RopyGlass

/// Opt-in timings, not wall-clock assertions: ROPY_BENCH=1 Scripts/test.sh -c release --filter PerformanceTests
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["ROPY_BENCH"] == "1"))
@MainActor struct PerformanceTests {
    private func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000 }

    private func report(_ name: String, _ times: [Double]) {
        print("\(name): \(String(format: "%.2f", times.sorted()[times.count / 2])) ms (median of \(times.count))")
    }

    @Test func queriesAndPin() async throws {
        for (count, bytes) in [(300, 1024), (2000, 1024), (2000, 16384)] {
            let history = try TestHistory()
            let db = history.db
            let base = String(repeating: "0123456789 abcdefgh 1234567890 !", count: bytes / 32 + 1)
            var last: Int64 = 0
            for i in 0..<count {
                let head = "\(i): "
                last = try history.add(head + base.prefix(bytes - head.utf8.count - 7) + " sample", limit: count)
            }
            let whole = SearchCriteria(query: "sample", wholeWord: true, limit: count + 100)
            for criteria in [SearchCriteria(limit: count + 100), SearchCriteria(query: "sample", limit: count + 100), whole] {
                var times: [Double] = []
                for i in 0...5 {
                    let t = now()
                    let hits = try db.fetchClips(criteria).count
                    if i > 0 { times.append(now() - t) }
                    try #require(hits == count)
                }
                let name = criteria.query.isEmpty ? "list" : (criteria.wholeWord ? "whole word" : "substring")
                report("\(count) x \(bytes)B \(name)", times)
            }
            guard count == 2000 else { continue }
            if bytes == 16384 {
                var times: [Double] = []
                for i in 0..<5 {
                    let query = Task.detached { try db.fetchClips(whole).count }
                    try await Task.sleep(for: .milliseconds(10))
                    let t = now()
                    try db.setPinned(clipID: last, pinned: i % 2 == 0)
                    times.append(now() - t)
                    _ = try await query.value
                }
                report("pin while searching", times)
            } else {
                let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
                defaults.register(defaults: ["maxRegularRecords": count])
                let state = AppState(database: db, defaults: defaults)
                state.wholeWord = true
                state.prepareForDisplay()
                await state.reloadTask?.value
                var times: [Double] = []
                for _ in 0..<3 {
                    for q in ["sa", "sam", "samp", "sampl"] {
                        state.searchQuery = q
                        try await Task.sleep(for: .milliseconds(130))
                    }
                    let t = now()
                    state.searchQuery = "sample"
                    await state.reloadTask?.value
                    times.append(now() - t)
                    try #require(state.items.count == count)
                }
                report("last key to results", times)
            }
        }
    }

    @Test func imageWriteAndTextPreview() async throws {
        let history = try TestHistory()
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let state = AppState(database: history.db)
        let monitor = ClipboardMonitor(appState: state, pasteboard: board)
        for (w, h) in [(1920, 1080), (4000, 3000)] {
            let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h,
                bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: w * 3, bitsPerPixel: 24))
            let data = try #require(bitmap.bitmapData)
            for y in 0..<h {
                for x in 0..<w {
                    let i = (y * w + x) * 3
                    data[i] = UInt8(truncatingIfNeeded: x + y / 4)
                    data[i+1] = UInt8(truncatingIfNeeded: (x / 4) ^ (y / 4))
                    data[i+2] = UInt8(truncatingIfNeeded: x / 2 + y)
                }
            }
            let encoded = try #require(bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.85]))
            let url = history.root.appending(path: "\(w).jpg")
            try encoded.write(to: url)
            let payload = try #require(ClipboardSnapshot.files([url.path]).payload())
            try history.db.upsert(payload, maxRegularRecords: 300)
            let item = try #require(history.db.fetchClips(SearchCriteria()).first)
            var total: [Double] = [], publish: [Double] = []
            for i in 0...5 {
                let t = now()
                let prepared = try await PasteService.prepare(item: item, database: history.db, plainOnly: false)
                let ready = now()
                try PasteService.publish(prepared, monitor: monitor)
                let end = now()
                if i > 0 { total.append(end - t); publish.append(end - ready) }
            }
            try #require(board.types?.contains(.fileURL) == true)
            try #require(board.types?.contains(.tiff) == true || board.types?.contains(.png) == true)
            report("\(w)x\(h) JPEG total", total)
            report("\(w)x\(h) JPEG publish", publish)
        }
        try history.add(String(repeating: "abcde12345abcdef", count: 524288))
        let text = try #require(history.db.fetchClips(SearchCriteria()).first)
        var times: [Double] = []
        for _ in 0..<5 {
            let t = now()
            var previous: TextPreview?
            for _ in 0..<16 {
                let result = try await BoundedPreviewLoader.load(database: history.db, item: text, previous: previous)
                guard case .boundedText(let chunk) = result else { Issue.record("Expected text"); return }
                previous = chunk
            }
            times.append(now() - t)
            try #require(previous?.loadedBytes == 1048576)
        }
        report("16 preview chunks", times)
    }
}
