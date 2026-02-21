import Foundation
import VisionOCRCore

// MARK: - CLI Entry Point

final class CLI {

    static let version = "1.0.0"

    static let usage = """
    ocr - Text extraction powered by Apple Vision

    USAGE
        ocr [OPTIONS] <input> [<input> ...]

    ARGUMENTS
        <input>             One or more files or directories to process.

    OPTIONS
        -o, --output <path> Output file or directory. Defaults to stdout for
                            single files. Required when processing directories.
        -f, --format <fmt>  Output format: txt (default) or json.
        -l, --lang <codes>  Comma-separated BCP-47 language codes.
                            Example: en-US,de-DE,fr-FR
                            Default: automatic detection.
        --fast              Use fast recognition (less accurate, quicker).
        --no-recursive      Do not recurse into subdirectories.
        --blocks            Include per-block bounding boxes (json format only).
        --min-confidence    Minimum confidence threshold 0.0-1.0 (default: 0.0).
        --dpi <n>           DPI for PDF rasterization (default: 150).
        --languages         List all supported recognition languages and exit.
        -v, --version       Print version and exit.
        -h, --help          Show this help message and exit.

    EXAMPLES
        # Single file to stdout
        ocr document.pdf

        # Single file, explicit output
        ocr scan.png -o scan.txt

        # Directory, recursive, JSON output
        ocr ./inbox -o ./results -f json

        # Specific languages
        ocr report.pdf -l de-DE,en-US -o report.txt

        # Pipe to grep
        ocr invoice.pdf | grep -i "total"
    """

    // MARK: - Arguments

    struct Arguments {
        var inputs: [String] = []
        var output: String? = nil
        var format: OutputFormat = .txt
        var languages: [String] = []
        var fast: Bool = false
        var recursive: Bool = true
        var includeBlocks: Bool = false
        var minConfidence: Float = 0.0
        var dpi: Int = 150
        var listLanguages: Bool = false
    }

    // MARK: - Run

    func run() {
        let args = CommandLine.arguments.dropFirst()
        guard !args.isEmpty else {
            printErr(CLI.usage)
            exit(1)
        }

        let parsed: Arguments
        do {
            parsed = try parse(Array(args))
        } catch {
            printErr("error: \(error.localizedDescription)")
            exit(1)
        }

        if parsed.listLanguages {
            handleListLanguages()
            return
        }

        guard !parsed.inputs.isEmpty else {
            printErr("error: no input specified")
            printErr("Run 'ocr --help' for usage.")
            exit(1)
        }

        let options = OCROptions(
            languages: parsed.languages,
            recognitionLevel: parsed.fast ? .fast : .accurate,
            minimumConfidence: parsed.minConfidence,
            includeBlocks: parsed.includeBlocks,
            pdfDPI: parsed.dpi
        )
        let engine = OCREngine(options: options)
        let processor = FileProcessor(engine: engine, format: parsed.format)

        var exitCode: Int32 = 0

        for inputPath in parsed.inputs {
            let inputURL = URL(fileURLWithPath: (inputPath as NSString).expandingTildeInPath)
            var isDir: ObjCBool = false
            let exists = FileManager.default.fileExists(atPath: inputURL.path, isDirectory: &isDir)

            guard exists else {
                printErr("error: no such file or directory: \(inputPath)")
                exitCode = 1
                continue
            }

            if isDir.boolValue {
                guard let outputPath = parsed.output else {
                    printErr("error: --output is required when input is a directory")
                    exit(1)
                }
                let outputURL = URL(fileURLWithPath: (outputPath as NSString).expandingTildeInPath)
                do {
                    try FileManager.default.createDirectory(at: outputURL, withIntermediateDirectories: true)
                } catch {
                    printErr("error: cannot create output directory: \(error.localizedDescription)")
                    exit(1)
                }

                let report = processor.processDirectory(
                    at: inputURL,
                    outputDir: outputURL,
                    recursive: parsed.recursive
                ) { url, current, total in
                    let name = url.lastPathComponent
                    fputs("[\(current)/\(total)] \(name)\n", stderr)
                }

                for entry in report.failed {
                    if case .failure(let error) = entry.result {
                        printErr("error: \(entry.sourceURL.lastPathComponent): \(error.localizedDescription)")
                    }
                    exitCode = 1
                }

                let ok = report.succeeded.count
                let fail = report.failed.count
                fputs("done: \(ok) succeeded, \(fail) failed\n", stderr)

            } else {
                let outputURL: URL? = parsed.output.map {
                    URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath)
                }

                do {
                    if let dest = outputURL,
                       let parent = Optional(dest.deletingLastPathComponent()) {
                        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
                    }
                    let result = try processor.processFile(at: inputURL, outputURL: outputURL)
                    if outputURL == nil {
                        print(result.text, terminator: "")
                    }
                } catch {
                    printErr("error: \(inputURL.lastPathComponent): \(error.localizedDescription)")
                    exitCode = 1
                }
            }
        }

        exit(exitCode)
    }

    // MARK: - List Languages

    private func handleListLanguages() {
        do {
            let langs = try OCREngine.supportedLanguages()
            for lang in langs.sorted() {
                print(lang)
            }
        } catch {
            printErr("error: could not retrieve language list: \(error.localizedDescription)")
            exit(1)
        }
    }

    // MARK: - Argument Parser

    private func parse(_ args: [String]) throws -> Arguments {
        var result = Arguments()
        var i = 0

        while i < args.count {
            let arg = args[i]
            switch arg {
            case "-h", "--help":
                print(CLI.usage)
                exit(0)
            case "-v", "--version":
                print("ocr \(CLI.version)")
                exit(0)
            case "--languages":
                result.listLanguages = true
            case "--fast":
                result.fast = true
            case "--no-recursive":
                result.recursive = false
            case "--blocks":
                result.includeBlocks = true
            case "-o", "--output":
                i += 1
                guard i < args.count else { throw ParseError("--output requires a value") }
                result.output = args[i]
            case "-f", "--format":
                i += 1
                guard i < args.count else { throw ParseError("--format requires a value") }
                guard let fmt = OutputFormat(rawValue: args[i]) else {
                    throw ParseError("unknown format '\(args[i])'. Choose: txt, json")
                }
                result.format = fmt
            case "-l", "--lang":
                i += 1
                guard i < args.count else { throw ParseError("--lang requires a value") }
                result.languages = args[i].split(separator: ",").map(String.init)
            case "--min-confidence":
                i += 1
                guard i < args.count, let v = Float(args[i]) else {
                    throw ParseError("--min-confidence requires a float value")
                }
                result.minConfidence = max(0, min(1, v))
            case "--dpi":
                i += 1
                guard i < args.count, let v = Int(args[i]) else {
                    throw ParseError("--dpi requires an integer value")
                }
                result.dpi = v
            default:
                if arg.hasPrefix("-") {
                    throw ParseError("unknown option: \(arg)")
                }
                result.inputs.append(arg)
            }
            i += 1
        }

        return result
    }

    private func printErr(_ message: String) {
        fputs(message + "\n", stderr)
    }
}

struct ParseError: Error, LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

CLI().run()
