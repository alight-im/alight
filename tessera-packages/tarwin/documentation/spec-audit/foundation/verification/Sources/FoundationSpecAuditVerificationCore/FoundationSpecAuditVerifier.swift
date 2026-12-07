import Foundation

/// Fidelity checker core for the foundation specification-audit conversion.
///
/// This is the reference implementation of the ledger check, node-boundary
/// check, list-structure scan, node-provenance scan, provenance and
/// source-digest scan, shard-index scan, list-level metadata census,
/// node-provenance census, typed-list census and flat-node census documented
/// in `FoundationSpecAuditConversionVerification.swift`. It preserves
/// the exact transformation contract of the original conversion checker while
/// following the repository rule that tools are Swift packages.
public struct FoundationSpecAuditVerifier {
  /// Create a verifier with no accumulated failures.
  public init() {}

  static let sectionFiles: [Int: String] = [
    1: "SpecAudit01StatusScopeAndRules.swift",
    2: "SpecAudit02Terminology.swift",
    3: "SpecAudit03GoalsNonGoalsAndRelatedWork.swift",
    4: "SpecAudit04Architecture.swift",
    5: "SpecAudit05HardwareRequirements.swift",
    6: "SpecAudit06Boot.swift",
    7: "SpecAudit07ImagesAndTheLoader.swift",
    8: "SpecAudit08TheSwiftKernelProfile.swift",
    9: "SpecAudit09ObjectsHandlesAndRights.swift",
    10: "SpecAudit10SystemCalls.swift",
    11: "SpecAudit11ProcessesJobsAndThreads.swift",
    12: "SpecAudit12Scheduling.swift",
    13: "SpecAudit13VirtualMemory.swift",
    14: "SpecAudit14KernelMemoryAllocation.swift",
    15: "SpecAudit15Synchronization.swift",
    16: "SpecAudit16InterProcessCommunication.swift",
    17: "SpecAudit17TimeAndTimers.swift",
    18: "SpecAudit18InterruptsExceptionsAndTraps.swift",
  ]

  static let bulletLevels: Set<Int> = [0, 1, 2]

  struct Failure {
    var check: String
    var message: String
  }

  struct MarkdownNode {
    /// Zero-based bullet level for a bullet node, nil for a parent
    /// continuation node or an unbulleted informative body, and -1 for
    /// structurally impossible rows.
    var level: Int?
    /// Zero-based parent level resumed by an unlisted continuation node.
    var continuationLevel: Int?
    var lines: [String]
    var bullet: Int?
    /// One-based inclusive source lines bounding the node's nonblank content.
    var sourceStart: Int
    var sourceEnd: Int
  }

  struct PayloadNode {
    var level: Int?
    var typedListLevel: Int?
    var continuationLevel: Int?
    var nodeIndex: Int?
    var sourceStart: Int?
    var sourceEnd: Int?
    var lines: [String]
  }

  struct ExtractedPayloadNode {
    var text: String?
    var typedListLevel: Int?
    var attributes: [String: String]
    var wireError: String?
  }

  struct SectionCheckResult {
    var markdownNodes: [MarkdownNode]
    var title: String?
    var docPath: String?
    var status: String?
  }

  struct OpenBullet {
    var id: Int
    var level: Int
    var continuationIndent: Int
  }

  var failures: [Failure] = []

  mutating func fail(_ check: String, _ message: String) {
    failures.append(Failure(check: check, message: message))
  }

  func continuationIndent(_ level: Int) -> Int {
    level * 2 + 2
  }

  /// Derive the canonical lowercase DocKit path for a section title. ASCII
  /// alphanumerics are retained and every other character is a collapsed word
  /// separator, matching the shard's audited route names.
  func canonicalDocPath(sectionNumber: Int, titlePart: String) -> String {
    // §1's route is the stable concise route published by the first conversion;
    // retaining it avoids breaking the central catalogue while still making
    // the exception explicit and machine-checked.
    if sectionNumber == 1 {
      return "tarwin/spec-audit/foundation/01-status-scope-and-rules"
    }
    var slug = ""
    var separatorPending = false
    for scalar in titlePart.lowercased().unicodeScalars {
      if isASCIIAlphanumericScalar(scalar) {
        if separatorPending, !slug.isEmpty {
          slug.append("-")
        }
        separatorPending = false
        slug.append(Character(scalar))
      } else {
        separatorPending = true
      }
    }
    return "tarwin/spec-audit/foundation/\(zeroPaddedSectionNumber(sectionNumber))-\(slug)"
  }


  func zeroPaddedSectionNumber(_ sectionNumber: Int) -> String {
    sectionNumber < 10 ? "0\(sectionNumber)" : "\(sectionNumber)"
  }

  func isASCIIAlphanumericScalar(_ scalar: UnicodeScalar) -> Bool {
    (scalar.value >= 48 && scalar.value <= 57)
      || (scalar.value >= 97 && scalar.value <= 122)
  }

  /// Extract the shard index's machine-readable status-to-section census.
  mutating func extractStatusSectionCensus(_ text: String) -> [String: [Int]] {
    var census: [String: [Int]] = [:]
    let matches = allMatches(
      pattern: ##"docAttribute\("audit-([a-z]+)-sections", "([0-9,]*)"\)"##,
      in: text
    )
    for match in matches {
      let status = capture(match, 1, in: text)
      let list = capture(match, 2, in: text)
      if census[status] != nil {
        fail("shard-index", "duplicate audit-\(status)-sections census attribute")
        continue
      }
      var sections: [Int] = []
      var malformed = false
      for part in list.split(separator: ",", omittingEmptySubsequences: false) {
        guard let section = Int(part) else {
          malformed = true
          break
        }
        sections.append(section)
      }
      if malformed || sections.isEmpty {
        fail("shard-index", "malformed audit-\(status)-sections census \(debug(list))")
        continue
      }
      census[status] = sections
    }
    return census
  }

  func statusSectionCensus(
    pageMetadata: [Int: (title: String?, docPath: String?, status: String?)]
  ) -> [String: [Int]] {
    var census: [String: [Int]] = [:]
    for (number, metadata) in pageMetadata.sorted(by: { $0.key < $1.key }) {
      guard let status = metadata.status else { continue }
      census[status.lowercased(), default: []].append(number)
    }
    return census
  }

  /// Render the visible shard-index status summary implied by a census. The
  /// verifier compares this whole sentence so the prose cannot drift from the
  /// machine-readable metadata while both remain easy to audit.
  func expectedStatusSummary(_ census: [String: [Int]]) -> String? {
    guard let informative = census["informative"],
          let mechanism = census["mechanism"],
          let partial = census["partial"] else { return nil }
    return "In this conversion the foundation ledger has "
      + "\(englishNumber(informative.count)) Informative \(sectionNoun(informative.count)) (\(sectionList(informative))), "
      + "\(englishNumber(mechanism.count)) Mechanism \(sectionNoun(mechanism.count)) (\(sectionList(mechanism))) and "
      + "\(englishNumber(partial.count)) Partial \(sectionNoun(partial.count)) (\(sectionList(partial)))."
  }

  func englishNumber(_ value: Int) -> String {
    let words = [
      "zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine",
      "ten", "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen",
      "eighteen",
    ]
    guard value >= 0, value < words.count else { return String(value) }
    return words[value]
  }

  func sectionNoun(_ count: Int) -> String {
    count == 1 ? "section" : "sections"
  }

  func sectionList(_ sections: [Int]) -> String {
    let names = sections.map { "§\($0)" }
    switch names.count {
    case 0:
      return ""
    case 1:
      return names[0]
    case 2:
      return "\(names[0]) and \(names[1])"
    default:
      return names.dropLast().joined(separator: ", ") + " and " + (names.last ?? "")
    }
  }

  mutating func stripContinuation(_ line: String, level: Int) -> String {
    let indent = continuationIndent(level)
    let prefix = String(repeating: " ", count: indent)
    guard line.hasPrefix(prefix) else {
      fail("node-boundary", "continuation line under-indented for parent level \(level): \(debug(line))")
      return line
    }
    return String(line.dropFirst(indent))
  }

