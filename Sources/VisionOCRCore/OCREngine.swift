import Foundation
import Vision
import PDFKit
import AppKit

// MARK: - Public Types

public struct OCRResult {
    public let text: String
    public let confidence: Float
    public let blocks: [TextBlock]
    public let pageCount: Int
    public let sourceFile: URL

    public struct TextBlock {
        public let text: String
        public let confidence: Float
        public let boundingBox: CGRect
        public let page: Int
    }
}

public struct OCROptions {
    /// BCP-47 language codes, e.g. ["en-US", "de-DE", "fr-FR"]
    /// Empty array = automatic language detection
    public var languages: [String]

    /// Recognition level: .accurate or .fast
    public var recognitionLevel: VNRequestTextRecognitionLevel

    /// Minimum confidence threshold (0.0 – 1.0)
    public var minimumConfidence: Float

    /// Include bounding box data per text block
    public var includeBlocks: Bool

    /// DPI override for rasterizing PDF pages (default: 150)
    public var pdfDPI: Int

    public init(
        languages: [String] = [],
        recognitionLevel: VNRequestTextRecognitionLevel = .accurate,
        minimumConfidence: Float = 0.0,
        includeBlocks: Bool = false,
        pdfDPI: Int = 150
    ) {
        self.languages = languages
        self.recognitionLevel = recognitionLevel
        self.minimumConfidence = minimumConfidence
        self.includeBlocks = includeBlocks
        self.pdfDPI = pdfDPI
    }
}

public enum OCRError: Error, LocalizedError {
    case unsupportedFileType(String)
    case imageLoadFailed(URL)
    case pdfLoadFailed(URL)
    case recognitionFailed(String)
    case noTextFound

    public var errorDescription: String? {
        switch self {
        case .unsupportedFileType(let ext):
            return "Unsupported file type: .\(ext)"
        case .imageLoadFailed(let url):
            return "Failed to load image: \(url.lastPathComponent)"
        case .pdfLoadFailed(let url):
            return "Failed to load PDF: \(url.lastPathComponent)"
        case .recognitionFailed(let reason):
            return "Recognition failed: \(reason)"
        case .noTextFound:
            return "No text found in document"
        }
    }
}

// MARK: - OCR Engine

public final class OCREngine {

    public static let supportedImageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "tiff", "tif", "bmp", "gif", "heic", "heif", "webp"
    ]

    public static let supportedExtensions: Set<String> = supportedImageExtensions.union(["pdf"])

    private let options: OCROptions

    public init(options: OCROptions = OCROptions()) {
        self.options = options
    }

    // MARK: - Public API

    /// Process a single file (image or PDF). Throws on failure.
    public func process(file url: URL) throws -> OCRResult {
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "pdf":
            return try processPDF(url: url)
        case let e where Self.supportedImageExtensions.contains(e):
            return try processImage(url: url)
        default:
            throw OCRError.unsupportedFileType(ext)
        }
    }

    // MARK: - Image Processing

    private func processImage(url: URL) throws -> OCRResult {
        guard let nsImage = NSImage(contentsOf: url),
              let cgImage = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            throw OCRError.imageLoadFailed(url)
        }
        let blocks = try recognizeText(in: cgImage, page: 1)
        return buildResult(blocks: blocks, pageCount: 1, source: url)
    }

    // MARK: - PDF Processing

    private func processPDF(url: URL) throws -> OCRResult {
        guard let pdfDocument = PDFDocument(url: url) else {
            throw OCRError.pdfLoadFailed(url)
        }

        let pageCount = pdfDocument.pageCount
        var allBlocks: [OCRResult.TextBlock] = []

        for pageIndex in 0..<pageCount {
            guard let page = pdfDocument.page(at: pageIndex) else { continue }

            // First try native PDF text layer
            if let nativeText = page.string, !nativeText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let block = OCRResult.TextBlock(
                    text: nativeText,
                    confidence: 1.0,
                    boundingBox: .zero,
                    page: pageIndex + 1
                )
                allBlocks.append(block)
                continue
            }

            // Fall back to Vision OCR on rasterized page
            guard let cgImage = rasterizePDFPage(page) else { continue }
            let pageBlocks = try recognizeText(in: cgImage, page: pageIndex + 1)
            allBlocks.append(contentsOf: pageBlocks)
        }

        return buildResult(blocks: allBlocks, pageCount: pageCount, source: url)
    }

    private func rasterizePDFPage(_ page: PDFPage) -> CGImage? {
        let scale = CGFloat(options.pdfDPI) / 72.0
        let bounds = page.bounds(for: .mediaBox)
        let width = Int(bounds.width * scale)
        let height = Int(bounds.height * scale)

        guard width > 0, height > 0 else { return nil }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: scale, y: scale)

        NSGraphicsContext.saveGraphicsState()
        let nsContext = NSGraphicsContext(cgContext: context, flipped: false)
        NSGraphicsContext.current = nsContext
        page.draw(with: .mediaBox, to: context)
        NSGraphicsContext.restoreGraphicsState()

        return context.makeImage()
    }

    // MARK: - Vision Recognition

    private func recognizeText(in cgImage: CGImage, page: Int) throws -> [OCRResult.TextBlock] {
        var recognizedBlocks: [OCRResult.TextBlock] = []
        var recognitionError: Error?

        let request = VNRecognizeTextRequest { request, error in
            if let error = error {
                recognitionError = error
                return
            }
            guard let observations = request.results as? [VNRecognizedTextObservation] else { return }
            for observation in observations {
                guard let candidate = observation.topCandidates(1).first else { continue }
                let block = OCRResult.TextBlock(
                    text: candidate.string,
                    confidence: candidate.confidence,
                    boundingBox: observation.boundingBox,
                    page: page
                )
                recognizedBlocks.append(block)
            }
        }

        request.recognitionLevel = options.recognitionLevel
        request.usesLanguageCorrection = true

        if !options.languages.isEmpty {
            request.recognitionLanguages = options.languages
        }

        if options.minimumConfidence > 0 {
            request.minimumTextHeight = 0.0 // handled post-filter
        }

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try handler.perform([request])

        if let error = recognitionError {
            throw OCRError.recognitionFailed(error.localizedDescription)
        }

        return recognizedBlocks.filter { $0.confidence >= options.minimumConfidence }
    }

    // MARK: - Result Assembly

    private func buildResult(blocks: [OCRResult.TextBlock], pageCount: Int, source: URL) -> OCRResult {
        let text = blocks.map { $0.text }.joined(separator: "\n")
        let avgConfidence = blocks.isEmpty ? 0.0 : blocks.map { $0.confidence }.reduce(0, +) / Float(blocks.count)
        return OCRResult(
            text: text,
            confidence: avgConfidence,
            blocks: options.includeBlocks ? blocks : [],
            pageCount: pageCount,
            sourceFile: source
        )
    }
}

// MARK: - Supported Languages

public extension OCREngine {
    /// Returns all BCP-47 language codes supported by the current platform.
    static func supportedLanguages() throws -> [String] {
        return try VNRecognizeTextRequest.supportedRecognitionLanguages(
            for: .accurate,
            revision: VNRecognizeTextRequestRevision3
        )
    }
}
