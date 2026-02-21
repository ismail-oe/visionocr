import Foundation

// MARK: - Output Format

public enum OutputFormat: String, CaseIterable {
    case txt
    case json

    public var fileExtension: String { rawValue }
}

// MARK: - Processing Result

public struct ProcessingReport {
    public struct Entry {
        public let sourceURL: URL
        public let outputURL: URL?
        public let result: Result<OCRResult, Error>
    }

    public let entries: [Entry]

    public var succeeded: [Entry] { entries.filter { if case .success = $0.result { return true }; return false } }
    public var failed: [Entry]    { entries.filter { if case .failure = $0.result { return true }; return false } }
}

// MARK: - File Processor

public final class FileProcessor {

    private let engine: OCREngine
    private let format: OutputFormat

    public init(engine: OCREngine, format: OutputFormat = .txt) {
        self.engine = engine
        self.format = format
    }

    // MARK: - Public API

    /// Process a single file. Output written to outputURL (or stdout if nil).
    public func processFile(
        at inputURL: URL,
        outputURL: URL? = nil
    ) throws -> OCRResult {
        let result = try engine.process(file: inputURL)
        if let dest = outputURL {
            try write(result: result, to: dest)
        }
        return result
    }

    /// Process a directory recursively. Returns a full report.
    public func processDirectory(
        at inputDir: URL,
        outputDir: URL?,
        recursive: Bool = true,
        progressHandler: ((URL, Int, Int) -> Void)? = nil
    ) -> ProcessingReport {
        let files = collectFiles(in: inputDir, recursive: recursive)
        var entries: [ProcessingReport.Entry] = []

        for (index, fileURL) in files.enumerated() {
            progressHandler?(fileURL, index + 1, files.count)

            let destURL = outputDir.map { outputURL(for: fileURL, relativeTo: inputDir, in: $0) }

            do {
                if let dest = destURL {
                    try FileManager.default.createDirectory(
                        at: dest.deletingLastPathComponent(),
                        withIntermediateDirectories: true
                    )
                }
                let result = try processFile(at: fileURL, outputURL: destURL)
                entries.append(.init(sourceURL: fileURL, outputURL: destURL, result: .success(result)))
            } catch {
                entries.append(.init(sourceURL: fileURL, outputURL: destURL, result: .failure(error)))
            }
        }

        return ProcessingReport(entries: entries)
    }

    // MARK: - Output Writing

    public func write(result: OCRResult, to url: URL) throws {
        let data: Data
        switch format {
        case .txt:
            data = Data((result.text + "\n").utf8)
        case .json:
            data = try JSONEncoder().encode(JSONPayload(from: result))
        }
        try data.write(to: url, options: .atomic)
    }

    // MARK: - Helpers

    private func collectFiles(in directory: URL, recursive: Bool) -> [URL] {
        let fm = FileManager.default
        let supported = OCREngine.supportedExtensions
        var result: [URL] = []

        let options: FileManager.DirectoryEnumerationOptions = recursive ? [] : [.skipsSubdirectoryDescendants]
        guard let enumerator = fm.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: options.union([.skipsHiddenFiles])
        ) else { return [] }

        for case let fileURL as URL in enumerator {
            let ext = fileURL.pathExtension.lowercased()
            if supported.contains(ext) {
                result.append(fileURL)
            }
        }

        return result.sorted { $0.path < $1.path }
    }

    private func outputURL(for file: URL, relativeTo base: URL, in outputDir: URL) -> URL {
        let relative = file.path.hasPrefix(base.path)
            ? String(file.path.dropFirst(base.path.count + 1))
            : file.lastPathComponent

        let withoutExt = (relative as NSString).deletingPathExtension
        return outputDir
            .appendingPathComponent(withoutExt)
            .appendingPathExtension(format.fileExtension)
    }
}

// MARK: - JSON Serialization

private struct JSONPayload: Encodable {
    let sourceFile: String
    let pageCount: Int
    let confidence: Float
    let text: String
    let blocks: [Block]

    struct Block: Encodable {
        let page: Int
        let text: String
        let confidence: Float
        let x: Double
        let y: Double
        let width: Double
        let height: Double
    }

    init(from result: OCRResult) {
        self.sourceFile = result.sourceFile.path
        self.pageCount = result.pageCount
        self.confidence = result.confidence
        self.text = result.text
        self.blocks = result.blocks.map {
            Block(
                page: $0.page,
                text: $0.text,
                confidence: $0.confidence,
                x: Double($0.boundingBox.origin.x),
                y: Double($0.boundingBox.origin.y),
                width: Double($0.boundingBox.width),
                height: Double($0.boundingBox.height)
            )
        }
    }
}