  /// Transform markdown section body lines into payload nodes.
  ///
  /// Markdown list indentation and the dash marker are structural data.
  /// Continuation lines of uninterrupted bullets remain exact. A parent bullet
  /// that resumes after nested rows starts an unlisted continuation node whose
  /// minimum indentation is structural metadata. Blank rows are layout and are
  /// dropped only after node boundaries have been determined.
  mutating func transformBody(_ bodyLines: [String], firstSourceLine: Int) -> [MarkdownNode] {
    var nodes: [MarkdownNode] = []
    var current: MarkdownNode?
    var stack: [OpenBullet] = []
    var nextBulletID = 0

    func flush() {
      if var node = current {
        while let last = node.lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty {
          node.lines.removeLast()
        }
        if !node.lines.isEmpty {
          nodes.append(node)
        }
      }
      current = nil
    }

    func startNode(level: Int?, continuationLevel: Int?, lines: [String], bullet: Int?, sourceLine: Int) {
      flush()
      current = MarkdownNode(
        level: level,
        continuationLevel: continuationLevel,
        lines: lines,
        bullet: bullet,
        sourceStart: sourceLine,
        sourceEnd: sourceLine
      )
    }

    for (lineOffset, line) in bodyLines.enumerated() {
      let sourceLine = firstSourceLine + lineOffset
      if line.trimmingCharacters(in: .whitespaces).isEmpty {
        if current != nil {
          current?.lines.append("")
        }
        continue
      }

      if let bulletMatch = parseDashBullet(line) {
        let indent = bulletMatch.indent
        let level = indent / 2
        if indent % 2 != 0 || !Self.bulletLevels.contains(level) {
          fail("node-boundary", "unsupported foundation ledger bullet nesting: \(debug(line))")
          startNode(level: -1, continuationLevel: nil, lines: [line], bullet: nil, sourceLine: sourceLine)
          continue
        }
        while let last = stack.last, last.level >= level {
          stack.removeLast()
        }
        let bullet = OpenBullet(
          id: nextBulletID,
          level: level,
          continuationIndent: indent + 2
        )
        nextBulletID += 1
        stack.append(bullet)
        startNode(level: level, continuationLevel: nil, lines: [bulletMatch.text], bullet: bullet.id, sourceLine: sourceLine)
        continue
      }

      let indent = leadingSpaceCount(line)
      var targetIndex: Int?
      for index in stride(from: stack.count - 1, through: 0, by: -1) where !stack.isEmpty {
        if stack[index].continuationIndent <= indent {
          targetIndex = index
          break
        }
      }

      guard let targetIndex else {
        // Foundation has two deliberately unbulleted informative bodies. They
        // are single payload nodes with neither list nor continuation metadata;
        // any later unbulleted row is likewise source content rather than an
        // implied bullet. A dash row with malformed indentation remains a
        // failure through the explicit check above.
        if let existing = current, existing.level == nil, existing.continuationLevel == nil, existing.bullet == nil {
          current?.lines.append(line)
          current?.sourceEnd = sourceLine
        } else {
          startNode(level: nil, continuationLevel: nil, lines: [line], bullet: nil, sourceLine: sourceLine)
        }
        continue
      }

      let target = stack[targetIndex]
      if targetIndex + 1 < stack.count {
        stack.removeSubrange((targetIndex + 1)..<stack.count)
      }
      if let existing = current, existing.bullet == target.id {
        if existing.level == nil {
          current?.lines.append(stripContinuation(line, level: target.level))
        } else {
          current?.lines.append(line)
        }
        current?.sourceEnd = sourceLine
      } else {
        startNode(
          level: nil,
          continuationLevel: target.level,
          lines: [stripContinuation(line, level: target.level)],
          bullet: target.id,
          sourceLine: sourceLine
        )
      }
    }

    flush()

    return nodes.compactMap { node in
      let transformed = node.lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
      guard !transformed.isEmpty else { return nil }
      return MarkdownNode(
        level: node.level,
        continuationLevel: node.continuationLevel,
        lines: transformed,
        bullet: node.bullet,
        sourceStart: node.sourceStart,
        sourceEnd: node.sourceEnd
      )
    }
  }

  func parseDashBullet(_ line: String) -> (indent: Int, text: String)? {
    var index = line.startIndex
    var indent = 0
    while index < line.endIndex && line[index] == " " {
      indent += 1
      index = line.index(after: index)
    }
    guard index < line.endIndex, line[index] == "-" else { return nil }
    let dashEnd = line.index(after: index)
    guard dashEnd < line.endIndex, line[dashEnd] == " " else { return nil }
    let textStart = line.index(after: dashEnd)
    return (indent, String(line[textStart...]))
  }

  func leadingSpaceCount(_ line: String) -> Int {
    var count = 0
    for character in line {
      guard character == " " else { break }
      count += 1
    }
    return count
  }

  func readLines(_ path: String) throws -> [String] {
    try String(contentsOfFile: path, encoding: .utf8).components(separatedBy: "\n")
  }

  func sourceSpanDigest(markdownLines: [String], start: Int, end: Int) -> String {
    let canonical = markdownLines[(start - 1)..<end].map { "\($0)\n" }.joined()
    return SHA256.hexDigest(bytes: Array(canonical.utf8))
  }

