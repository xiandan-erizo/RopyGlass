import Darwin
import Foundation
import Vision

/// Headless, idle-exit Vision OCR subprocess (`RopyGlass --ocr-worker`).
/// Keeping Vision / Espresso neural weights out of the main UI process cuts resident memory by ~60–140 MB.
enum OCRWorkerMain {
    struct Request: Codable {
        let id: Int64
        let path: String
    }

    struct Response: Codable {
        let id: Int64
        let text: String
    }

    static let idleTimeoutMs: Int32 = 12_000

    static func run() {
        signal(SIGPIPE, SIG_IGN)
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()

        while true {
            var pfd = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
            let ready = poll(&pfd, 1, idleTimeoutMs)
            if ready == 0 {
                // Idle timeout reached: exit cleanly so all Vision/ANE/Espresso memory returns to macOS.
                break
            }
            if ready < 0 {
                if errno == EINTR { continue }
                break
            }
            if (pfd.revents & Int16(POLLIN)) != 0 {
                let n = Darwin.read(STDIN_FILENO, &chunk, chunk.count)
                if n > 0 {
                    buffer.append(contentsOf: chunk[0..<n])
                    while let newline = buffer.firstIndex(of: 0x0A) {
                        let line = Data(buffer[..<newline])
                        buffer.removeSubrange(...newline)
                        guard !line.isEmpty, let request = try? decoder.decode(Request.self, from: line) else { continue }
                        let text = autoreleasepool { recognize(path: request.path) }
                        if var encoded = try? encoder.encode(Response(id: request.id, text: text)) {
                            encoded.append(0x0A)
                            writeAll(encoded)
                        }
                    }
                } else if n == 0 {
                    break
                } else if errno != EINTR {
                    break
                }
            } else if (pfd.revents & Int16(POLLHUP | POLLERR | POLLNVAL)) != 0 {
                break
            }
        }
    }

    private static func writeAll(_ data: Data) {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var written = 0
            while written < data.count {
                let n = Darwin.write(STDOUT_FILENO, base.advanced(by: written), data.count - written)
                if n > 0 {
                    written += n
                } else if n < 0 && errno == EINTR {
                    continue
                } else {
                    break
                }
            }
        }
    }

    private static func recognize(path: String) -> String {
        let url = URL(filePath: path, directoryHint: .notDirectory)
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        let handler = VNImageRequestHandler(url: url, options: [:])
        guard (try? handler.perform([request])) != nil, let observations = request.results else { return "" }
        return observations
            .compactMap { $0.topCandidates(1).first?.string }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Manages a single lazily-spawned, idle-exiting `--ocr-worker` subprocess on a background serial queue.
final class OCRClient: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.ropy.glass.ocr.client", qos: .utility)
    private let executableURL: URL?
    private var process: Process?
    private var stdinHandle: FileHandle?
    private var stdoutHandle: FileHandle?
    private var pending: [Int64: (String) -> Void] = [:]
    private var readBuffer = Data()
    private var isShuttingDown = false

    init(executableURL: URL? = nil) {
        if let executableURL {
            self.executableURL = executableURL
        } else if Bundle.main.bundleURL.pathExtension == "app" || Bundle.main.executableURL?.lastPathComponent == "RopyGlass" {
            self.executableURL = Bundle.main.executableURL
        } else {
            self.executableURL = nil
        }
    }

    deinit {
        shutdown()
    }

    func recognize(url: URL, clipID: Int64, completion: @escaping @Sendable (String) -> Void) {
        queue.async { [weak self] in
            self?.enqueue(url: url, clipID: clipID, completion: completion)
        }
    }

    func shutdown() {
        queue.async { [weak self] in
            guard let self else { return }
            self.isShuttingDown = true
            self.teardownLocked(terminate: true)
        }
    }

    private func enqueue(url: URL, clipID: Int64, completion: @escaping @Sendable (String) -> Void) {
        guard !isShuttingDown else { return }
        guard ensureWorkerLocked(), let stdinHandle else { return }
        guard var line = try? JSONEncoder().encode(OCRWorkerMain.Request(id: clipID, path: url.path)) else { return }
        line.append(0x0A)
        pending[clipID] = completion
        do {
            try stdinHandle.write(contentsOf: line)
        } catch {
            // Worker exited right between poll and write; respawn once and retry.
            teardownLocked(terminate: false)
            guard ensureWorkerLocked(), let retryHandle = self.stdinHandle else {
                pending.removeValue(forKey: clipID)
                return
            }
            pending[clipID] = completion
            do {
                try retryHandle.write(contentsOf: line)
            } catch {
                pending.removeValue(forKey: clipID)
                teardownLocked(terminate: true)
            }
        }
    }

    private func ensureWorkerLocked() -> Bool {
        if let process, process.isRunning, stdinHandle != nil {
            return true
        }
        teardownLocked(terminate: false)
        guard let executableURL, FileManager.default.isExecutableFile(atPath: executableURL.path) else {
            return false
        }

        let proc = Process()
        proc.executableURL = executableURL
        proc.arguments = ["--ocr-worker"]
        let inPipe = Pipe()
        let outPipe = Pipe()
        proc.standardInput = inPipe
        proc.standardOutput = outPipe
        proc.standardError = FileHandle.nullDevice

        let reader = outPipe.fileHandleForReading
        reader.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            self?.queue.async { [weak self] in
                self?.handleStdout(data: data, from: proc)
            }
        }
        proc.terminationHandler = { [weak self] finished in
            self?.queue.async { [weak self] in
                guard let self, self.process === finished else { return }
                self.teardownLocked(terminate: false)
            }
        }

        do {
            try proc.run()
        } catch {
            reader.readabilityHandler = nil
            try? inPipe.fileHandleForWriting.close()
            try? inPipe.fileHandleForReading.close()
            try? outPipe.fileHandleForWriting.close()
            try? outPipe.fileHandleForReading.close()
            return false
        }

        // Close parent copies of child endpoints so EOF propagates cleanly.
        try? inPipe.fileHandleForReading.close()
        try? outPipe.fileHandleForWriting.close()

        self.process = proc
        self.stdinHandle = inPipe.fileHandleForWriting
        self.stdoutHandle = reader
        self.readBuffer.removeAll(keepingCapacity: true)
        return true
    }

    private func handleStdout(data: Data, from proc: Process) {
        guard process === proc else { return }
        if data.isEmpty {
            teardownLocked(terminate: false)
            return
        }
        readBuffer.append(data)
        let decoder = JSONDecoder()
        while let newline = readBuffer.firstIndex(of: 0x0A) {
            let line = Data(readBuffer[..<newline])
            readBuffer.removeSubrange(...newline)
            guard !line.isEmpty, let response = try? decoder.decode(OCRWorkerMain.Response.self, from: line) else {
                continue
            }
            if let callback = pending.removeValue(forKey: response.id), !response.text.isEmpty {
                callback(response.text)
            }
        }
    }

    private func teardownLocked(terminate: Bool) {
        stdoutHandle?.readabilityHandler = nil
        try? stdinHandle?.close()
        try? stdoutHandle?.close()
        if terminate, let process, process.isRunning {
            process.terminate()
        }
        stdinHandle = nil
        stdoutHandle = nil
        process = nil
        readBuffer.removeAll(keepingCapacity: false)
        pending.removeAll(keepingCapacity: false)
    }
}
