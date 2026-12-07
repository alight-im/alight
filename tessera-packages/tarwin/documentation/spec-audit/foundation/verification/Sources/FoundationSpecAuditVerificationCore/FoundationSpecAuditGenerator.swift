import Foundation

/// Reproducible generator for the eighteen foundation specification-audit
/// section pages.
///
/// The rolling markdown ledger remains the input. Generation is deliberately
/// limited to the mechanical section-page surface: the shard index and the
/// verification page contain prose censuses that are checked by the verifier
/// rather than regenerated blindly.
public struct FoundationSpecAuditGenerator {
  /// Create a generator with no accumulated state.
  public init() {}

  enum Mode {
    case check
    case write
  }

  struct GeneratedFile {
    var name: String
    var content: String
  }

  struct GenerationResult {
    var files: [GeneratedFile]
    var errors: [String]
  }

  /// Generate every section page in memory. No file is written here; the
  /// command-line adapter decides whether the result is a check or a write.
  func generate(repository: String) -> GenerationResult {
    let markdownPath = (repository as NSString).appendingPathComponent("tessera-packages/tarwin/docs/spec-audit.md")
    let markdownLines: [String]
    do {
      markdownLines = try String(contentsOfFile: markdownPath, encoding: .utf8).components(separatedBy: "\n")
    } catch {
      return GenerationResult(
        files: [],
        errors: ["could not read \(markdownPath): \(error.localizedDescription)"]
      )
    }

    let verifier = FoundationSpecAuditVerifier()
    let spans = verifier.sectionSpans(markdownLines)
    var files: [GeneratedFile] = []
    var errors: [String] = []

    for number in FoundationSpecAuditVerifier.sectionFiles.keys.sorted() {
      guard let fileName = FoundationSpecAuditVerifier.sectionFiles[number] else { continue }
      guard let span = spans[number] else {
        errors.append("§\(number): no markdown heading found")
        continue
      }

      let (start, end) = span
      let body = Array(markdownLines[start..<end])
      var transformationVerifier = FoundationSpecAuditVerifier()
      let nodes = transformationVerifier.transformBody(body, firstSourceLine: start + 1)
      errors.append(contentsOf: transformationVerifier.failures.map { "§\(number) \($0.check): \($0.message)" })

      let heading = markdownLines[start - 1]
      guard let headingMatch = verifier.firstMatch(pattern: ##"^### §[0-9]+ (.*) — ([A-Za-z]+)$"##, in: heading) else {
        errors.append("§\(number): unparseable markdown heading")
        continue
      }
      let titlePart = verifier.capture(headingMatch, 1, in: heading)
      let status = verifier.capture(headingMatch, 2, in: heading)
      let digest = verifier.sourceSpanDigest(markdownLines: markdownLines, start: start, end: end)
      let documentPath = verifier.canonicalDocPath(sectionNumber: number, titlePart: titlePart)
      let typeName = fileName.replacingOccurrences(of: ".swift", with: "")

      if let rawStringError = rawStringTransportError(section: number, nodes: nodes) {
        errors.append(rawStringError)
        continue
      }

      files.append(GeneratedFile(
        name: fileName,
        content: renderSectionPage(
          number: number,
          typeName: typeName,
          titlePart: titlePart,
          status: status,
          documentPath: documentPath,
          start: start,
          end: end,
          digest: digest,
          nodes: nodes
        )
      ))
    }

    return GenerationResult(files: files, errors: errors)
  }

  /// Raw documentation strings are exact transport for ledger markdown. The
  /// renderer widens their delimiter beyond every terminator or escape-shaped
  /// hash run in the evidence, so those bytes remain literal source text. A
  /// carriage return still cannot be transported exactly because Swift
  /// multiline-string extraction normalises it to a line feed, and most ASCII
  /// control characters are not valid printable source text, so generation
  /// refuses them instead of silently corrupting the audit.
  func rawStringTransportError(
    section number: Int,
    nodes: [FoundationSpecAuditVerifier.MarkdownNode]
  ) -> String? {
    for (index, node) in nodes.enumerated() {
      for line in node.lines {
        if line.contains("\r") {
          return "§\(number) node \(index + 1): payload contains a carriage return that extraction would normalise"
        }
        if line.unicodeScalars.contains(where: { scalar in
          scalar.value == 0x7f || (scalar.value < 0x20 && scalar.value != 0x09)
        }) {
          return "§\(number) node \(index + 1): payload contains an unprintable ASCII control character that raw Swift source cannot transport safely"
        }
      }
    }
    return nil
  }

