import Foundation

/// Executable fidelity checker for the foundation specification-audit conversion.
///
/// This is the Swift reference implementation of the ledger check,
/// node-boundary check, list-structure scan, node-provenance scan, provenance
/// scan, shard-index scan, list-level metadata census, continuation census,
/// typed-list census and flat-node census documented in
/// `FoundationSpecAuditConversionVerification`.
struct FoundationSpecAuditVerifier {
  struct Failure {
    var check: String
    var message: String
  }

  struct MarkdownNode {
    var level: Int?
    var continuationLevel: Int?
    var lines: [String]
    var sourceStart: Int
    var sourceEnd: Int
  }

  struct PayloadBlock {
    var level: Int?
    var continuationLevel: Int?
    var typedLevel: Int?
    var nodeIndex: Int?
    var nodeSourceStart: Int?
    var nodeSourceEnd: Int?
    var lines: [String]
  }

  struct PageMetadata {
    var title: String?
    var path: String?
    var status: String?
  }

  struct SectionResult {
    var nodes: [MarkdownNode]
    var page: PageMetadata
  }

  struct SectionCensus {
    var topLevelEntries: Int
    var payloadLines: Int
    var payloadNodes: Int
  }

  struct OpenBullet {
    var id: Int
    var level: Int
    var continuationIndent: Int
  }

  struct RegularExpression: @unchecked Sendable {
    let expression: NSRegularExpression

    init(_ pattern: String, dotMatchesLineSeparators: Bool = false) {
      var options: NSRegularExpression.Options = []
      if dotMatchesLineSeparators {
        options.insert(.dotMatchesLineSeparators)
      }
      do {
        expression = try NSRegularExpression(pattern: pattern, options: options)
      } catch {
        preconditionFailure("invalid verifier regular expression: \(error)")
      }
    }

    func firstMatch(in text: String) -> NSTextCheckingResult? {
      expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
    }

    func matches(in text: String) -> [NSTextCheckingResult] {
      expression.matches(in: text, range: NSRange(text.startIndex..., in: text))
    }
  }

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

