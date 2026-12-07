import Foundation
import TarwinDocumentationIndexVerificationCore

/// Rewrite one existing operator DocKit page from its markdown source using
/// the line-preserving conversion contract audited by
/// `verify-tarwin-documentation-index`.
///
/// The tool deliberately takes both files explicitly. It never discovers or
/// rewrites a tree-wide conversion set, because a source edit and its page
/// conversion are supposed to be reviewed together in one request. Additive
/// integration material after the conversion source-end marker is preserved;
/// unmarked additive content is refused rather than discarded.
func conversionMain(arguments: [String]) -> Int {
  var sourcePath: String?
  var pagePath: String?
  var benchmark = false
  var index = 1
  while index < arguments.count {
    switch arguments[index] {
    case "--help":
      print("usage: convert-tarwin-operator-page --source <markdown-file> --page <dokit-swift-page> [--benchmark]")
      return 0
    case "--source":
      index += 1
      guard index < arguments.count else {
        print("FAIL [arguments] --source requires a markdown file")
        return 2
      }
      sourcePath = arguments[index]
    case "--page":
      index += 1
      guard index < arguments.count else {
        print("FAIL [arguments] --page requires a DocKit Swift page")
        return 2
      }
      pagePath = arguments[index]
    case "--benchmark":
      benchmark = true
    case let unknown:
      print("FAIL [arguments] unknown argument \(unknown)")
      return 2
    }
    index += 1
  }

  guard let sourcePath, let pagePath else {
    print("FAIL [arguments] both --source and --page are required")
    return 2
  }

  do {
    let conversionStarted = Date()
    let markdown = try String(contentsOfFile: sourcePath, encoding: .utf8)
    let existingPage = try String(contentsOfFile: pagePath, encoding: .utf8)
    let rewritten = try TarwinDocumentationIndexVerifier.rewrittenDocKitPage(
      markdown: markdown,
      existingPage: existingPage
    )
    try rewritten.write(toFile: pagePath, atomically: true, encoding: .utf8)
    print("converted \(sourcePath) into \(pagePath)")
    if benchmark {
      let elapsedMilliseconds = Int((Date().timeIntervalSince(conversionStarted) * 1000).rounded())
      let normalizedMarkdown = markdown
        .replacingOccurrences(of: "\r\n", with: "\n")
        .replacingOccurrences(of: "\r", with: "\n")
      let sourceLines = normalizedMarkdown.split(separator: "\n", omittingEmptySubsequences: false).count
      print(
        "BENCHMARK tarwin-operator-page-conversion elapsed_ms=\(elapsedMilliseconds) " +
          "source_lines=\(sourceLines) emitted_bytes=\(rewritten.utf8.count)"
      )
    }
    return 0
  } catch {
    print("FAIL [conversion] \(error)")
    return 1
  }
}

exit(Int32(conversionMain(arguments: CommandLine.arguments)))