  /// Return the narrowest raw-string delimiter width that carries every line
  /// literally. In a raw string of width `n`, a backslash followed by `n`
  /// hashes opens an escape or interpolation; a longer hash run still matches
  /// after the first `n` hashes and is diagnosed as an invalid escape delimiter.
  /// A run of at least three quotes followed by at least `n` hashes closes
  /// the literal at its final three quotes; extra hashes make that closing
  /// delimiter invalid even though it still terminates the literal. Every
  /// hash run therefore excludes all widths up to its own length.
  func rawStringDelimiterWidth(lines: [String]) -> Int {
    var closingWidthLimit = 0
    var escapeWidthLimit = 0
    for line in lines {
      let characters = Array(line)
      var index = 0
      while index < characters.count {
        if characters[index] == "\\" {
          let hashes = followingHashCount(in: characters, after: index + 1)
          escapeWidthLimit = max(escapeWidthLimit, hashes)
          index += 1
        } else if characters[index] == "\"" {
          var quoteEnd = index
          while quoteEnd < characters.count, characters[quoteEnd] == "\"" {
            quoteEnd += 1
          }
          if quoteEnd - index >= 3 {
            let hashes = followingHashCount(in: characters, after: quoteEnd)
            closingWidthLimit = max(closingWidthLimit, hashes)
          }
          index = quoteEnd
        } else {
          index += 1
        }
      }
    }
    return max(closingWidthLimit, escapeWidthLimit) + 1
  }

  func followingHashCount(in characters: [Character], after start: Int) -> Int {
    var index = start
    var count = 0
    while index < characters.count, characters[index] == "#" {
      count += 1
      index += 1
    }
    return count
  }

  func renderSectionPage(
    number: Int,
    typeName: String,
    titlePart: String,
    status: String,
    documentPath: String,
    start: Int,
    end: Int,
    digest: String,
    nodes: [FoundationSpecAuditVerifier.MarkdownNode]
  ) -> String {
    let sourcePath = "tessera-packages/tarwin/docs/spec-audit.md"
    var lines: [String] = []
    lines.append("import DocKit")
    lines.append("")
    lines.append("/// Specification audit for §\(number), \(titlePart). Status: \(status).")
    lines.append("///")
    lines.append("/// Converted at full fidelity from `\(sourcePath)` lines \(start)–\(end).")
    lines.append("/// The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end.")
    lines.append("@DocPage(title: \"§\(number) \(titlePart) — \(status)\", path: \"\(documentPath)\")")
    lines.append("enum \(typeName) {")
    lines.append("    static let content: [DocNode] = DocContentBuilder.build {")
    lines.append("        DocText(\"Status: \(status)\")")
    lines.append("            .docAttribute(\"audit-status\", \"\(status.lowercased())\")")
    lines.append("")
    lines.append("        DocText(#\"\"\"")
    lines.append("        \(fidelityNote(sourcePath: sourcePath, start: start, end: end))")
    lines.append("        \"\"\"#)")
    lines.append("            .docAttribute(\"audit-source-path\", \"\(sourcePath)\")")
    lines.append("            .docAttribute(\"audit-source-lines\", \"\(start)-\(end)\")")
    lines.append("            .docAttribute(\"audit-source-sha256\", \"\(digest)\")")
    lines.append("")
    lines.append("        DocText(\"Requirement and evidence ledger\").docHeading(1).tocID(\"requirement-and-evidence-ledger\")")

    for (index, node) in nodes.enumerated() {
      let rawDelimiter = String(repeating: "#", count: rawStringDelimiterWidth(lines: node.lines))
      lines.append("")
      lines.append("        DocMarkdown(\(rawDelimiter)\"\"\"")
      for line in node.lines {
        lines.append("        \(line)")
      }
      lines.append("        \"\"\"\(rawDelimiter))")
      if let level = node.level {
        lines.append("            .docListItem(level: \(level + 1))")
        lines.append("            .docAttribute(\"audit-list-level\", \"\(level)\")")
      } else if let continuationLevel = node.continuationLevel {
        lines.append("            .docAttribute(\"audit-continuation-level\", \"\(continuationLevel)\")")
      }
      lines.append("            .docAttribute(\"audit-node-index\", \"\(index + 1)\")")
      lines.append("            .docAttribute(\"audit-node-source-lines\", \"\(node.sourceStart)-\(node.sourceEnd)\")")
    }

    lines.append("    }")
    lines.append("}")
    return lines.joined(separator: "\n") + "\n"
  }