  /// Map section number to one-based inclusive source spans. A span starts at
  /// its `### §N` heading and ends at the final nonblank row before the next
  /// section heading.
  func sectionSpans(_ markdownLines: [String]) -> [Int: (start: Int, end: Int)] {
    var heads: [(number: Int, lineIndex: Int)] = []
    for (index, line) in markdownLines.enumerated() {
      if let match = firstMatch(pattern: ##"^### §([0-9]+) "##, in: line),
         let number = Int(capture(match, 1, in: line)) {
        heads.append((number, index))
      }
    }

    var spans: [Int: (start: Int, end: Int)] = [:]
    for (headIndex, head) in heads.enumerated() {
      let end = headIndex + 1 < heads.count ? heads[headIndex + 1].lineIndex : markdownLines.count
      var last = end - 1
      while last > head.lineIndex && markdownLines[last].trimmingCharacters(in: .whitespaces).isEmpty {
        last -= 1
      }
      spans[head.number] = (head.lineIndex + 1, last + 1)
    }
    return spans
  }

  /// Extract every `DocMarkdown` payload block and its structural and provenance metadata.
  ///
  /// The raw-string delimiter width is part of Swift transport rather than
  /// ledger payload. Capture and require the same width on both sides so the
  /// verifier accepts the narrowest-width delimiters emitted for evidence that
  /// itself contains terminator-shaped or escape-shaped hash runs.
  func extractSwiftBlocks(_ text: String) -> [PayloadNode] {
    let pattern = ##"DocMarkdown\((#+)"""\n(.*?)\n[ \t]*"""\1\)((?:\n[ \t]*\.(?:docListItem\([^\n)]*\)|docAttribute\("[^"]+", "[^"]+"\)))*)"##
    var blocks: [PayloadNode] = []
    for match in allMatches(pattern: pattern, in: text, options: [.dotMatchesLineSeparators]) {
      let content = capture(match, 2, in: text)
      let modifiers = capture(match, 3, in: text)
      let lines = content.components(separatedBy: "\n").map { line in
        line.hasPrefix("        ") ? String(line.dropFirst(8)) : line
      }

      var level: Int?
      if let levelMatch = firstMatch(pattern: ##"docAttribute\("audit-list-level", "([0-9]+)"\)"##, in: modifiers) {
        level = Int(capture(levelMatch, 1, in: modifiers))
      }
      var typedLevel: Int?
      if let typedMatch = firstMatch(pattern: ##"docListItem\(level: ([0-9]+)\)"##, in: modifiers) {
        typedLevel = Int(capture(typedMatch, 1, in: modifiers))
      }
      var continuationLevel: Int?
      if let continuationMatch = firstMatch(pattern: ##"docAttribute\("audit-continuation-level", "([0-9]+)"\)"##, in: modifiers) {
        continuationLevel = Int(capture(continuationMatch, 1, in: modifiers))
      }
      var nodeIndex: Int?
      if let nodeIndexMatch = firstMatch(pattern: ##"docAttribute\("audit-node-index", "([0-9]+)"\)"##, in: modifiers) {
        nodeIndex = Int(capture(nodeIndexMatch, 1, in: modifiers))
      }
      var sourceStart: Int?
      var sourceEnd: Int?
      if let sourceLinesMatch = firstMatch(pattern: ##"docAttribute\("audit-node-source-lines", "([0-9]+)-([0-9]+)"\)"##, in: modifiers) {
        sourceStart = Int(capture(sourceLinesMatch, 1, in: modifiers))
        sourceEnd = Int(capture(sourceLinesMatch, 2, in: modifiers))
      }

      blocks.append(PayloadNode(
        level: level,
        typedListLevel: typedLevel,
        continuationLevel: continuationLevel,
        nodeIndex: nodeIndex,
        sourceStart: sourceStart,
        sourceEnd: sourceEnd,
        lines: lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
      ))
    }
    return blocks
  }

  mutating func checkSection(
    _ number: Int,
    markdownLines: [String],
    span: (start: Int, end: Int),
    shardDirectory: String
  ) -> SectionCheckResult? {
    guard let fileName = Self.sectionFiles[number] else { return nil }
    let path = (shardDirectory as NSString).appendingPathComponent(fileName)
    guard FileManager.default.fileExists(atPath: path) else {
      fail("presence", "§\(number): missing \(fileName)")
      return nil
    }
    guard let text = try? String(contentsOfFile: path, encoding: .utf8) else {
      fail("presence", "§\(number): could not read \(fileName)")
      return nil
    }

    let (start, end) = span
    let body = Array(markdownLines[start..<end])
    let markdownNodes = transformBody(body, firstSourceLine: start + 1)
    let payload = extractSwiftBlocks(text)

    // Ledger check, node-boundary check and typed-list check.
    if payload.count != markdownNodes.count {
      fail("ledger", "§\(number): payload node count \(payload.count) != markdown node count \(markdownNodes.count)")
    } else {
      for index in 0..<markdownNodes.count {
        let markdownNode = markdownNodes[index]
        let swiftNode = payload[index]
        if markdownNode.level != swiftNode.level {
          fail(
            "node-boundary",
            "§\(number) node \(index): markdown list level \(optionalDescription(markdownNode.level)) != swift audit list level \(optionalDescription(swiftNode.level))"
          )
        }
        if markdownNode.continuationLevel != swiftNode.continuationLevel {
          fail(
            "node-boundary",
            "§\(number) node \(index): markdown continuation level \(optionalDescription(markdownNode.continuationLevel)) != swift continuation level \(optionalDescription(swiftNode.continuationLevel))"
          )
        }
        let wantedNodeIndex = index + 1
        if swiftNode.nodeIndex != wantedNodeIndex {
          fail(
            "node-provenance",
            "§\(number) node \(index): audit-node-index \(optionalDescription(swiftNode.nodeIndex)) != expected \(wantedNodeIndex)"
          )
        }
        if swiftNode.sourceStart != markdownNode.sourceStart || swiftNode.sourceEnd != markdownNode.sourceEnd {
          fail(
            "node-provenance",
            "§\(number) node \(index): audit-node-source-lines \(optionalDescription(swiftNode.sourceStart))-\(optionalDescription(swiftNode.sourceEnd)) != expected \(markdownNode.sourceStart)-\(markdownNode.sourceEnd)"
          )
        }
        let wantedTypedLevel = markdownNode.level.map { $0 + 1 }
        if swiftNode.typedListLevel != wantedTypedLevel {
          fail(
            "list-structure",
            "§\(number) node \(index): DocKit list level \(optionalDescription(swiftNode.typedListLevel)) != expected \(optionalDescription(wantedTypedLevel))"
          )
        }
        if markdownNode.lines != swiftNode.lines {
          let count = max(markdownNode.lines.count, swiftNode.lines.count)
          for lineIndex in 0..<count {
            let expected = lineIndex < markdownNode.lines.count ? markdownNode.lines[lineIndex] : "<missing>"
            let actual = lineIndex < swiftNode.lines.count ? swiftNode.lines[lineIndex] : "<missing>"
            if expected != actual {
              fail(
                "ledger",
                "§\(number) node \(index) line \(lineIndex):\n  markdown: \(debug(expected))\n  payload : \(debug(actual))"
              )
              break
            }
          }
        }
      }
    }

    // List-structure scan: no payload may carry visible substitution glyphs
    // as list markers. Continuation nodes are unlisted by construction; the
    // typed-level comparison above rejects list metadata on them.
    for (index, node) in payload.enumerated() {
      if let first = node.lines.first,
         firstMatch(pattern: ##"^\s*[•◦▪] "##, in: first) != nil {
        fail("list-structure", "§\(number) node \(index): visible substitute bullet residue: \(debug(first))")
      }
      if let level = node.level, !Self.bulletLevels.contains(level) {
        fail("list-structure", "§\(number) node \(index): unsupported audit-list-level \(level)")
      }
      if node.level == nil && node.continuationLevel == nil && index < markdownNodes.count
        && (markdownNodes[index].level != nil || markdownNodes[index].continuationLevel != nil) {
        fail("list-structure", "§\(number) node \(index): continuation node lacks audit-continuation-level metadata")
      }
      if node.level != nil && node.continuationLevel != nil {
        fail("list-structure", "§\(number) node \(index): bullet node unexpectedly carries continuation metadata")
      }
    }

    // Provenance scan: visible and metadata source paths and spans, source
    // digest, canonical page path, page title, status node and documentation
    // comment.
    let sourcePath = "tessera-packages/tarwin/docs/spec-audit.md"
    let visibleSpan = "\(start)–\(end)"
    if !text.contains("Source span: `\(sourcePath)` lines \(visibleSpan)") {
      fail("provenance", "§\(number): visible source path and span \(sourcePath) lines \(visibleSpan) missing")
    }
    if text.occurrences(of: "\"audit-source-path\", \"\(sourcePath)\"") != 1 {
      fail("provenance", "§\(number): audit-source-path metadata \(sourcePath) count != 1")
    }
    if text.occurrences(of: "\"audit-source-lines\", \"\(start)-\(end)\"") != 1 {
      fail("provenance", "§\(number): audit-source-lines metadata \(start)-\(end) count != 1")
    }

    let digest = sourceSpanDigest(markdownLines: markdownLines, start: start, end: end)
    let digestMatches = allMatches(
      pattern: ##"docAttribute\("audit-source-sha256", "([0-9a-f]{64})"\)"##,
      in: text
    ).map { capture($0, 1, in: text) }
    if digestMatches != [digest] {
      let found = digestMatches.first ?? "<missing>"
      fail(
        "source-digest",
        "§\(number): audit-source-sha256 metadata \(found) != recomputed \(digest) (\(digestMatches.count) digest attributes)"
      )
    }

    let heading = markdownLines[start - 1]
    guard let headingMatch = firstMatch(pattern: ##"^### §[0-9]+ (.*) — ([A-Za-z]+)$"##, in: heading) else {
      fail("provenance", "§\(number): unparseable markdown heading \(debug(heading))")
      return SectionCheckResult(markdownNodes: markdownNodes, title: nil, docPath: nil, status: nil)
    }
    let titlePart = capture(headingMatch, 1, in: heading)
    let status = capture(headingMatch, 2, in: heading)
    let wantedTitle = "§\(number) \(titlePart) — \(status)"
    let wantedDocPath = canonicalDocPath(sectionNumber: number, titlePart: titlePart)
    let pageMatch = firstMatch(pattern: ##"@DocPage\(title: "([^"]+)", path: "([^"]+)"\)"##, in: text)
    if pageMatch == nil {
      fail("provenance", "§\(number): no @DocPage attribute found")
    } else if let pageMatch {
      let actualTitle = capture(pageMatch, 1, in: text)
      if actualTitle != wantedTitle {
        fail("provenance", "§\(number): page title \(debug(actualTitle)) != \(debug(wantedTitle))")
      }
      let actualDocPath = capture(pageMatch, 2, in: text)
      if actualDocPath != wantedDocPath {
        fail("provenance", "§\(number): DocKit path \(debug(actualDocPath)) != canonical \(debug(wantedDocPath))")
      }
    }

    let statusMatch = firstMatch(
      pattern: ##"DocText\("Status: ([A-Za-z]+)"\)\s*\n\s*\.docAttribute\("audit-status", "([A-Za-z]+)"\)"##,
      in: text
    )
    if statusMatch == nil {
      fail("provenance", "§\(number): leading status node missing")
    } else if let statusMatch {
      let visible = capture(statusMatch, 1, in: text)
      let attribute = capture(statusMatch, 2, in: text)
      if visible.lowercased() != status.lowercased() || attribute != status.lowercased() {
        fail(
          "provenance",
          "§\(number): status node \(debug(visible))/\(debug(attribute)) != heading status \(debug(status))"
        )
      }
    }

    let sourceLines = text.components(separatedBy: "\n")
    if sourceLines.count < 4 || !sourceLines[2].contains("Status: \(status).") {
      fail("provenance", "§\(number): documentation comment status mismatch")
    }

    return SectionCheckResult(
      markdownNodes: markdownNodes,
      title: pageMatch.map { capture($0, 1, in: text) },
      docPath: pageMatch.map { capture($0, 2, in: text) },
      status: status
    )
  }

  /// Count top-level expressions in the flat `DocContentBuilder.build` block.
  /// Multiline strings of any raw delimiter width, ordinary strings, comments
  /// and nested brackets are skipped so payload punctuation never affects the
  /// count. Chainable modifiers do not start a new item.
  func countFlatBuilderItems(_ source: String) -> Int {
    let bytes = Array(source.utf8)
    guard let buildRange = source.range(of: "DocContentBuilder.build") else { return 0 }
    var searchIndex = buildRange.upperBound
    while searchIndex < source.endIndex {
      let character = source[searchIndex]
      if character == "{" { break }
      if !character.isWhitespace { return 0 }
      searchIndex = source.index(after: searchIndex)
    }
    guard searchIndex < source.endIndex, source[searchIndex] == "{" else { return 0 }
    var byteIndex = source.utf8.distance(from: source.startIndex, to: searchIndex) + 1
    let count = bytes.count
    var depth = 1
    var items = 0
    var expectingItem = true

    func hasLiteral(_ literal: String, at index: Int) -> Bool {
      let literalBytes = Array(literal.utf8)
      guard index + literalBytes.count <= bytes.count else { return false }
      for offset in literalBytes.indices where bytes[index + offset] != literalBytes[offset] {
        return false
      }
      return true
    }

    func findLiteral(_ literal: String, from index: Int) -> Int? {
      let literalBytes = Array(literal.utf8)
      guard !literalBytes.isEmpty, index < bytes.count else { return nil }
      var position = index
      while position + literalBytes.count <= bytes.count {
        var matches = true
        for offset in literalBytes.indices where bytes[position + offset] != literalBytes[offset] {
          matches = false
          break
        }
        if matches {
          return position
        }
        position += 1
      }
      return nil
    }

    func findRawMultilineEnd(from index: Int, delimiterWidth: Int) -> Int? {
      var position = index
      while position + 3 + delimiterWidth <= count {
        if bytes[position] == UInt8(ascii: "\""),
           bytes[position + 1] == UInt8(ascii: "\""),
           bytes[position + 2] == UInt8(ascii: "\"") {
          var closes = true
          for offset in 0..<delimiterWidth {
            if bytes[position + 3 + offset] != UInt8(ascii: "#") {
              closes = false
              break
            }
          }
          if closes {
            return position + 3 + delimiterWidth
          }
        }
        position += 1
      }
      return nil
    }

    while byteIndex < count && depth >= 1 {
      if byteIndex < count, bytes[byteIndex] == UInt8(ascii: "#") {
        var delimiterWidth = 0
        while byteIndex + delimiterWidth < count,
              bytes[byteIndex + delimiterWidth] == UInt8(ascii: "#") {
          delimiterWidth += 1
        }
        let quoteIndex = byteIndex + delimiterWidth
        if hasLiteral("\"\"\"", at: quoteIndex) {
          if let end = findRawMultilineEnd(from: quoteIndex + 3, delimiterWidth: delimiterWidth) {
            byteIndex = end
          } else {
            byteIndex = count
          }
          continue
        }
      }
      if hasLiteral("\"\"\"", at: byteIndex) {
        if let end = findLiteral("\"\"\"", from: byteIndex + 3) {
          byteIndex = end + 3
        } else {
          byteIndex = count
        }
        continue
      }

      let byte = bytes[byteIndex]
      if byte == UInt8(ascii: "/"), byteIndex + 1 < count, bytes[byteIndex + 1] == UInt8(ascii: "/") {
        if let end = findLiteral("\n", from: byteIndex) {
          byteIndex = end + 1
        } else {
          byteIndex = count
        }
        continue
      }
      if byte == UInt8(ascii: "#"), hasLiteral("#\"", at: byteIndex) {
        var position = byteIndex + 2
        while position < count {
          if bytes[position] == UInt8(ascii: "\""), position + 1 < count, bytes[position + 1] == UInt8(ascii: "#") {
            break
          }
          position += 1
        }
        byteIndex = position + 2
        continue
      }
      if byte == UInt8(ascii: "\"") {
        var position = byteIndex + 1
        while position < count {
          if bytes[position] == UInt8(ascii: "\\") {
            position += 2
            continue
          }
          if bytes[position] == UInt8(ascii: "\"") {
            break
          }
          position += 1
        }
        byteIndex = position + 1
        continue
      }
      if byte == UInt8(ascii: "{") || byte == UInt8(ascii: "(") || byte == UInt8(ascii: "[") {
        depth += 1
        expectingItem = false
        byteIndex += 1
        continue
      }
      if byte == UInt8(ascii: "}") || byte == UInt8(ascii: ")") || byte == UInt8(ascii: "]") {
        depth -= 1
        byteIndex += 1
        continue
      }
      if depth != 1 {
        byteIndex += 1
        continue
      }
      if byte == UInt8(ascii: "\n") {
        expectingItem = true
      } else if byte == UInt8(ascii: ".") {
        expectingItem = false
      } else if isASCIILetter(byte) || byte == UInt8(ascii: "_") {
        if expectingItem {
          items += 1
          expectingItem = false
        }
        var position = byteIndex
        while position < count && (isASCIIAlphanumeric(bytes[position]) || bytes[position] == UInt8(ascii: "_")) {
          position += 1
        }
        byteIndex = position
        continue
      }
      byteIndex += 1
    }
    return items
  }

  /// Check a strict `dockit` documentation bundle end to end. The source
  /// scans above prove what the page files carry; this scan proves that the
  /// extraction wire form preserves the same payload text, provenance and
  /// list structure rather than merely producing the expected node count.
  /// The bundle is read as JSON only because that is `dockit`'s existing
  /// artifact wire contract; this verifier does not introduce a new JSON
  /// format.
  @discardableResult
  mutating func checkExtractedBundle(
    bundlePath: String,
    markdownLines: [String],
    spans: [Int: (start: Int, end: Int)],
    expectedFlatPages: Int? = nil,
    expectedFlatNodes: Int? = nil
  ) -> Int {
    let data: Data
    do {
      data = try Data(contentsOf: URL(fileURLWithPath: bundlePath))
    } catch {
      fail("extracted-bundle", "could not read \(bundlePath): \(error.localizedDescription)")
      return 0
    }

    let object: Any
    do {
      object = try JSONSerialization.jsonObject(with: data)
    } catch {
      fail("extracted-bundle", "could not parse \(bundlePath) as the dockit JSON artifact: \(error.localizedDescription)")
      return 0
    }
    guard let bundle = object as? [String: Any], let units = bundle["units"] as? [Any] else {
      fail("extracted-bundle", "\(bundlePath) lacks a documentation-units array")
      return 0
    }
    guard let diagnostics = bundle["diagnostics"] as? [Any] else {
      fail("extracted-bundle", "\(bundlePath) lacks a diagnostics array")
      return 0
    }
    if !diagnostics.isEmpty {
      fail("extracted-bundle", "\(bundlePath) carries \(diagnostics.count) extraction diagnostic(s)")
    }

    var extractedPageCount = 0
    var extractedFlatNodeCount = 0
    for case let unit as [String: Any] in units {
      guard unit["kind"] as? String == "page",
            let path = jsonStrings(unit["path"]),
            Array(path.prefix(3)) == ["tarwin", "spec-audit", "foundation"] else { continue }
      extractedPageCount += 1
      if let nodes = unit["nodes"] as? [Any] {
        extractedFlatNodeCount += nodes.count
      } else {
        fail("extracted-bundle", "extracted page \(path.joined(separator: "/")) lacks a nodes array")
      }
    }
    if let expectedFlatPages, extractedPageCount != expectedFlatPages {
      fail("extracted-bundle", "extracted foundation page count \(extractedPageCount) != structural census \(expectedFlatPages)")
    }
    if let expectedFlatNodes, extractedFlatNodeCount != expectedFlatNodes {
      fail("extracted-bundle", "extracted foundation flat-node count \(extractedFlatNodeCount) != structural census \(expectedFlatNodes)")
    }

    var totalNodes = 0
    for number in Self.sectionFiles.keys.sorted() {
      guard let span = spans[number] else { continue }
      let (start, end) = span
      let heading = markdownLines[start - 1]
      guard let headingMatch = firstMatch(pattern: ##"^### §[0-9]+ (.*) — ([A-Za-z]+)$"##, in: heading) else {
        fail("extracted-bundle", "§\(number): unparseable markdown heading \(debug(heading))")
        continue
      }
      let titlePart = capture(headingMatch, 1, in: heading)
      let wantedPath = canonicalDocPath(sectionNumber: number, titlePart: titlePart)
      let wantedComponents = wantedPath.split(separator: "/").map(String.init)
      let matchingUnits = units.compactMap { $0 as? [String: Any] }.filter { unit in
        jsonStrings(unit["path"]) == wantedComponents
      }
      guard matchingUnits.count == 1, let unit = matchingUnits.first else {
        fail("extracted-bundle", "§\(number): extracted page \(wantedPath) count \(matchingUnits.count) != 1")
        continue
      }
      guard let rawNodes = unit["nodes"] as? [Any] else {
        fail("extracted-bundle", "§\(number): extracted page \(wantedPath) lacks a nodes array")
        continue
      }

      let body = Array(markdownLines[start..<end])
      let expectedNodes = transformBody(body, firstSourceLine: start + 1)
      let extractedNodes = rawNodes.compactMap(extractedPayloadNode)
      totalNodes += expectedNodes.count
      if extractedNodes.count != expectedNodes.count {
        fail(
          "extracted-bundle",
          "§\(number): extracted payload node count \(extractedNodes.count) != markdown payload node count \(expectedNodes.count)"
        )
      }

      for index in 0..<min(extractedNodes.count, expectedNodes.count) {
        let expected = expectedNodes[index]
        let extracted = extractedNodes[index]
        let label = "§\(number) extracted node \(index + 1)"
        if let wireError = extracted.wireError {
          fail("extracted-bundle", "\(label): malformed compact wire node: \(wireError)")
          continue
        }
        let wantedText = expected.lines.joined(separator: "\n")
        if extracted.text != wantedText {
          fail("extracted-bundle", "\(label): payload text differs after strict extraction")
        }
        if extracted.attributes["format"] != "markdown" {
          fail("extracted-bundle", "\(label): markdown format metadata missing")
        }
        if extracted.attributes["audit-node-index"] != "\(index + 1)" {
          fail("extracted-bundle", "\(label): audit-node-index metadata mismatch")
        }
        let wantedSpan = "\(expected.sourceStart)-\(expected.sourceEnd)"
        if extracted.attributes["audit-node-source-lines"] != wantedSpan {
          fail(
            "extracted-bundle",
            "\(label): audit-node-source-lines \(extracted.attributes["audit-node-source-lines"] ?? "nil") != \(wantedSpan)"
          )
        }

        if let level = expected.level {
          if extracted.typedListLevel != level + 1 {
            fail("extracted-bundle", "\(label): typed list level \(optionalDescription(extracted.typedListLevel)) != \(level + 1)")
          }
          if extracted.attributes["audit-list-level"] != "\(level)" {
            fail("extracted-bundle", "\(label): audit-list-level metadata mismatch")
          }
          if extracted.attributes["audit-continuation-level"] != nil {
            fail("extracted-bundle", "\(label): bullet unexpectedly carries continuation metadata")
          }
        } else if let continuationLevel = expected.continuationLevel {
          if extracted.typedListLevel != nil {
            fail("extracted-bundle", "\(label): continuation unexpectedly carries typed list level")
          }
          if extracted.attributes["audit-list-level"] != nil {
            fail("extracted-bundle", "\(label): continuation unexpectedly carries list metadata")
          }
          if extracted.attributes["audit-continuation-level"] != "\(continuationLevel)" {
            fail("extracted-bundle", "\(label): audit-continuation-level metadata mismatch")
          }
        } else {
          if extracted.typedListLevel != nil
            || extracted.attributes["audit-list-level"] != nil
            || extracted.attributes["audit-continuation-level"] != nil {
            fail("extracted-bundle", "\(label): unbulleted body unexpectedly carries list structure")
          }
        }
      }
    }
    return totalNodes
  }

  /// Extract the compact wire form of one payload node. Scaffolding nodes do
  /// not carry audit provenance and are ignored; a node whose provenance is
  /// present but whose compact shape or text payload is malformed is retained
  /// so the comparison reports the corruption instead of silently dropping it.
  func extractedPayloadNode(from node: Any) -> ExtractedPayloadNode? {
    guard let parts = node as? [Any] else { return nil }
    var wireErrors: [String] = []
    if parts.count != 2 && parts.count != 3 {
      wireErrors.append("node arity \(parts.count) is not 2 or 3")
    }
    if parts.count >= 2 {
      let validIdentifier = (parts[1] as? String).map { !$0.isEmpty } ?? false
      if !validIdentifier {
        wireErrors.append("node identity is missing or not a string")
      }
    }

    var typedListLevel: Int?
    var attributes: [String: String] = [:]
    if parts.count >= 3 {
      if let metadata = parts[2] as? [String: Any] {
        typedListLevel = jsonInteger(metadata["n"])
        if let rawAttributes = metadata["x"] as? [String: Any] {
          for (name, value) in rawAttributes {
            if let string = value as? String {
              attributes[name] = string
            }
          }
        }
      } else {
        wireErrors.append("node metadata is not an object")
      }
    }
    guard attributes["audit-node-index"] != nil else { return nil }

    var text: String?
    var malformedText = true
    if let content = parts.first as? [Any],
       content.count == 2,
       jsonInteger(content.first) == 0,
       let payload = content[1] as? String {
      text = payload
      malformedText = false
    }
    if malformedText {
      wireErrors.append("text content is not the two-element compact text payload")
    }
    return ExtractedPayloadNode(
      text: text,
      typedListLevel: typedListLevel,
      attributes: attributes,
      wireError: wireErrors.isEmpty ? nil : wireErrors.joined(separator: "; ")
    )
  }

  func jsonStrings(_ value: Any?) -> [String]? {
    guard let values = value as? [Any] else { return nil }
    var result: [String] = []
    for item in values {
      guard let string = item as? String else { return nil }
      result.append(string)
    }
    return result
  }

  func jsonInteger(_ value: Any?) -> Int? {
    if let integer = value as? Int { return integer }
    if let number = value as? NSNumber { return number.intValue }
    return nil
  }

  func isASCIILetter(_ byte: UInt8) -> Bool {
    (byte >= UInt8(ascii: "a") && byte <= UInt8(ascii: "z"))
      || (byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "Z"))
  }

  func isASCIIAlphanumeric(_ byte: UInt8) -> Bool {
    isASCIILetter(byte) || (byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9"))
  }

  /// Run all shard checks and return the process-style exit code.
  public mutating func run(arguments: [String]) -> Int {
    let parsed = parseArguments(arguments)
    guard let repository = parsed.repository else {
      if let error = parsed.error {
        FileHandle.standardError.write(Data("error: \(error)\n".utf8))
      }
      printUsage()
      return parsed.error == nil ? 0 : 2
    }

    let markdownPath = (repository as NSString).appendingPathComponent("tessera-packages/tarwin/docs/spec-audit.md")
    let shardDirectory = (repository as NSString).appendingPathComponent("tessera-packages/tarwin/documentation/spec-audit/foundation")

    do {
      let markdownLines = try readLines(markdownPath)
      let spans = sectionSpans(markdownLines)
      for number in Self.sectionFiles.keys.sorted() where spans[number] == nil {
        fail("provenance", "§\(number): no markdown heading found")
      }

      var levelCensus = [0: 0, 1: 0, 2: 0]
      var totalNodes = 0
      var totalLines = 0
      var continuationCount = 0
      var unbulletedCount = 0
      var perSection: [Int: (topLevelEntries: Int, lines: Int, nodes: Int)] = [:]
      var pageMetadata: [Int: (title: String?, docPath: String?, status: String?)] = [:]

      for number in Self.sectionFiles.keys.sorted() {
        guard let span = spans[number] else { continue }
        guard let result = checkSection(
          number,
          markdownLines: markdownLines,
          span: span,
          shardDirectory: shardDirectory
        ) else { continue }

        pageMetadata[number] = (result.title, result.docPath, result.status)
        let nodeCount = result.markdownNodes.count
        let lineCount = result.markdownNodes.reduce(0) { $0 + $1.lines.count }
        let topCount = result.markdownNodes.filter { $0.level == 0 }.count
        perSection[number] = (topCount, lineCount, nodeCount)
        totalNodes += nodeCount
        totalLines += lineCount
        continuationCount += result.markdownNodes.filter { $0.continuationLevel != nil }.count
        unbulletedCount += result.markdownNodes.filter { $0.level == nil && $0.continuationLevel == nil }.count
        for node in result.markdownNodes {
          if let level = node.level, Self.bulletLevels.contains(level) {
            levelCensus[level, default: 0] += 1
          }
        }
      }

      checkShardIndex(
        shardDirectory: shardDirectory,
        pageMetadata: pageMetadata
      )

      let typedCensus = checkListCensuses(
        shardDirectory: shardDirectory,
        levelCensus: levelCensus,
        continuationCount: continuationCount,
        totalNodes: totalNodes
      )

      checkVerificationCensus(
        shardDirectory: shardDirectory,
        levelCensus: levelCensus,
        continuationCount: continuationCount,
        unbulletedCount: unbulletedCount,
        totalNodes: totalNodes,
        totalLines: totalLines,
        perSection: perSection
      )

      let flatCensus = checkFlatNodeCensus(shardDirectory: shardDirectory)
      var extractedPayloadCount: Int?
      if let extractedBundle = parsed.extractedBundle {
        extractedPayloadCount = checkExtractedBundle(
          bundlePath: extractedBundle,
          markdownLines: markdownLines,
          spans: spans,
          expectedFlatPages: flatCensus.pages,
          expectedFlatNodes: flatCensus.nodes
        )
      }

      if !failures.isEmpty {
        for failure in failures {
          print("FAIL [\(failure.check)] \(failure.message)")
        }
        print("\n\(failures.count) check failure(s)")
        return 1
      }
      print(
        "all checks pass: \(totalNodes) payload nodes, \(totalLines) nonblank payload lines, "
          + "list-level census \(levelCensus[0] ?? 0)/\(levelCensus[1] ?? 0)/\(levelCensus[2] ?? 0), "
          + "typed list census \(typedCensus[1] ?? 0)/\(typedCensus[2] ?? 0)/\(typedCensus[3] ?? 0), "
          + "\(continuationCount) continuation blocks, \(unbulletedCount) unbulleted informative bodies, "
          + "node provenance and source digests verified, "
          + "flat-node census \(flatCensus.pages) pages/\(flatCensus.nodes) nodes"
          + (extractedPayloadCount.map { ", extracted-bundle payload \($0) nodes verified" } ?? "")
      )
      return 0
    } catch {
      FileHandle.standardError.write(Data("error: could not read \(markdownPath): \(error.localizedDescription)\n".utf8))
      return 2
    }
  }

  mutating func checkShardIndex(
    shardDirectory: String,
    pageMetadata: [Int: (title: String?, docPath: String?, status: String?)]
  ) {
    let indexPath = (shardDirectory as NSString).appendingPathComponent("FoundationSpecAuditIndex.swift")
    guard FileManager.default.fileExists(atPath: indexPath),
          let indexText = try? String(contentsOfFile: indexPath, encoding: .utf8) else {
      fail("shard-index", "FoundationSpecAuditIndex.swift missing")
      return
    }

    for (number, metadata) in pageMetadata.sorted(by: { $0.key < $1.key }) {
      guard let title = metadata.title, let docPath = metadata.docPath else { continue }
      if indexText.occurrences(of: "destination: \"doc:\(docPath)\"") != 1 {
        fail("shard-index", "§\(number): index destination doc:\(docPath) count != 1")
      }
      let wantedLinkText = "\(title). DocKit path `\(docPath)`."
      if indexText.occurrences(of: wantedLinkText) != 1 {
        fail("shard-index", "§\(number): index visible link text \(debug(wantedLinkText)) count != 1")
      }
    }

    let documentedCensus = extractStatusSectionCensus(indexText)
    let actualCensus = statusSectionCensus(pageMetadata: pageMetadata)
    if documentedCensus != actualCensus {
      fail(
        "shard-index",
        "status section census \(describeStatusCensus(documentedCensus)) != actual \(describeStatusCensus(actualCensus))"
      )
    }
    if let expectedSummary = expectedStatusSummary(actualCensus), !indexText.contains(expectedSummary) {
      fail("shard-index", "visible status summary does not match actual section census")
    }
  }

  func describeStatusCensus(_ census: [String: [Int]]) -> String {
    census.keys.sorted().map { status in
      let sections = (census[status] ?? []).map { String($0) }.joined(separator: ",")
      return "\(status): \(sections)"
    }.joined(separator: "; ")
  }

  mutating func checkListCensuses(
    shardDirectory: String,
    levelCensus: [Int: Int],
    continuationCount: Int,
    totalNodes: Int
  ) -> [Int: Int] {
    var attributeCensus = [0: 0, 1: 0, 2: 0]
    var typedCensus = [1: 0, 2: 0, 3: 0]
    var continuationAttributeCount = 0
    var nodeIndexAttributeCount = 0
    var nodeSourceLinesAttributeCount = 0

    for number in Self.sectionFiles.keys.sorted() {
      guard let fileName = Self.sectionFiles[number] else { continue }
      let path = (shardDirectory as NSString).appendingPathComponent(fileName)
      guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { continue }
      for match in allMatches(pattern: ##"docAttribute\("audit-list-level", "([0-9])"\)"##, in: text) {
        if let level = Int(capture(match, 1, in: text)) {
          attributeCensus[level, default: 0] += 1
        }
      }
      for match in allMatches(pattern: ##"docListItem\(level: ([0-9]+)\)"##, in: text) {
        if let level = Int(capture(match, 1, in: text)) {
          typedCensus[level, default: 0] += 1
        }
      }
      continuationAttributeCount += allMatches(
        pattern: ##"docAttribute\("audit-continuation-level", "[0-9]"\)"##,
        in: text
      ).count
      nodeIndexAttributeCount += allMatches(
        pattern: ##"docAttribute\("audit-node-index", "[0-9]+"\)"##,
        in: text
      ).count
      nodeSourceLinesAttributeCount += allMatches(
        pattern: ##"docAttribute\("audit-node-source-lines", "[0-9]+-[0-9]+"\)"##,
        in: text
      ).count
    }

    if nodeIndexAttributeCount != totalNodes || nodeSourceLinesAttributeCount != totalNodes {
      fail(
        "node-provenance-census",
        "node provenance attributes \(nodeIndexAttributeCount)/\(nodeSourceLinesAttributeCount) != \(totalNodes)/\(totalNodes) markdown payload nodes"
      )
    }
    if continuationAttributeCount != continuationCount {
      fail(
        "list-level-census",
        "continuation attributes \(continuationAttributeCount) != \(continuationCount) markdown continuation blocks"
      )
    }
    for level in [0, 1, 2] {
      if (attributeCensus[level] ?? 0) != (levelCensus[level] ?? 0) {
        fail(
          "list-level-census",
          "level \(level): \(attributeCensus[level] ?? 0) attributes != \(levelCensus[level] ?? 0) markdown rows"
        )
      }
      let typedLevel = level + 1
      if (typedCensus[typedLevel] ?? 0) != (levelCensus[level] ?? 0) {
        fail(
          "list-level-census",
          "DocKit list level \(typedLevel): \(typedCensus[typedLevel] ?? 0) items != \(levelCensus[level] ?? 0) markdown rows"
        )
      }
    }
    return typedCensus
  }

  mutating func checkVerificationCensus(
    shardDirectory: String,
    levelCensus: [Int: Int],
    continuationCount: Int,
    unbulletedCount: Int,
    totalNodes: Int,
    totalLines: Int,
    perSection: [Int: (topLevelEntries: Int, lines: Int, nodes: Int)]
  ) {
    let verificationPath = (shardDirectory as NSString).appendingPathComponent("FoundationSpecAuditConversionVerification.swift")
    guard FileManager.default.fileExists(atPath: verificationPath),
          let verificationText = try? String(contentsOfFile: verificationPath, encoding: .utf8) else {
      fail("verification-census", "FoundationSpecAuditConversionVerification.swift missing")
      return
    }

    let censusPattern = ##"exactly ([0-9]+) `audit-list-level` attributes at level `0`, ([0-9]+) at level `1` and ([0-9]+) at level `2`[\s\S]*?exactly ([0-9]+) `audit-continuation-level` attributes on the ([0-9]+)(?: unlisted)? parent continuation blocks"##
    if let censusMatch = firstMatch(pattern: censusPattern, in: verificationText) {
      let documented = [
        0: Int(capture(censusMatch, 1, in: verificationText)) ?? 0,
        1: Int(capture(censusMatch, 2, in: verificationText)) ?? 0,
        2: Int(capture(censusMatch, 3, in: verificationText)) ?? 0,
      ]
      for level in [0, 1, 2] where documented[level] != levelCensus[level] {
        fail(
          "verification-census",
          "documented level \(level) census \(documented[level] ?? 0) != actual \(levelCensus[level] ?? 0)"
        )
      }
      if (Int(capture(censusMatch, 4, in: verificationText)) ?? 0) != continuationCount {
        fail(
          "verification-census",
          "documented continuation attributes \(capture(censusMatch, 4, in: verificationText)) != actual \(continuationCount)"
        )
      }
      if (Int(capture(censusMatch, 5, in: verificationText)) ?? 0) != continuationCount {
        fail(
          "verification-census",
          "documented continuation blocks \(capture(censusMatch, 5, in: verificationText)) != actual \(continuationCount)"
        )
      }
    } else {
      fail("verification-census", "list-level census sentence missing from verification page")
    }

    if let nodeProvenanceMatch = firstMatch(
      pattern: ##"exactly ([\d,]+) `audit-node-index`/`audit-node-source-lines` pairs"##,
      in: verificationText
    ) {
      let documented = parseIntegerWithCommas(capture(nodeProvenanceMatch, 1, in: verificationText))
      if documented != totalNodes {
        fail("verification-census", "documented node-provenance pairs \(documented) != actual \(totalNodes)")
      }
    } else {
      fail("verification-census", "node-provenance census sentence missing from verification page")
    }

    let entryPattern = ##"carries ([\d,]+) top-level audit ledger entries and ([\d,]+) nested audit list rows: ([\d,]+) first-level rows and ([\d,]+) second-level rows"##
    if let entryMatch = firstMatch(pattern: entryPattern, in: verificationText) {
      let expectations: [(String, Int, Int)] = [
        ("top-level entries", parseIntegerWithCommas(capture(entryMatch, 1, in: verificationText)), levelCensus[0] ?? 0),
        ("nested rows", parseIntegerWithCommas(capture(entryMatch, 2, in: verificationText)), (levelCensus[1] ?? 0) + (levelCensus[2] ?? 0)),
        ("first-level rows", parseIntegerWithCommas(capture(entryMatch, 3, in: verificationText)), levelCensus[1] ?? 0),
        ("second-level rows", parseIntegerWithCommas(capture(entryMatch, 4, in: verificationText)), levelCensus[2] ?? 0),
      ]
      for (label, documented, actual) in expectations where documented != actual {
        fail("verification-census", "documented \(label) \(documented) != actual \(actual)")
      }
    } else {
      fail("verification-census", "ledger-entry census sentence missing from verification page")
    }

    let bulletNodes = levelCensus.values.reduce(0, +)
    if let bulletMatch = firstMatch(pattern: ##"Those bullets start ([\d,]+) payload nodes"##, in: verificationText) {
      let documented = parseIntegerWithCommas(capture(bulletMatch, 1, in: verificationText))
      if documented != bulletNodes {
        fail("verification-census", "documented bullet payload nodes \(documented) != actual \(bulletNodes)")
      }
    } else {
      fail("verification-census", "bullet payload-node sentence missing from verification page")
    }

    if let continuationMatch = firstMatch(pattern: ##"([0-9]+) parent continuation blocks that resume"##, in: verificationText) {
      let documented = Int(capture(continuationMatch, 1, in: verificationText)) ?? 0
      if documented != continuationCount {
        fail("verification-census", "documented parent continuation blocks \(documented) != actual \(continuationCount)")
      }
    } else {
      fail("verification-census", "continuation-block census sentence missing from verification page")
    }

    if let totalsMatch = firstMatch(pattern: ##"giving ([\d,]+) payload nodes and ([\d,]+) nonblank transformed payload lines"##, in: verificationText) {
      let documentedNodes = parseIntegerWithCommas(capture(totalsMatch, 1, in: verificationText))
      let documentedLines = parseIntegerWithCommas(capture(totalsMatch, 2, in: verificationText))
      if documentedNodes != totalNodes {
        fail("verification-census", "documented payload nodes \(documentedNodes) != actual \(totalNodes)")
      }
      if documentedLines != totalLines {
        fail("verification-census", "documented payload lines \(documentedLines) != actual \(totalLines)")
      }
    } else {
      fail("verification-census", "payload totals sentence missing from verification page")
    }

    if let unbulletedMatch = firstMatch(
      pattern: ##"([a-z]+) unbulleted informative section bodies"##,
      in: verificationText
    ) {
      let documented = englishWordNumber(capture(unbulletedMatch, 1, in: verificationText))
      if documented != unbulletedCount {
        fail("verification-census", "documented unbulleted informative bodies \(capture(unbulletedMatch, 1, in: verificationText)) != actual \(unbulletedCount)")
      }
    } else {
      fail("verification-census", "unbulleted-body census sentence missing from verification page")
    }

    for (number, census) in perSection.sorted(by: { $0.key < $1.key }) {
      let rowPattern: String
      let expectation: String
      if census.topLevelEntries == 0 {
        rowPattern = "§\(number) [^\\n]*: one unbulleted body, \(decimalWithCommas(census.lines)) payload lines, \(census.nodes) payload node"
        expectation = "one unbulleted body, \(census.lines) payload lines, \(census.nodes) payload node"
      } else {
        rowPattern = "§\(number) [^\\n]*: \(census.topLevelEntries) entries, \(decimalWithCommas(census.lines)) payload lines, \(census.nodes) payload nodes"
        expectation = "\(census.topLevelEntries) entries, \(census.lines) payload lines, \(census.nodes) payload nodes"
      }
      if firstMatch(pattern: rowPattern, in: verificationText) == nil {
        fail(
          "verification-census",
          "§\(number): documented census row missing or stale (expected \(expectation))"
        )
      }
    }
  }

  mutating func checkFlatNodeCensus(shardDirectory: String) -> (pages: Int, nodes: Int) {
    var flatPages = 0
    var flatNodes = 0
    let verificationPath = (shardDirectory as NSString).appendingPathComponent("FoundationSpecAuditConversionVerification.swift")

    if let names = try? FileManager.default.contentsOfDirectory(atPath: shardDirectory) {
      for name in names.sorted() where name.hasSuffix(".swift") {
        let path = (shardDirectory as NSString).appendingPathComponent(name)
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { continue }
        let pages = allMatches(pattern: ##"(?m)^@DocPage\("##, in: text).count
        let items = countFlatBuilderItems(text)
        flatPages += pages
        flatNodes += items
        if pages != 1 {
          fail("flat-node-census", "\(name): \(pages) @DocPage declarations != 1")
        }
        if items == 0 {
          fail("flat-node-census", "\(name): no flat builder items found")
        }
      }
    }

    if let verificationText = try? String(contentsOfFile: verificationPath, encoding: .utf8) {
      if let extractionMatch = firstMatch(pattern: ##"produces ([\d,]+) pages and ([\d,]+) flat nodes"##, in: verificationText) {
        let documentedPages = parseIntegerWithCommas(capture(extractionMatch, 1, in: verificationText))
        let documentedNodes = parseIntegerWithCommas(capture(extractionMatch, 2, in: verificationText))
        if documentedPages != flatPages {
          fail("flat-node-census", "documented extraction pages \(documentedPages) != structural census \(flatPages)")
        }
        if documentedNodes != flatNodes {
          fail("flat-node-census", "documented flat nodes \(documentedNodes) != structural census \(flatNodes)")
        }
      } else {
        fail("flat-node-census", "extraction census sentence missing from verification page")
      }
    }
    return (flatPages, flatNodes)
  }

  func parseArguments(_ arguments: [String]) -> (repository: String?, error: String?, extractedBundle: String?) {
    var repositoryOverride: String?
    var extractedBundle: String?
    var index = 1
    while index < arguments.count {
      let argument = arguments[index]
      if argument == "--help" || argument == "-h" {
        return (nil, nil, nil)
      }
      if argument == "--repo" {
        guard index + 1 < arguments.count else {
          return (nil, "--repo requires a path", nil)
        }
        repositoryOverride = arguments[index + 1]
        index += 2
        continue
      }
      if argument.hasPrefix("--repo=") {
        repositoryOverride = String(argument.dropFirst("--repo=".count))
        index += 1
        continue
      }
      if argument == "--extracted-bundle" {
        guard index + 1 < arguments.count else {
          return (nil, "--extracted-bundle requires a path", nil)
        }
        extractedBundle = arguments[index + 1]
        index += 2
        continue
      }
      if argument.hasPrefix("--extracted-bundle=") {
        extractedBundle = String(argument.dropFirst("--extracted-bundle=".count))
        index += 1
        continue
      }
      return (nil, "unknown argument \(argument)", nil)
    }

    if let repositoryOverride {
      let expanded = (repositoryOverride as NSString).expandingTildeInPath
      return (URL(fileURLWithPath: expanded).standardizedFileURL.path, nil, extractedBundle)
    }

    let fileManager = FileManager.default
    if let inferred = inferRepositoryRoot(from: fileManager.currentDirectoryPath) {
      return (inferred, nil, extractedBundle)
    }

    let executable = arguments.first ?? ""
    if executable.contains("/") {
      let executableURL: URL
      if executable.hasPrefix("/") {
        executableURL = URL(fileURLWithPath: executable)
      } else {
        executableURL = URL(fileURLWithPath: fileManager.currentDirectoryPath).appendingPathComponent(executable)
      }
      if let inferred = inferRepositoryRoot(from: executableURL.resolvingSymlinksInPath().deletingLastPathComponent().path) {
        return (inferred, nil, extractedBundle)
      }
    }
    return (nil, "could not infer repository root; pass --repo", nil)
  }

  func inferRepositoryRoot(from path: String) -> String? {
    var url = URL(fileURLWithPath: path).standardizedFileURL
    let marker = "tessera-packages/tarwin/docs/spec-audit.md"
    while true {
      if FileManager.default.fileExists(atPath: url.appendingPathComponent(marker).path) {
        return url.path
      }
      let parent = url.deletingLastPathComponent()
      if parent.path == url.path {
        return nil
      }
      url = parent
    }
  }

  func printUsage() {
    print("usage: verify-foundation-spec-audit [--repo <repository-root>] [--extracted-bundle <documentation-bundle.json>]")
    print("Verifies the §1–§18 foundation specification-audit DocKit conversion.")
  }

  func englishWordNumber(_ word: String) -> Int {
    let words = [
      "zero": 0, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5,
      "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10,
      "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14, "fifteen": 15,
      "sixteen": 16, "seventeen": 17, "eighteen": 18,
    ]
    return words[word] ?? -1
  }

  func parseIntegerWithCommas(_ text: String) -> Int {
    Int(text.replacingOccurrences(of: ",", with: "")) ?? 0
  }

  func decimalWithCommas(_ value: Int) -> String {
    let formatter = NumberFormatter()
    formatter.numberStyle = .decimal
    formatter.groupingSeparator = ","
    formatter.usesGroupingSeparator = true
    formatter.locale = Locale(identifier: "en_US_POSIX")
    return formatter.string(from: NSNumber(value: value)) ?? String(value)
  }

  func optionalDescription(_ value: Int?) -> String {
    value.map(String.init) ?? "nil"
  }

  func debug(_ value: String) -> String {
    var result = "\""
    for character in value {
      switch character {
      case "\\": result += "\\\\"
      case "\"": result += "\\\""
      case "\n": result += "\\n"
      case "\r": result += "\\r"
      case "\t": result += "\\t"
      default: result.append(character)
      }
    }
    result += "\""
    return result
  }

  func firstMatch(
    pattern: String,
    in text: String,
    options: NSRegularExpression.Options = []
  ) -> NSTextCheckingResult? {
    allMatches(pattern: pattern, in: text, options: options).first
  }

  func allMatches(
    pattern: String,
    in text: String,
    options: NSRegularExpression.Options = []
  ) -> [NSTextCheckingResult] {
    do {
      let expression = try NSRegularExpression(pattern: pattern, options: options)
      return expression.matches(
        in: text,
        range: NSRange(location: 0, length: (text as NSString).length)
      )
    } catch {
      fatalError("invalid verifier regular expression \(pattern): \(error.localizedDescription)")
    }
  }

  func capture(_ match: NSTextCheckingResult, _ index: Int, in text: String) -> String {
    guard index < match.numberOfRanges else { return "" }
    let range = match.range(at: index)
    guard range.location != NSNotFound else { return "" }
    return (text as NSString).substring(with: range)
  }
}

extension String {
  func occurrences(of substring: String) -> Int {
    guard !substring.isEmpty else { return 0 }
    return components(separatedBy: substring).count - 1
  }
}
