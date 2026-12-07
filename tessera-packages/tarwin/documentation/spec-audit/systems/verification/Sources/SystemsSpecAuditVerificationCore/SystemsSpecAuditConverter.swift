import Foundation

/// An error reported while regenerating systems specification-audit pages.
public enum SystemsSpecAuditConversionError: Error {
  /// The repository root could not be inferred and no override was supplied.
  case repositoryRootNotFound
  /// The rolling markdown ledger could not be read.
  case unreadableMarkdown(path: String, message: String)
  /// A required systems section heading is absent from the rolling ledger.
  case missingSection(Int)
  /// The ledger cannot be represented faithfully by the canonical generated
  /// page form. The messages are the verifier's structural diagnostics.
  case invalidLedger([String])
}

extension SystemsSpecAuditConversionError: LocalizedError {
  /// A human-readable description of the conversion failure.
  public var errorDescription: String? {
    switch self {
    case .repositoryRootNotFound:
      return "could not infer repository root; pass --repo"
    case let .unreadableMarkdown(path, message):
      return "could not read \(path): \(message)"
    case let .missingSection(number):
      return "§\(number): no markdown heading found"
    case let .invalidLedger(messages):
      return messages.joined(separator: "\n")
    }
  }
}

/// Deterministic regenerator for the systems specification-audit DocKit pages.
///
/// The converter shares the verifier's markdown transformation rather than
/// implementing a second interpretation of the ledger. It returns complete
/// file contents keyed by file name so callers decide whether to check or
/// write the canonical generated pages.
public struct SystemsSpecAuditConverter {
  /// Create a converter.
  public init() {}

  /// Resolve the repository root used by the converter.
  ///
  /// An override is expanded and standardised. Without an override, the root
  /// is inferred by walking upward from the current directory until
  /// `tessera-packages/tarwin/docs/spec-audit.md` is found.
  public func repositoryRoot(override repositoryOverride: String? = nil) throws -> String {
    if let repositoryOverride {
      let expanded = (repositoryOverride as NSString).expandingTildeInPath
      return URL(fileURLWithPath: expanded).standardizedFileURL.path
    }
    let verifier = SystemsSpecAuditVerifier()
    guard let inferred = verifier.inferRepositoryRoot(from: FileManager.default.currentDirectoryPath) else {
      throw SystemsSpecAuditConversionError.repositoryRootNotFound
    }
    return inferred
  }

  /// Render every §19–§35 section page and the shard index from the rolling
  /// markdown ledger.
  ///
  /// When `repositoryOverride` is nil, the repository root is inferred by
  /// walking upward from the current directory until
  /// `tessera-packages/tarwin/docs/spec-audit.md` is found. The returned keys
  /// are the canonical file names in the systems shard; the values are complete
  /// UTF-8 Swift source files.
  public func convert(repositoryOverride: String? = nil) throws -> [String: String] {
    let repository = try repositoryRoot(override: repositoryOverride)

    let markdownPath = (repository as NSString).appendingPathComponent("tessera-packages/tarwin/docs/spec-audit.md")
    let markdownText: String
    do {
      markdownText = try String(contentsOfFile: markdownPath, encoding: .utf8)
    } catch {
      throw SystemsSpecAuditConversionError.unreadableMarkdown(
        path: markdownPath,
        message: error.localizedDescription
      )
    }

    var verifier = SystemsSpecAuditVerifier()
    let markdownLines = markdownText.components(separatedBy: "\n")
    let spans = verifier.sectionSpans(markdownLines)
    var converted: [String: String] = [:]
    var missingSections: [Int] = []

    for number in SystemsSpecAuditVerifier.sectionFiles.keys.sorted() {
      guard let span = spans[number] else {
        missingSections.append(number)
        continue
      }
      guard let fileName = SystemsSpecAuditVerifier.sectionFiles[number],
            let page = verifier.renderSectionPage(
              number,
              markdownLines: markdownLines,
              span: span
            ) else {
        continue
      }
      converted[fileName] = page
    }

    if let missing = missingSections.first {
      throw SystemsSpecAuditConversionError.missingSection(missing)
    }
    if let shardIndex = verifier.renderShardIndex(markdownLines: markdownLines, spans: spans) {
      converted["SystemsSpecAuditIndex.swift"] = shardIndex
    }
    if !verifier.failureSummaries.isEmpty {
      throw SystemsSpecAuditConversionError.invalidLedger(verifier.failureSummaries)
    }
    return converted
  }

  /// Write converted pages into a systems documentation shard.
  ///
  /// The shard directory is created when needed. Files whose contents already
  /// match are left untouched. The return value counts files written because
  /// they were missing or different and files that were already unchanged.
  public func writeConvertedPages(
    _ converted: [String: String],
    shardDirectory: String
  ) throws -> (updated: Int, unchanged: Int) {
    try FileManager.default.createDirectory(atPath: shardDirectory, withIntermediateDirectories: true)
    var updated = 0
    var unchanged = 0
    for (fileName, generated) in converted.sorted(by: { $0.key < $1.key }) {
      let path = (shardDirectory as NSString).appendingPathComponent(fileName)
      let generatedData = Data(generated.utf8)
      let existingData = try? Data(contentsOf: URL(fileURLWithPath: path))
      if existingData == generatedData {
        unchanged += 1
      } else {
        try generatedData.write(to: URL(fileURLWithPath: path), options: .atomic)
        updated += 1
      }
    }
    return (updated, unchanged)
  }

  /// Return human-readable differences between converted pages and a shard.
  ///
  /// An empty result means every canonical section file exists and matches
  /// the deterministic conversion byte-for-byte.
  public func conversionDifferences(
    _ converted: [String: String],
    shardDirectory: String
  ) -> [String] {
    var differences: [String] = []
    for (fileName, generated) in converted.sorted(by: { $0.key < $1.key }) {
      let path = (shardDirectory as NSString).appendingPathComponent(fileName)
      guard let existingData = try? Data(contentsOf: URL(fileURLWithPath: path)) else {
        differences.append("\(fileName): missing or unreadable")
        continue
      }
      if existingData != Data(generated.utf8) {
        differences.append("\(fileName): differs from canonical generated conversion")
      }
    }
    return differences
  }
}
