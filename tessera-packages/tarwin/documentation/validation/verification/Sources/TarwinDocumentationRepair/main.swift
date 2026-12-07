import Foundation
import TarwinDocumentationIndexVerificationCore

/// Repair every strict operator conversion pair in one pass: re-emit pages
/// whose markdown sources drifted underneath the conversion lane and move
/// the per-pair and aggregate counts in both conversion ledgers.
///
/// The batch driver exists because package-owned markdown sources are edited
/// by the lanes owning those packages, not by the documentation lane. Every
/// page rewrite still goes through the same audited one-pair transformation
/// as `convert-tarwin-operator-page`; a pair the transformation refuses is
/// left untouched and reported rather than partially repaired.
func repairMain(arguments: [String]) -> Int {
  var explicitRoot: String?
  var benchmark = false
  var index = 1
  while index < arguments.count {
    switch arguments[index] {
    case "--help":
      print("usage: repair-tarwin-operator-conversions [--tarwin-root <tessera-packages/tarwin>] [--benchmark]")
      return 0
    case "--tarwin-root":
      index += 1
      guard index < arguments.count else {
        print("FAIL [arguments] --tarwin-root requires a path")
        return 2
      }
      explicitRoot = arguments[index]
    case let value where value.hasPrefix("--tarwin-root="):
      explicitRoot = String(value.dropFirst("--tarwin-root=".count))
    case "--benchmark":
      benchmark = true
    case let unknown:
      print("FAIL [arguments] unknown argument \(unknown)")
      return 2
    }
    index += 1
  }

  var discovery = TarwinDocumentationIndexVerifier()
  let start = FileManager.default.currentDirectoryPath
  guard let tarwinRoot = explicitRoot ?? discovery.discoverTarwinRoot(from: start) else {
    print("FAIL [root] could not discover tessera-packages/tarwin above \(start); pass --tarwin-root")
    return 2
  }

  let repairStarted = Date()
  let report = TarwinDocumentationIndexVerifier.repairOperatorConversions(tarwinRoot: tarwinRoot)
  print(
    "repair: \(report.rewrittenPages.count) pages re-emitted, \(report.recountedPairs.count) pairs recounted, " +
      "\(report.unchangedPairs) pairs already exact, \(report.failures.count) failures"
  )
  for file in report.rewrittenPages {
    print("re-emitted \(file)")
  }
  for failure in report.failures {
    print("FAIL [repair] \(failure)")
  }
  if benchmark {
    let elapsedMilliseconds = Int((Date().timeIntervalSince(repairStarted) * 1000).rounded())
    print(
      "BENCHMARK tarwin-operator-conversion-repair elapsed_ms=\(elapsedMilliseconds) " +
        "rewritten_pages=\(report.rewrittenPages.count) recounted_pairs=\(report.recountedPairs.count)"
    )
  }
  return report.failures.isEmpty ? 0 : 1
}

exit(Int32(repairMain(arguments: CommandLine.arguments)))