  func fidelityNote(sourcePath: String, start: Int, end: Int) -> String {
    "This page preserves every requirement audit, mechanism, partial-mechanism and gap assessment, evidence citation and unresolved gap from the markdown ledger. The original audit-entry order, hard-wrapped evidence lines and list nesting are preserved. Ledger prose is carried in DocKit markdown nodes, so inline code spans, emphasis and links remain exact markdown rather than being flattened or stripped. Markdown list markers are represented as typed DocKit list levels rather than substitute visible glyphs. A parent bullet continuation that resumes after nested rows is a separate unlisted node whose zero-based parent level is carried in `audit-continuation-level` metadata; its minimum continuation indentation is structural and removed, while every other continuation indentation remains exact. Every payload node carries one-based `audit-node-index` and exact `audit-node-source-lines` provenance metadata. Source span: `\(sourcePath)` lines \(start)–\(end). The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end; this conversion does not delete or rewrite it."
  }

  /// Run the generation command and return a process-style exit code.
  public func run(arguments: [String]) -> Int {
    if arguments.dropFirst().contains("--help") || arguments.dropFirst().contains("-h") {
      printUsage()
      return 0
    }

    var mode: Mode?
    var verifierArguments: [String] = arguments.first.map { [$0] } ?? []
    var modeError: String?
    for argument in arguments.dropFirst() {
      if argument == "--check" || argument == "--write" {
        let wanted: Mode = argument == "--check" ? .check : .write
        if mode != nil {
          modeError = "pass exactly one of --check or --write"
        } else {
          mode = wanted
        }
      } else {
        verifierArguments.append(argument)
      }
    }

    guard modeError == nil else {
      FileHandle.standardError.write(Data("error: \(modeError ?? "invalid mode")\n".utf8))
      printUsage()
      return 2
    }
    guard let mode else {
      FileHandle.standardError.write(Data("error: pass exactly one of --check or --write\n".utf8))
      printUsage()
      return 2
    }

    let verifier = FoundationSpecAuditVerifier()
    let parsed = verifier.parseArguments(verifierArguments)
    guard let repository = parsed.repository else {
      if let error = parsed.error {
        FileHandle.standardError.write(Data("error: \(error)\n".utf8))
      }
      printUsage()
      return parsed.error == nil ? 0 : 2
    }

    let result = generate(repository: repository)
    if !result.errors.isEmpty {
      for error in result.errors {
        print("FAIL [generation] \(error)")
      }
      print("\n\(result.errors.count) generation error(s)")
      return 1
    }
    guard result.files.count == FoundationSpecAuditVerifier.sectionFiles.count else {
      print("FAIL [generation] generated \(result.files.count) pages != \(FoundationSpecAuditVerifier.sectionFiles.count) section pages")
      return 1
    }

    let shardDirectory = (repository as NSString).appendingPathComponent("tessera-packages/tarwin/documentation/spec-audit/foundation")
    switch mode {
    case .check:
      var stale: [String] = []
      for file in result.files {
        let path = (shardDirectory as NSString).appendingPathComponent(file.name)
        guard let existing = try? String(contentsOfFile: path, encoding: .utf8) else {
          stale.append("\(file.name) (missing or unreadable)")
          continue
        }
        if existing != file.content {
          stale.append(file.name)
        }
      }
      if stale.isEmpty {
        print("all \(result.files.count) generated section pages are current")
        return 0
      }
      for name in stale {
        print("STALE \(name)")
      }
      print("\n\(stale.count) section page(s) differ from the markdown ledger")
      return 1

    case .write:
      var written = 0
      for file in result.files {
        let path = (shardDirectory as NSString).appendingPathComponent(file.name)
        do {
          try file.content.write(toFile: path, atomically: true, encoding: .utf8)
          written += 1
        } catch {
          FileHandle.standardError.write(Data("error: could not write \(path): \(error.localizedDescription)\n".utf8))
          return 2
        }
      }
      print("generated \(written) section pages from the markdown ledger")
      return 0
    }
  }

  func printUsage() {
    print("usage: generate-foundation-spec-audit (--check | --write) [--repo <repository-root>]")
    print("Regenerates the mechanical §1–§18 specification-audit section pages.")
  }
}
