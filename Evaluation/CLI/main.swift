import Foundation
import RecallEvalCore
import RecallKit

@main
struct RecallEvalCLI {
    static func main() async {
        UserDefaults.standard.set("zh-Hans", forKey: RecallLocalization.languageKey)

        let args = Array(CommandLine.arguments.dropFirst())
        if args.contains("--help") || args.contains("-h") {
            printUsage()
            return
        }

        var writeBaselinePath: String?
        var comparePath: String?
        var skipStorage = false
        var storageRecords = 10_000
        var liveLocal = false
        var localModel: String?
        var localBaseURL = "http://127.0.0.1:11434/v1"

        var i = 0
        while i < args.count {
            switch args[i] {
            case "--write-baseline":
                guard i + 1 < args.count else { fail("Missing path after --write-baseline") }
                writeBaselinePath = args[i + 1]
                i += 2
            case "--compare":
                guard i + 1 < args.count else { fail("Missing path after --compare") }
                comparePath = args[i + 1]
                i += 2
            case "--skip-storage":
                skipStorage = true
                i += 1
            case "--storage-records":
                guard i + 1 < args.count, let count = Int(args[i + 1]), count >= 10 else {
                    fail("Invalid value for --storage-records")
                }
                storageRecords = count
                i += 2
            case "--live-local":
                liveLocal = true
                i += 1
            case "--model":
                guard i + 1 < args.count else { fail("Missing model name after --model") }
                localModel = args[i + 1]
                i += 2
            case "--base-url":
                guard i + 1 < args.count else { fail("Missing URL after --base-url") }
                localBaseURL = args[i + 1]
                i += 2
            default:
                fail("Unknown argument: \(args[i])")
            }
        }

        // Handle SIGINT gracefully for cancellation contract
        signal(SIGINT, SIG_IGN)
        let sigintSource = DispatchSource.makeSignalSource(signal: SIGINT, queue: .global())
        let evalTask = Task<Void, Never> {
            do {
                var customResponder: (any LLMResponding)?
                let mode: String
                if liveLocal {
                    guard let localModel, !localModel.isEmpty else {
                        fail("--live-local requires --model <name>")
                    }
                    customResponder = try LoopbackLocalEvalAdapter.makeResponder(
                        baseURLString: localBaseURL,
                        model: localModel
                    )
                    mode = "live-local:\(localModel)"
                } else {
                    mode = "deterministic-offline"
                }

                let output = try await RecallEvalRunner.runAll(
                    mode: mode,
                    storageRecordCount: storageRecords,
                    skipStorage: skipStorage,
                    customGroundingResponder: customResponder
                )

                var comparison: EvalComparisonResult?
                if let comparePath {
                    let baselineURL = URL(fileURLWithPath: comparePath)
                    let baseline = try EvalReport.load(from: baselineURL)
                    comparison = EvalComparisonResult.compare(current: output.baseline, baseline: baseline)
                }

                print(EvalReport.formatTerminalReport(
                    output.baseline,
                    comparison: comparison,
                    holdoutFailedIDs: output.holdoutFailedIDs
                ))

                if let writeBaselinePath {
                    guard !liveLocal else {
                        fail("Refusing to overwrite deterministic baseline from --live-local run.")
                    }
                    let outURL = URL(fileURLWithPath: writeBaselinePath)
                    try EvalReport.write(output.baseline, to: outURL)
                    print("\nBaseline written to \(outURL.path)")
                }

                if let comparison, !comparison.passed {
                    fputs("RecallEval gate failed: regression detected.\n", stderr)
                    Foundation.exit(1)
                }
            } catch is CancellationError {
                fputs("RecallEval cancelled by user.\n", stderr)
                Foundation.exit(130)
            } catch {
                fputs("RecallEval error: \(error.localizedDescription)\n", stderr)
                Foundation.exit(1)
            }
        }

        sigintSource.setEventHandler {
            evalTask.cancel()
        }
        sigintSource.resume()
        await evalTask.value
        sigintSource.cancel()
    }

    private static func printUsage() {
        print("""
        RecallEval — Offline-first AI quality & storage performance evaluation CLI
        Usage:
          swift run RecallEval [options]
        Options:
          --write-baseline <path>   Run deterministic offline eval and write baseline JSON
          --compare <path>          Compare current metrics & holdout per-query results against baseline JSON
          --skip-storage            Skip 10,000-record storage benchmark
          --storage-records <N>     Override synthetic storage benchmark record count (default 10000)
          --live-local              Opt-in local loopback-only model evaluation (127.0.0.1/localhost only)
          --model <name>            Model name for --live-local
          --base-url <url>          Loopback endpoint URL (default http://127.0.0.1:11434/v1)
        """)
    }

    private static func fail(_ message: String) -> Never {
        fputs("ERROR: \(message)\n", stderr)
        Foundation.exit(2)
    }
}