  static let sectionHeadingExpression = RegularExpression(#"^### §([0-9]+) "#)
  static let headingTitleExpression = RegularExpression(#"^### §[0-9]+ (.*) — (\w+)$"#)
  static let pageExpression = RegularExpression(##"@DocPage\(title: "([^"]+)", path: "([^"]+)"\)"##)
  static let statusExpression = RegularExpression(
    #"DocText\("Status: (\w+)"\)\s*\n\s*\.docAttribute\("audit-status", "(\w+)"\)"#
  )
  static let payloadExpression = RegularExpression(
    ##"DocMarkdown\(#"""\n(.*?)\n[ \t]*"""#\)((?:\n[ \t]*\.(?:docListItem\([^\n)]*\)|docAttribute\("[^"]+", "[^"]+"\)))*)"##,
    dotMatchesLineSeparators: true
  )
  static let listLevelExpression = RegularExpression(#"docAttribute\("audit-list-level", "([0-9])"\)"#)
  static let continuationLevelExpression = RegularExpression(#"docAttribute\("audit-continuation-level", "([0-9])"\)"#)
  static let typedListExpression = RegularExpression(#"docListItem\(level: ([0-9]+)\)"#)
  static let nodeIndexExpression = RegularExpression(#"docAttribute\("audit-node-index", "([0-9]+)"\)"#)
  static let nodeSourceExpression = RegularExpression(#"docAttribute\("audit-node-source-lines", "([0-9]+)-([0-9]+)"\)"#)
  static let nodeIndexCountExpression = RegularExpression(#"docAttribute\("audit-node-index", "[0-9]+"\)"#)
  static let nodeSourceCountExpression = RegularExpression(#"docAttribute\("audit-node-source-lines", "[0-9]+-[0-9]+"\)"#)
  static let pageCountExpression = RegularExpression(##"@DocPage\("##)
  static let visibleBulletResidueExpression = RegularExpression(#"^\s*[•◦▪] "#)
  static let documentedListCensusExpression = RegularExpression(
    #"exactly ([0-9]+) `audit-list-level` attributes at level `0`, ([0-9]+) at level `1` and ([0-9]+) at level `2`"#
  )
  static let documentedNodePairsExpression = RegularExpression(
    #"exactly ([0-9]+) `audit-node-index`/`audit-node-source-lines` pairs"#
  )
  static let documentedContinuationCensusExpression = RegularExpression(
    #"exactly ([0-9]+) `audit-continuation-level` attributes"#
  )
  static let documentedPayloadTotalsExpression = RegularExpression(
    #"([0-9]+) payload nodes and ([0-9,]+) nonblank transformed payload lines"#
  )
  static let documentedExtractionCensusExpression = RegularExpression(
    #"produces ([0-9]+) pages and ([0-9]+) flat nodes"#
  )

  var failures: [Failure] = []

  mutating func fail(_ check: String, _ message: String) {
    failures.append(Failure(check: check, message: message))
    print("FAIL [\(check)] \(message)")
  }

  static func capture(_ result: NSTextCheckingResult, _ index: Int, in text: String) -> String? {
    guard index < result.numberOfRanges else {
      return nil
    }
    let range = result.range(at: index)
    guard range.location != NSNotFound, let swiftRange = Range(range, in: text) else {
      return nil
    }
    return String(text[swiftRange])
  }

  static func firstCapture(
    _ expression: RegularExpression,
    in text: String,
    index: Int = 1
  ) -> String? {
    guard let match = expression.firstMatch(in: text) else {
      return nil
    }
    return capture(match, index, in: text)
  }

  static func integerCapture(
    _ expression: RegularExpression,
    in text: String,
    index: Int = 1
  ) -> Int? {
    guard let value = firstCapture(expression, in: text, index: index) else {
      return nil
    }
    return Int(value)
  }

  static func isBlank(_ line: String) -> Bool {
    line.trimmingCharacters(in: .whitespaces).isEmpty
  }

  static func debug(_ value: String) -> String {
    var result = "'"
    for character in value {
      switch character {
      case "\\":
        result += "\\\\"
      case "'":
        result += "\\'"
      case "\n":
        result += "\\n"
      case "\t":
        result += "\\t"
      default:
        result.append(character)
      }
    }
    result += "'"
    return result
  }

  static func commaGrouped(_ number: Int) -> String {
    let digits = String(number)
    var result = ""
    for (index, character) in digits.enumerated() {
      if index > 0 && (digits.count - index) % 3 == 0 {
        result += ","
      }
      result.append(character)
    }
    return result
  }

  static func readLines(_ path: String) throws -> [String] {
    try String(contentsOfFile: path, encoding: .utf8).components(separatedBy: "\n")
  }

  static func readText(_ path: String) throws -> String {
    try String(contentsOfFile: path, encoding: .utf8)
  }

  /// Count top-level expressions in the flat `DocContentBuilder.build` block.
  /// Strings, comments and nested brackets are skipped so payload punctuation
  /// never affects the count. Chainable modifiers do not start a new item.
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
      return Array(bytes[index..<(index + literalBytes.count)]) == literalBytes
    }

    func findLiteral(_ literal: String, from index: Int) -> Int? {
      let literalBytes = Array(literal.utf8)
      guard !literalBytes.isEmpty, index < bytes.count else { return nil }
      var position = index
      while position + literalBytes.count <= bytes.count {
        if Array(bytes[position..<(position + literalBytes.count)]) == literalBytes {
          return position
        }
        position += 1
      }
      return nil
    }

    while byteIndex < count && depth >= 1 {
      if hasLiteral("#\"\"\"", at: byteIndex) {
        if let end = findLiteral("\"\"\"#", from: byteIndex + 4) {
          byteIndex = end + 4
        } else {
          byteIndex = count
        }
        continue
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

  func isASCIILetter(_ byte: UInt8) -> Bool {
    (byte >= UInt8(ascii: "a") && byte <= UInt8(ascii: "z"))
      || (byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "Z"))
  }

  func isASCIIAlphanumeric(_ byte: UInt8) -> Bool {
    isASCIILetter(byte) || (byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9"))
  }

  static func parseDashBullet(_ line: String) -> (indent: Int, text: String)? {
    var cursor = line.startIndex
    var indent = 0
    while cursor < line.endIndex && line[cursor] == " " {
      indent += 1
      cursor = line.index(after: cursor)
    }
    guard cursor < line.endIndex && line[cursor] == "-" else {
      return nil
    }
    let afterDash = line.index(after: cursor)
    guard afterDash < line.endIndex && line[afterDash] == " " else {
      return nil
    }
    let textStart = line.index(after: afterDash)
    return (indent, String(line[textStart...]))
  }

  static func continuationIndent(_ level: Int) -> Int {
    level * 2 + 2
  }

  static func stripContinuation(_ line: String, level: Int) -> String {
    let indent = continuationIndent(level)
    let prefix = String(repeating: " ", count: indent)
    guard line.hasPrefix(prefix) else {
      return line
    }
    return String(line.dropFirst(indent))
  }

  static func leadingSpaceCount(_ line: String) -> Int {
    var count = 0
    for character in line {
      guard character == " " else {
        break
      }
      count += 1
    }
    return count
  }

  /// Transform markdown section body lines into payload nodes.
  ///
  /// The transformation is the contract documented on the verification page:
  /// list indentation and the dash marker are structural. Continuation lines
  /// of uninterrupted bullets are otherwise exact. A parent bullet that
  /// resumes after nested rows starts an unlisted continuation node whose
  /// minimum indentation is structural metadata. Blank lines are layout and
  /// every node carries its one-based inclusive markdown bounding span.
  static func transformBody(_ bodyLines: [String], firstLineNumber: Int) -> [MarkdownNode] {
    struct WorkingNode {
      var level: Int?
      var continuationLevel: Int?
      var lines: [(text: String, number: Int)]
      var bullet: Int?
    }

    var nodes: [MarkdownNode] = []
    var current: WorkingNode?
    var stack: [OpenBullet] = []
    var nextBulletID = 0

    func flush() {
      guard var node = current else {
        return
      }
      while let last = node.lines.last, isBlank(last.text) {
        node.lines.removeLast()
      }
      if let first = node.lines.first, let last = node.lines.last {
        nodes.append(
          MarkdownNode(
            level: node.level,
            continuationLevel: node.continuationLevel,
            lines: node.lines.map { $0.text }.filter { !isBlank($0) },
            sourceStart: first.number,
            sourceEnd: last.number
          )
        )
      }
      current = nil
    }

    func startNode(
      level: Int?,
      continuationLevel: Int?,
      lines: [(text: String, number: Int)],
      bullet: Int?
    ) {
      flush()
      current = WorkingNode(
        level: level,
        continuationLevel: continuationLevel,
        lines: lines,
        bullet: bullet
      )
    }

    for (offset, line) in bodyLines.enumerated() {
      let lineNumber = firstLineNumber + offset
      if isBlank(line) {
        if current != nil {
          current?.lines.append((text: "", number: lineNumber))
        }
        continue
      }

      if let bullet = parseDashBullet(line), bullet.indent % 2 == 0 && bulletLevels.contains(bullet.indent / 2) {
        let level = bullet.indent / 2
        while let last = stack.last, last.level >= level {
          stack.removeLast()
        }
        let openBullet = OpenBullet(
          id: nextBulletID,
          level: level,
          continuationIndent: bullet.indent + 2
        )
        nextBulletID += 1
        stack.append(openBullet)
        startNode(
          level: level,
          continuationLevel: nil,
          lines: [(text: bullet.text, number: lineNumber)],
          bullet: openBullet.id
        )
        continue
      }

      let indent = leadingSpaceCount(line)
      var targetIndex: Int?
      if !stack.isEmpty {
        var index = stack.count - 1
        while index >= 0 {
          if stack[index].continuationIndent <= indent {
            targetIndex = index
            break
          }
          index -= 1
        }
      }

      guard let targetIndex else {
        if current == nil {
          startNode(
            level: nil,
            continuationLevel: nil,
            lines: [(text: line, number: lineNumber)],
            bullet: nil
          )
        } else {
          current?.lines.append((text: line, number: lineNumber))
        }
        continue
      }

      let target = stack[targetIndex]
      if targetIndex + 1 < stack.count {
        stack.removeSubrange((targetIndex + 1)..<stack.count)
      }
      if let existing = current, existing.bullet == target.id {
        if existing.continuationLevel != nil {
          current?.lines.append((text: stripContinuation(line, level: target.level), number: lineNumber))
        } else {
          current?.lines.append((text: line, number: lineNumber))
        }
      } else {
        startNode(
          level: nil,
          continuationLevel: target.level,
          lines: [(text: stripContinuation(line, level: target.level), number: lineNumber)],
          bullet: target.id
        )
      }
    }
    flush()
    return nodes.filter { !$0.lines.isEmpty }
  }

  /// Map each section number to its one-based inclusive markdown span. The
  /// span starts at the section heading and ends at the final nonblank line
  /// before the next section heading.
  static func sectionSpans(_ markdownLines: [String]) -> [Int: (start: Int, end: Int)] {
    var headings: [(number: Int, index: Int)] = []
    for (index, line) in markdownLines.enumerated() {
      guard let match = sectionHeadingExpression.firstMatch(in: line),
            let numberText = capture(match, 1, in: line),
            let number = Int(numberText) else {
        continue
      }
      headings.append((number: number, index: index))
    }

    var spans: [Int: (start: Int, end: Int)] = [:]
    for (headingIndex, heading) in headings.enumerated() {
      let endIndex = headingIndex + 1 < headings.count ? headings[headingIndex + 1].index : markdownLines.count
      var last = endIndex - 1
      while last > heading.index && isBlank(markdownLines[last]) {
        last -= 1
      }
      spans[heading.number] = (start: heading.index + 1, end: last + 1)
    }
    return spans
  }

  /// Extract every `DocMarkdown` payload block and its structural modifiers.
  static func extractSwiftBlocks(_ text: String) -> [PayloadBlock] {
    payloadExpression.matches(in: text).map { match in
      let content = capture(match, 1, in: text) ?? ""
      let modifiers = capture(match, 2, in: text) ?? ""
      let lines = content.components(separatedBy: "\n").map { line in
        line.hasPrefix("        ") ? String(line.dropFirst(8)) : line
      }
      return PayloadBlock(
        level: integerCapture(listLevelExpression, in: modifiers),
        continuationLevel: integerCapture(continuationLevelExpression, in: modifiers),
        typedLevel: integerCapture(typedListExpression, in: modifiers),
        nodeIndex: integerCapture(nodeIndexExpression, in: modifiers),
        nodeSourceStart: integerCapture(nodeSourceExpression, in: modifiers, index: 1),
        nodeSourceEnd: integerCapture(nodeSourceExpression, in: modifiers, index: 2),
        lines: lines.filter { !isBlank($0) }
      )
    }
  }

  mutating func checkSection(
    _ number: Int,
    markdownLines: [String],
    span: (start: Int, end: Int),
    shardDirectory: String
  ) -> SectionResult? {
    guard let filename = Self.sectionFiles[number] else {
      return nil
    }
    let path = (shardDirectory as NSString).appendingPathComponent(filename)
    guard FileManager.default.fileExists(atPath: path) else {
      fail("presence", "§\(number): missing \(filename)")
      return nil
    }

    let text: String
    do {
      text = try Self.readText(path)
    } catch {
      fail("presence", "§\(number): cannot read \(filename): \(error)")
      return nil
    }

    let body: [String]
    if span.start < markdownLines.count && span.end <= markdownLines.count && span.start <= span.end {
      body = Array(markdownLines[span.start..<span.end])
    } else {
      body = []
      fail("provenance", "§\(number): invalid markdown span \(span.start)-\(span.end)")
    }
    let markdownNodes = Self.transformBody(body, firstLineNumber: span.start + 1)
    let payload = Self.extractSwiftBlocks(text)

    if payload.count != markdownNodes.count {
      fail(
        "ledger",
        "§\(number): payload node count \(payload.count) != markdown node count \(markdownNodes.count)"
      )
    } else {
      for (index, pair) in zip(markdownNodes, payload).enumerated() {
        let markdownNode = pair.0
        let block = pair.1
        if markdownNode.level != block.level {
          fail(
            "node-boundary",
            "§\(number) node \(index): markdown list level \(String(describing: markdownNode.level)) != swift audit list level \(String(describing: block.level))"
          )
        }
        if markdownNode.continuationLevel != block.continuationLevel {
          fail(
            "node-boundary",
            "§\(number) node \(index): markdown continuation level \(String(describing: markdownNode.continuationLevel)) != swift audit continuation level \(String(describing: block.continuationLevel))"
          )
        }
        let wantedTypedLevel = markdownNode.level.map { $0 + 1 }
        if block.typedLevel != wantedTypedLevel {
          fail(
            "list-structure",
            "§\(number) node \(index): DocKit list level \(String(describing: block.typedLevel)) != expected \(String(describing: wantedTypedLevel))"
          )
        }
        let wantedNodeIndex = index + 1
        if block.nodeIndex != wantedNodeIndex {
          fail(
            "node-provenance",
            "§\(number) node \(index): audit-node-index \(String(describing: block.nodeIndex)) != expected \(wantedNodeIndex)"
          )
        }
        if block.nodeSourceStart != markdownNode.sourceStart || block.nodeSourceEnd != markdownNode.sourceEnd {
          fail(
            "node-provenance",
            "§\(number) node \(index): audit-node-source-lines (\(String(describing: block.nodeSourceStart)), \(String(describing: block.nodeSourceEnd))) != expected (\(markdownNode.sourceStart), \(markdownNode.sourceEnd))"
          )
        }
        if markdownNode.lines != block.lines {
          let lineCount = max(markdownNode.lines.count, block.lines.count)
          for lineIndex in 0..<lineCount {
            let markdownLine = lineIndex < markdownNode.lines.count ? markdownNode.lines[lineIndex] : "<missing>"
            let payloadLine = lineIndex < block.lines.count ? block.lines[lineIndex] : "<missing>"
            if markdownLine != payloadLine {
              fail(
                "ledger",
                "§\(number) node \(index) line \(lineIndex):\n  markdown: \(Self.debug(markdownLine))\n  payload : \(Self.debug(payloadLine))"
              )
              break
            }
          }
        }
      }
    }

    for (index, block) in payload.enumerated() {
      if let firstLine = block.lines.first,
         Self.visibleBulletResidueExpression.firstMatch(in: firstLine) != nil {
        fail("list-structure", "§\(number) node \(index): visible substitute bullet residue: \(Self.debug(firstLine))")
      }
      if let level = block.level, !Self.bulletLevels.contains(level) {
        fail("list-structure", "§\(number) node \(index): unsupported audit-list-level \(level)")
      }
    }

    let wantedSpanEn = "\(span.start)–\(span.end)"
    if !text.contains("lines \(wantedSpanEn)") {
      fail("provenance", "§\(number): visible source span lines \(wantedSpanEn) missing")
    }
    if !text.contains("\"audit-source-lines\", \"\(span.start)-\(span.end)\"") {
      fail("provenance", "§\(number): audit-source-lines metadata \(span.start)-\(span.end) missing")
    }

    guard span.start > 0 && span.start <= markdownLines.count else {
      fail("provenance", "§\(number): markdown heading index outside source")
      return SectionResult(nodes: markdownNodes, page: PageMetadata(title: nil, path: nil, status: nil))
    }
    let heading = markdownLines[span.start - 1]
    guard let headingMatch = Self.headingTitleExpression.firstMatch(in: heading),
          let titlePart = Self.capture(headingMatch, 1, in: heading),
          let status = Self.capture(headingMatch, 2, in: heading) else {
      fail("provenance", "§\(number): unparseable markdown heading \(Self.debug(heading))")
      return SectionResult(nodes: markdownNodes, page: PageMetadata(title: nil, path: nil, status: nil))
    }

    let wantedTitle = "§\(number) \(titlePart) — \(status)"
    var pageTitle: String?
    var pagePath: String?
    if let pageMatch = Self.pageExpression.firstMatch(in: text) {
      pageTitle = Self.capture(pageMatch, 1, in: text)
      pagePath = Self.capture(pageMatch, 2, in: text)
      if pageTitle != wantedTitle {
        fail("provenance", "§\(number): page title \(Self.debug(pageTitle ?? "")) != \(Self.debug(wantedTitle))")
      }
    } else {
      fail("provenance", "§\(number): no @DocPage attribute found")
    }

    if let statusMatch = Self.statusExpression.firstMatch(in: text) {
      let visibleStatus = Self.capture(statusMatch, 1, in: text) ?? ""
      let metadataStatus = Self.capture(statusMatch, 2, in: text) ?? ""
      if visibleStatus.lowercased() != status.lowercased() || metadataStatus != status.lowercased() {
        fail(
          "provenance",
          "§\(number): status node \(Self.debug(visibleStatus))/\(Self.debug(metadataStatus)) != heading status \(Self.debug(status))"
        )
      }
    } else {
      fail("provenance", "§\(number): leading status node missing")
    }

    let sourceLines = text.components(separatedBy: "\n")
    if sourceLines.count < 3 || !sourceLines[2].contains("Status: \(status).") {
      fail("provenance", "§\(number): documentation comment status mismatch")
    }

    return SectionResult(
      nodes: markdownNodes,
      page: PageMetadata(title: pageTitle, path: pagePath, status: status)
    )
  }

  static func repositoryPathExists(_ root: String) -> Bool {
    FileManager.default.fileExists(
      atPath: (root as NSString).appendingPathComponent("tessera-packages/tarwin/docs/spec-audit.md")
    )
  }

  static func searchAncestors(startingAt path: String) -> String? {
    var url = URL(fileURLWithPath: path).standardizedFileURL
    while true {
      if repositoryPathExists(url.path) {
        return url.path
      }
      let parent = url.deletingLastPathComponent()
      if parent.path == url.path {
        return nil
      }
      url = parent
    }
  }

  static func parseArguments(_ arguments: [String]) -> (repository: String?, error: String?, help: Bool) {
    var repositoryOverride: String?
    var positional: [String] = []
    var index = 1
    while index < arguments.count {
      let argument = arguments[index]
      if argument == "--help" || argument == "-h" {
        return (nil, nil, true)
      }
      if argument == "--repo" {
        guard index + 1 < arguments.count else {
          return (nil, "--repo requires a path", false)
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
      if argument.hasPrefix("-") {
        return (nil, "unknown argument \(argument)", false)
      }
      positional.append(argument)
      index += 1
    }

    if positional.count > 1 {
      return (nil, "expected at most one repository path", false)
    }
    if repositoryOverride == nil {
      repositoryOverride = positional.first
    }
    if let repositoryOverride {
      let expanded = (repositoryOverride as NSString).expandingTildeInPath
      return (URL(fileURLWithPath: expanded).standardizedFileURL.path, nil, false)
    }

    let fileManager = FileManager.default
    if let inferred = searchAncestors(startingAt: fileManager.currentDirectoryPath) {
      return (inferred, nil, false)
    }

    let executable = arguments.first ?? ""
    if executable.contains("/") {
      let executableURL: URL
      if executable.hasPrefix("/") {
        executableURL = URL(fileURLWithPath: executable)
      } else {
        executableURL = URL(fileURLWithPath: fileManager.currentDirectoryPath).appendingPathComponent(executable)
      }
      let directory = executableURL.resolvingSymlinksInPath().deletingLastPathComponent().path
      if let inferred = searchAncestors(startingAt: directory) {
        return (inferred, nil, false)
      }
    }
    return (nil, "could not infer repository root; pass --repo", false)
  }

  static func printUsage() {
    print("usage: verify-foundation-spec-audit [--repo <repository-root>]")
    print("Verifies the §1–§18 foundation specification-audit DocKit conversion.")
  }

  mutating func run(arguments: [String]) -> Int32 {
    let parsed = Self.parseArguments(arguments)
    guard let repo = parsed.repository else {
      if let error = parsed.error {
        FileHandle.standardError.write(Data("error: \(error)\n".utf8))
      }
      Self.printUsage()
      return parsed.error == nil ? 0 : 2
    }
    let markdownPath = (repo as NSString).appendingPathComponent("tessera-packages/tarwin/docs/spec-audit.md")
    let shardDirectory = (repo as NSString).appendingPathComponent("tessera-packages/tarwin/documentation/spec-audit/foundation")

    let markdownLines: [String]
    do {
      markdownLines = try Self.readLines(markdownPath)
    } catch {
      fail("presence", "cannot read markdown ledger at \(markdownPath): \(error)")
      return 1
    }

    let spans = Self.sectionSpans(markdownLines)
    for number in Self.sectionFiles.keys.sorted() where spans[number] == nil {
      fail("provenance", "§\(number): no markdown heading found")
    }

    var levelCensus = [0: 0, 1: 0, 2: 0]
    var totalNodes = 0
    var totalLines = 0
    var totalContinuationNodes = 0
    var perSection: [Int: SectionCensus] = [:]
    var pageMetadata: [Int: PageMetadata] = [:]

    for number in Self.sectionFiles.keys.sorted() {
      guard let span = spans[number] else {
        continue
      }
      guard let result = checkSection(
        number,
        markdownLines: markdownLines,
        span: span,
        shardDirectory: shardDirectory
      ) else {
        continue
      }
      pageMetadata[number] = result.page
      let nodeCount = result.nodes.count
      let lineCount = result.nodes.reduce(0) { $0 + $1.lines.count }
      let topCount = result.nodes.filter { $0.level == 0 }.count
      perSection[number] = SectionCensus(
        topLevelEntries: topCount,
        payloadLines: lineCount,
        payloadNodes: nodeCount
      )
      totalNodes += nodeCount
      totalLines += lineCount
      for node in result.nodes {
        if let level = node.level {
          levelCensus[level, default: 0] += 1
        }
        if node.continuationLevel != nil {
          totalContinuationNodes += 1
        }
      }
    }

    checkShardIndex(shardDirectory: shardDirectory, pageMetadata: pageMetadata)
    checkAttributeCensuses(
      shardDirectory: shardDirectory,
      levelCensus: levelCensus,
      totalNodes: totalNodes,
      totalContinuationNodes: totalContinuationNodes
    )
    checkVerificationPage(
      shardDirectory: shardDirectory,
      levelCensus: levelCensus,
      totalNodes: totalNodes,
      totalLines: totalLines,
      totalContinuationNodes: totalContinuationNodes,
      perSection: perSection
    )
    checkFlatNodeCensus(shardDirectory: shardDirectory)

    if !failures.isEmpty {
      print("\n\(failures.count) check failure(s)")
      return 1
    }

    let levelZero = levelCensus[0] ?? 0
    let levelOne = levelCensus[1] ?? 0
    let levelTwo = levelCensus[2] ?? 0
    print(
      "all checks pass: \(totalNodes) payload nodes, \(totalLines) nonblank payload lines, "
        + "list-level census \(levelZero)/\(levelOne)/\(levelTwo), "
        + "continuation census \(totalContinuationNodes), "
        + "typed list census \(typedCensusSummary[1] ?? 0)/\(typedCensusSummary[2] ?? 0)/\(typedCensusSummary[3] ?? 0), "
        + "node-provenance census \(nodeIndexSummaryCount)/\(nodeSourceSummaryCount), "
        + "flat-node census \(flatPages) pages/\(flatNodes) nodes"
    )
    return 0
  }

  // These are set by `checkFlatNodeCensus` for the success summary. Keeping
  // them as verifier state avoids threading two incidental counters through
  // every independent scan.
  var flatPages = 0
  var flatNodes = 0
  var typedCensusSummary = [1: 0, 2: 0, 3: 0]
  var nodeIndexSummaryCount = 0
  var nodeSourceSummaryCount = 0

  mutating func checkShardIndex(shardDirectory: String, pageMetadata: [Int: PageMetadata]) {
    let indexPath = (shardDirectory as NSString).appendingPathComponent("FoundationSpecAuditIndex.swift")
    guard FileManager.default.fileExists(atPath: indexPath) else {
      fail("shard-index", "FoundationSpecAuditIndex.swift missing")
      return
    }
    do {
      let indexText = try Self.readText(indexPath)
      for (number, metadata) in pageMetadata.sorted(by: { $0.key < $1.key }) {
        guard let title = metadata.title, let path = metadata.path else {
          continue
        }
        let destination = "destination: \"doc:\(path)\""
        if indexText.components(separatedBy: destination).count - 1 != 1 {
          fail("shard-index", "§\(number): index destination doc:\(path) count != 1")
        }
        let wantedLinkText = "\(title). DocKit path `\(path)`."
        if indexText.components(separatedBy: wantedLinkText).count - 1 != 1 {
          fail(
            "shard-index",
            "§\(number): index visible link text \(Self.debug(wantedLinkText)) count != 1"
          )
        }
      }
      let verificationDestination = "destination: \"doc:tarwin/spec-audit/foundation/conversion-verification\""
      if indexText.components(separatedBy: verificationDestination).count - 1 != 1 {
        fail("shard-index", "conversion-verification index destination count != 1")
      }
    } catch {
      fail("shard-index", "cannot read FoundationSpecAuditIndex.swift: \(error)")
    }
  }

  mutating func checkAttributeCensuses(
    shardDirectory: String,
    levelCensus: [Int: Int],
    totalNodes: Int,
    totalContinuationNodes: Int
  ) {
    var attributeCensus = [0: 0, 1: 0, 2: 0]
    var typedCensus = [1: 0, 2: 0, 3: 0]
    var continuationCount = 0
    var nodeIndexCount = 0
    var nodeSourceCount = 0

    for number in Self.sectionFiles.keys.sorted() {
      guard let filename = Self.sectionFiles[number] else {
        continue
      }
      let path = (shardDirectory as NSString).appendingPathComponent(filename)
      guard let text = try? Self.readText(path) else {
        continue
      }
      for match in Self.listLevelExpression.matches(in: text) {
        if let valueText = Self.capture(match, 1, in: text), let value = Int(valueText) {
          attributeCensus[value, default: 0] += 1
        }
      }
      for match in Self.typedListExpression.matches(in: text) {
        if let valueText = Self.capture(match, 1, in: text), let value = Int(valueText) {
          typedCensus[value, default: 0] += 1
        }
      }
      continuationCount += Self.continuationLevelExpression.matches(in: text).count
      nodeIndexCount += Self.nodeIndexCountExpression.matches(in: text).count
      nodeSourceCount += Self.nodeSourceCountExpression.matches(in: text).count
    }

    typedCensusSummary = typedCensus
    nodeIndexSummaryCount = nodeIndexCount
    nodeSourceSummaryCount = nodeSourceCount

    if continuationCount != totalContinuationNodes {
      fail(
        "continuation-census",
        "\(continuationCount) audit-continuation-level attributes != \(totalContinuationNodes) parent continuation nodes"
      )
    }
    if nodeIndexCount != totalNodes {
      fail("node-provenance-census", "\(nodeIndexCount) audit-node-index attributes != \(totalNodes) payload nodes")
    }
    if nodeSourceCount != totalNodes {
      fail("node-provenance-census", "\(nodeSourceCount) audit-node-source-lines attributes != \(totalNodes) payload nodes")
    }
    for level in [0, 1, 2] {
      let markdownCount = levelCensus[level] ?? 0
      if (attributeCensus[level] ?? 0) != markdownCount {
        fail(
          "list-level-census",
          "level \(level): \(attributeCensus[level] ?? 0) attributes != \(markdownCount) markdown rows"
        )
      }
      let typedLevel = level + 1
      if (typedCensus[typedLevel] ?? 0) != markdownCount {
        fail(
          "list-level-census",
          "DocKit list level \(typedLevel): \(typedCensus[typedLevel] ?? 0) items != \(markdownCount) markdown rows"
        )
      }
    }
  }

  mutating func checkVerificationPage(
    shardDirectory: String,
    levelCensus: [Int: Int],
    totalNodes: Int,
    totalLines: Int,
    totalContinuationNodes: Int,
    perSection: [Int: SectionCensus]
  ) {
    let verificationPath = (shardDirectory as NSString).appendingPathComponent(
      "FoundationSpecAuditConversionVerification.swift"
    )
    guard FileManager.default.fileExists(atPath: verificationPath) else {
      fail("verification-census", "FoundationSpecAuditConversionVerification.swift missing")
      return
    }
    guard let verificationText = try? Self.readText(verificationPath) else {
      fail("verification-census", "cannot read FoundationSpecAuditConversionVerification.swift")
      return
    }

    if let match = Self.documentedListCensusExpression.firstMatch(in: verificationText) {
      let documented = [
        0: Self.capture(match, 1, in: verificationText).flatMap { Int($0) } ?? -1,
        1: Self.capture(match, 2, in: verificationText).flatMap { Int($0) } ?? -1,
        2: Self.capture(match, 3, in: verificationText).flatMap { Int($0) } ?? -1,
      ]
      for level in [0, 1, 2] where documented[level] != (levelCensus[level] ?? 0) {
        fail(
          "verification-census",
          "documented level \(level) census \(documented[level] ?? -1) != actual \(levelCensus[level] ?? 0)"
        )
      }
    } else {
      fail("verification-census", "list-level census sentence missing from verification page")
    }

    if let documentedPairs = Self.integerCapture(Self.documentedNodePairsExpression, in: verificationText) {
      if documentedPairs != totalNodes {
        fail("verification-census", "documented node-provenance pairs \(documentedPairs) != actual \(totalNodes)")
      }
    } else {
      fail("verification-census", "node-provenance census sentence missing from verification page")
    }

    if let documentedContinuations = Self.integerCapture(Self.documentedContinuationCensusExpression, in: verificationText) {
      if documentedContinuations != totalContinuationNodes {
        fail(
          "verification-census",
          "documented continuation attributes \(documentedContinuations) != actual \(totalContinuationNodes)"
        )
      }
    } else {
      fail("verification-census", "continuation census sentence missing from verification page")
    }

    if let match = Self.documentedPayloadTotalsExpression.firstMatch(in: verificationText) {
      let documentedNodes = Self.capture(match, 1, in: verificationText).flatMap { Int($0) } ?? -1
      let documentedLinesText = Self.capture(match, 2, in: verificationText)?.replacingOccurrences(of: ",", with: "") ?? ""
      let documentedLines = Int(documentedLinesText) ?? -1
      if documentedNodes != totalNodes {
        fail("verification-census", "documented payload nodes \(documentedNodes) != actual \(totalNodes)")
      }
      if documentedLines != totalLines {
        fail("verification-census", "documented payload lines \(documentedLines) != actual \(totalLines)")
      }
    } else {
      fail("verification-census", "payload totals sentence missing from verification page")
    }

    for (number, census) in perSection.sorted(by: { $0.key < $1.key }) {
      if census.topLevelEntries > 0 {
        let pattern = "§\(number) [^\\n]*: \(census.topLevelEntries) entries, \(Self.commaGrouped(census.payloadLines)) payload lines, \(census.payloadNodes) payload nodes"
        if RegularExpression(pattern).firstMatch(in: verificationText) == nil {
          fail(
            "verification-census",
            "§\(number): documented census row missing or stale (expected \(census.topLevelEntries) entries, \(census.payloadLines) payload lines, \(census.payloadNodes) payload nodes)"
          )
        }
      } else {
        let pattern = "§\(number) [^\\n]*one unbulleted body, \(Self.commaGrouped(census.payloadLines)) payload lines, \(census.payloadNodes) payload node"
        if RegularExpression(pattern).firstMatch(in: verificationText) == nil {
          fail(
            "verification-census",
            "§\(number): documented census row missing or stale (expected one unbulleted body, \(census.payloadLines) payload lines, \(census.payloadNodes) payload node)"
          )
        }
      }
    }
  }

  mutating func checkFlatNodeCensus(shardDirectory: String) {
    flatPages = 0
    flatNodes = 0
    guard let names = try? FileManager.default.contentsOfDirectory(atPath: shardDirectory) else {
      fail("flat-node-census", "cannot list foundation documentation shard")
      return
    }
    for name in names.sorted() where name.hasSuffix(".swift") {
      let path = (shardDirectory as NSString).appendingPathComponent(name)
      guard let text = try? Self.readText(path) else {
        continue
      }
      let pageCount = Self.pageCountExpression.matches(in: text).count
      flatPages += pageCount
      let itemCount = countFlatBuilderItems(text)
      flatNodes += itemCount
      if pageCount != 1 {
        fail("flat-node-census", "\(name): \(pageCount) @DocPage declarations != 1")
      }
      if itemCount == 0 {
        fail("flat-node-census", "\(name): no flat builder items found")
      }
    }

    let verificationPath = (shardDirectory as NSString).appendingPathComponent(
      "FoundationSpecAuditConversionVerification.swift"
    )
    guard let verificationText = try? Self.readText(verificationPath) else {
      return
    }
    guard let match = Self.documentedExtractionCensusExpression.firstMatch(in: verificationText) else {
      fail("flat-node-census", "extraction census sentence missing from verification page")
      return
    }
    let documentedPages = Self.capture(match, 1, in: verificationText).flatMap { Int($0) } ?? -1
    let documentedNodes = Self.capture(match, 2, in: verificationText).flatMap { Int($0) } ?? -1
    if documentedPages != flatPages {
      fail("flat-node-census", "documented extraction pages \(documentedPages) != structural census \(flatPages)")
    }
    if documentedNodes != flatNodes {
      fail("flat-node-census", "documented flat nodes \(documentedNodes) != structural census \(flatNodes)")
    }
  }
}
