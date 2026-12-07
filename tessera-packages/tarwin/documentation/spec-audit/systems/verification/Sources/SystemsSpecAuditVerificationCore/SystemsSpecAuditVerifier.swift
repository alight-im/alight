import Foundation

/// Fidelity checker core for the systems specification-audit conversion.
///
/// This is the reference implementation of the ledger check, node-boundary
/// check, list-structure scan, node-provenance scan, provenance and
/// source-digest scan, shard-index scan, list-level metadata census,
/// node-provenance census, typed-list census, flat-node census and
/// extracted-wire fidelity scan documented
/// in `SystemsSpecAuditConversionVerification.swift`. It preserves
/// the exact transformation contract of the original conversion checker while
/// following the repository rule that tools are Swift packages.
public struct SystemsSpecAuditVerifier {
  /// Create a verifier with no accumulated failures.
  public init() {}

  /// Canonical file names for the seventeen systems audit sections.
  public static let sectionFiles: [Int: String] = [
    19: "Section19DeviceAccessAndKernelSideOfDeviceKitAudit.swift",
    20: "Section20StorageAudit.swift",
    21: "Section21NetworkingAudit.swift",
    22: "Section22GPUAndAcceleratorSupportAudit.swift",
    23: "Section23HypervisorAudit.swift",
    24: "Section24ReferenceVirtualMachineMonitorAudit.swift",
    25: "Section25SecurityAudit.swift",
    26: "Section26PowerAndThermalManagementAudit.swift",
    27: "Section27ProbesAudit.swift",
    28: "Section28ObservabilityAndDebuggingAudit.swift",
    29: "Section29UpdatesAndSoftRebootAudit.swift",
    30: "Section30PanicsWatchdogsAndRecoveryAudit.swift",
    31: "Section31LibTesseraOnTarwinAudit.swift",
    32: "Section32LimitsAudit.swift",
    33: "Section33VersioningAudit.swift",
    34: "Section34ConformanceAndPerformanceAudit.swift",
    35: "Section35DiagnosticsAudit.swift",
  ]

  static let bulletLevels: Set<Int> = [0, 1, 2]
  static let docMarkdownOpeningPrefix = Array("        DocMarkdown(".utf8)
  static let rawStringQuotes = Array("\"\"\"".utf8)
  static let listItemPrefix = Array(".docListItem(".utf8)
  static let attributePrefix = Array(".docAttribute(\"".utf8)
  static let attributeSeparator = Array("\", \"".utf8)

  struct Failure {
    var check: String
    var message: String
  }

  struct MarkdownNode {
    /// Zero-based bullet level for a bullet node, nil for a parent
    /// continuation node and -1 for structurally impossible unbulleted rows.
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
    var listLevelAttributeCounts: [Int: Int] = [:]
    var typedListItemCounts: [Int: Int] = [:]
    var listLevelAttributeOccurrences = 0
    var typedListItemOccurrences = 0
    var continuationAttributeCount = 0
    var nodeIndexAttributeCount = 0
    var nodeSourceLinesAttributeCount = 0
  }

  struct ExtractedPayloadNode {
    var text: String?
    var typedListLevel: Int?
    var attributes: [String: String]
    var wireError: String?
  }

  struct SectionCheckResult {
    var markdownNodes: [MarkdownNode]
    var payloadNodes: [PayloadNode]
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

  /// Human-readable conversion and verification failures accumulated so far.
  ///
  /// Executable companion targets use these summaries rather than depending
  /// on the checker's internal failure representation.
  public var failureSummaries: [String] {
    failures.map { "[\($0.check)] \($0.message)" }
  }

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
    return "tarwin/spec-audit/systems/\(sectionNumber)-\(slug)"
  }

  func isASCIIAlphanumericScalar(_ scalar: UnicodeScalar) -> Bool {
    (scalar.value >= 48 && scalar.value <= 57)
      || (scalar.value >= 97 && scalar.value <= 122)
  }

  /// Escape the two characters that terminate or alter an ordinary Swift
  /// string literal. Generated headings are one line, so newline escaping is
  /// not needed; any other Unicode scalar remains exact source text.
  func swiftStringLiteralContent(_ value: String) -> String {
    var escaped = ""
    for character in value {
      if character == "\\" {
        escaped += "\\\\"
      } else if character == "\"" {
        escaped += "\\\""
      } else {
        escaped.append(character)
      }
    }
    return escaped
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
      if !list.isEmpty {
        for part in list.split(separator: ",", omittingEmptySubsequences: false) {
          guard let section = Int(part) else {
            malformed = true
            break
          }
          sections.append(section)
        }
      }
      if malformed {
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
    var census: [String: [Int]] = [
      "mechanism": [],
      "partial": [],
      "gap": [],
    ]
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
    guard let mechanism = census["mechanism"],
          let partial = census["partial"],
          let gap = census["gap"] else { return nil }
    return "In this conversion the systems ledger has "
      + "\(englishNumber(mechanism.count)) Mechanism \(sectionNoun(mechanism.count))\(parenthesisedSectionList(mechanism)), "
      + "\(englishNumber(partial.count)) Partial \(sectionNoun(partial.count)) and "
      + "\(englishNumber(gap.count)) Gap \(sectionNoun(gap.count))\(parenthesisedSectionList(gap))."
  }

  func englishNumber(_ value: Int) -> String {
    let words = [
      "zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine",
      "ten", "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen",
    ]
    guard value >= 0, value < words.count else { return String(value) }
    return words[value]
  }

  func sectionNoun(_ count: Int) -> String {
    count == 1 ? "section" : "sections"
  }

  func parenthesisedSectionList(_ sections: [Int]) -> String {
    sections.isEmpty ? "" : " (\(sectionList(sections)))"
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
          fail("node-boundary", "unsupported systems ledger bullet nesting: \(debug(line))")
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
        // There are no unbulleted informative bodies in this shard. Mark the
        // row with impossible level -1 so comparison fails even when a bad
        // conversion made the same mistake.
        if current == nil || current?.level != -1 {
          fail("node-boundary", "unbulleted systems ledger line outside a bullet: \(debug(line))")
          startNode(level: -1, continuationLevel: nil, lines: [line], bullet: nil, sourceLine: sourceLine)
        } else {
          current?.lines.append(line)
          current?.sourceEnd = sourceLine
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

  /// Locate the inclusive one-based markdown spans of systems sections §19–§35.
  /// A span starts at its `### §N` heading and ends at the final nonblank row
  /// before the next section heading.
  public func sectionSpans(_ markdownLines: [String]) -> [Int: (start: Int, end: Int)] {
    var heads: [(number: Int, lineIndex: Int)] = []
    for (index, line) in markdownLines.enumerated() {
      if let number = sectionHeadingNumber(line) {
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

  func sectionHeadingNumber(_ line: String) -> Int? {
    guard line.hasPrefix("### §") else { return nil }
    let rest = line.dropFirst("### §".count)
    var digits = ""
    for character in rest {
      if character == " " {
        break
      }
      guard character.isASCII, character.isNumber else { return nil }
      digits.append(character)
    }
    guard !digits.isEmpty, digits.count < rest.count else { return nil }
    return Int(digits)
  }

  /// Parse the title and status fields of a systems ledger section heading.
  func sectionHeadingParts(_ heading: String) -> (titlePart: String, status: String)? {
    guard let headingMatch = firstMatch(pattern: ##"^### §[0-9]+ (.*) — ([A-Za-z]+)$"##, in: heading) else {
      return nil
    }
    return (
      titlePart: capture(headingMatch, 1, in: heading),
      status: capture(headingMatch, 2, in: heading)
    )
  }

  /// Extract every `DocMarkdown` payload block and its structural and provenance metadata.
  ///
  /// The conversion corpus is large enough that compiling several regular
  /// expressions for every payload node dominated verification. This scanner
  /// recognises exactly the flat source shape those expressions matched, but
  /// walks the UTF-8 bytes once and parses each modifier as it is consumed.
  func extractSwiftBlocks(_ text: String) -> [PayloadNode] {
    let bytes = Array(text.utf8)
    var blocks: [PayloadNode] = []
    var searchOffset = 0

    while let opening = findDocMarkdownOpening(in: bytes, from: searchOffset) {
      let contentStart = opening.contentStart
      let closing = opening.closing
      var closeLineStart: Int?
      var afterClosing: Int?
      var lineStart = contentStart
      while lineStart < bytes.count {
        let lineEnd = byteLineEnd(in: bytes, from: lineStart)
        var delimiterStart = lineStart
        while delimiterStart < lineEnd
          && (bytes[delimiterStart] == UInt8(ascii: " ") || bytes[delimiterStart] == UInt8(ascii: "\t")) {
          delimiterStart += 1
        }
        if hasBytes(closing, in: bytes, at: delimiterStart),
           delimiterStart + closing.count == lineEnd {
          closeLineStart = lineStart
          afterClosing = delimiterStart + closing.count
          break
        }
        guard lineEnd < bytes.count else { break }
        lineStart = lineEnd + 1
      }

      guard let closeLineStart, let afterClosing, closeLineStart > contentStart else {
        searchOffset = opening.markerStart + 1
        continue
      }

      let contentEnd = closeLineStart - 1
      let content = String(decoding: bytes[contentStart..<contentEnd], as: UTF8.self)
      let lines = content.components(separatedBy: "\n").map { line in
        line.hasPrefix("        ") ? String(line.dropFirst(8)) : line
      }

      var level: Int?
      var typedLevel: Int?
      var continuationLevel: Int?
      var nodeIndex: Int?
      var sourceStart: Int?
      var sourceEnd: Int?
      var listLevelAttributeCounts: [Int: Int] = [:]
      var typedListItemCounts: [Int: Int] = [:]
      var listLevelAttributeOccurrences = 0
      var typedListItemOccurrences = 0
      var continuationAttributeCount = 0
      var nodeIndexAttributeCount = 0
      var nodeSourceLinesAttributeCount = 0
      var modifierEnd = afterClosing

      while modifierEnd < bytes.count, bytes[modifierEnd] == UInt8(ascii: "\n") {
        let modifierLineStart = modifierEnd + 1
        let modifierLineEnd = byteLineEnd(in: bytes, from: modifierLineStart)
        if let listItem = parseListItemModifier(bytes, start: modifierLineStart, end: modifierLineEnd) {
          typedListItemOccurrences += 1
          if listItem.text.hasPrefix("level: ") {
            let value = listItem.text.dropFirst("level: ".count)
            if !value.isEmpty,
               value.utf8.allSatisfy({ $0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9") }),
               let parsedLevel = Int(value) {
              typedListItemCounts[parsedLevel, default: 0] += 1
              if typedLevel == nil {
                typedLevel = parsedLevel
              }
            }
          }
          modifierEnd = modifierLineStart + listItem.length
          continue
        }
        if let attribute = parseAttributeModifier(bytes, start: modifierLineStart, end: modifierLineEnd) {
          switch attribute.name {
          case "audit-list-level":
            listLevelAttributeOccurrences += 1
            if attribute.value.utf8.count == 1,
               attribute.value.utf8.allSatisfy({ $0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9") }),
               let parsedLevel = Int(attribute.value) {
              listLevelAttributeCounts[parsedLevel, default: 0] += 1
              if level == nil {
                level = parsedLevel
              }
            }
          case "audit-continuation-level":
            continuationAttributeCount += 1
            if attribute.value.utf8.count == 1,
               attribute.value.utf8.allSatisfy({ $0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9") }) {
              if continuationLevel == nil {
                continuationLevel = Int(attribute.value)
              }
            }
          case "audit-node-index":
            nodeIndexAttributeCount += 1
            if !attribute.value.isEmpty,
               attribute.value.utf8.allSatisfy({ $0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9") }) {
              if nodeIndex == nil {
                nodeIndex = Int(attribute.value)
              }
            }
          case "audit-node-source-lines":
            nodeSourceLinesAttributeCount += 1
            let parts = attribute.value.split(separator: "-", omittingEmptySubsequences: false)
            if parts.count == 2,
               let start = Int(parts[0]),
               let end = Int(parts[1]),
               parts[0].utf8.allSatisfy({ $0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9") }),
               parts[1].utf8.allSatisfy({ $0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9") }) {
              if sourceStart == nil, sourceEnd == nil {
                sourceStart = start
                sourceEnd = end
              }
            }
          default:
            break
          }
          modifierEnd = modifierLineStart + attribute.length
          continue
        }
        break
      }

      blocks.append(PayloadNode(
        level: level,
        typedListLevel: typedLevel,
        continuationLevel: continuationLevel,
        nodeIndex: nodeIndex,
        sourceStart: sourceStart,
        sourceEnd: sourceEnd,
        lines: lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty },
        listLevelAttributeCounts: listLevelAttributeCounts,
        typedListItemCounts: typedListItemCounts,
        listLevelAttributeOccurrences: listLevelAttributeOccurrences,
        typedListItemOccurrences: typedListItemOccurrences,
        continuationAttributeCount: continuationAttributeCount,
        nodeIndexAttributeCount: nodeIndexAttributeCount,
        nodeSourceLinesAttributeCount: nodeSourceLinesAttributeCount
      ))
      searchOffset = max(modifierEnd, afterClosing)
    }
    return blocks
  }

  func byteLineEnd(in bytes: [UInt8], from start: Int) -> Int {
    var position = start
    while position < bytes.count, bytes[position] != UInt8(ascii: "\n") {
      position += 1
    }
    return position
  }

  func hasBytes(_ needle: [UInt8], in bytes: [UInt8], at index: Int) -> Bool {
    guard index >= 0, index + needle.count <= bytes.count else { return false }
    for offset in needle.indices where bytes[index + offset] != needle[offset] {
      return false
    }
    return true
  }

  func findBytes(_ needle: [UInt8], in bytes: [UInt8], from start: Int) -> Int? {
    guard !needle.isEmpty, start >= 0, start + needle.count <= bytes.count else { return nil }
    var position = start
    while position + needle.count <= bytes.count {
      if bytes[position] == needle[0], hasBytes(needle, in: bytes, at: position) {
        return position
      }
      position += 1
    }
    return nil
  }

  /// Find the next canonical `DocMarkdown` raw-string opening. The conversion
  /// normally uses one raw-string pound, but the renderer widens the delimiter
  /// when ledger payload itself contains a closing delimiter. Extraction must
  /// therefore recognise the matching width rather than hard-coding `#\"\"\"`.
  func findDocMarkdownOpening(
    in bytes: [UInt8],
    from start: Int
  ) -> (markerStart: Int, contentStart: Int, closing: [UInt8])? {
    let prefix = Self.docMarkdownOpeningPrefix
    var searchOffset = start
    while let markerStart = findBytes(prefix, in: bytes, from: searchOffset) {
      guard markerStart == 0 || bytes[markerStart - 1] == UInt8(ascii: "\n") else {
        searchOffset = markerStart + 1
        continue
      }

      var position = markerStart + prefix.count
      var poundCount = 0
      while position < bytes.count, bytes[position] == UInt8(ascii: "#") {
        poundCount += 1
        position += 1
      }
      guard poundCount > 0,
            hasBytes(Self.rawStringQuotes, in: bytes, at: position) else {
        searchOffset = markerStart + 1
        continue
      }
      let openingEnd = position + Self.rawStringQuotes.count
      guard openingEnd < bytes.count, bytes[openingEnd] == UInt8(ascii: "\n") else {
        searchOffset = markerStart + 1
        continue
      }

      var closing = Self.rawStringQuotes
      for _ in 0..<poundCount {
        closing.append(UInt8(ascii: "#"))
      }
      closing.append(UInt8(ascii: ")"))
      return (markerStart: markerStart, contentStart: openingEnd + 1, closing: closing)
    }
    return nil
  }

  func parseListItemModifier(
    _ bytes: [UInt8],
    start: Int,
    end: Int
  ) -> (text: String, length: Int)? {
    var position = start
    while position < end
      && (bytes[position] == UInt8(ascii: " ") || bytes[position] == UInt8(ascii: "\t")) {
      position += 1
    }
    let prefix = Self.listItemPrefix
    guard hasBytes(prefix, in: bytes, at: position) else { return nil }
    position += prefix.count
    let textStart = position
    while position < end, bytes[position] != UInt8(ascii: ")") {
      position += 1
    }
    guard position < end else { return nil }
    return (
      text: String(decoding: bytes[textStart..<position], as: UTF8.self),
      length: position + 1 - start
    )
  }

  func parseAttributeModifier(
    _ bytes: [UInt8],
    start: Int,
    end: Int
  ) -> (name: String, value: String, length: Int)? {
    var position = start
    while position < end
      && (bytes[position] == UInt8(ascii: " ") || bytes[position] == UInt8(ascii: "\t")) {
      position += 1
    }
    let prefix = Self.attributePrefix
    guard hasBytes(prefix, in: bytes, at: position) else { return nil }
    position += prefix.count

    let nameStart = position
    while position < end, bytes[position] != UInt8(ascii: "\"") {
      position += 1
    }
    guard position > nameStart, position < end else { return nil }
    let name = String(decoding: bytes[nameStart..<position], as: UTF8.self)

    let separator = Self.attributeSeparator
    guard hasBytes(separator, in: bytes, at: position) else { return nil }
    position += separator.count

    let valueStart = position
    while position < end, bytes[position] != UInt8(ascii: "\"") {
      position += 1
    }
    guard position + 1 < end else { return nil }
    let value = String(decoding: bytes[valueStart..<position], as: UTF8.self)
    guard bytes[position] == UInt8(ascii: "\""), bytes[position + 1] == UInt8(ascii: ")") else { return nil }
    return (name: name, value: value, length: position + 2 - start)
  }

  func hasVisibleSubstituteBulletMarker(_ line: String) -> Bool {
    var index = line.startIndex
    while index < line.endIndex, line[index].isWhitespace {
      index = line.index(after: index)
    }
    guard index < line.endIndex else { return false }
    guard line[index] == "•" || line[index] == "◦" || line[index] == "▪" else { return false }
    let afterMarker = line.index(after: index)
    return afterMarker < line.endIndex && line[afterMarker] == " "
  }

  /// Return the narrowest Swift raw-string delimiter width that cannot occur
  /// as a closing delimiter inside any payload line. The scan is deliberately
  /// conservative: a delimiter sequence need not be at the start of a line to
  /// widen the generated delimiter, so later Swift grammar clarifications
  /// cannot make embedded delimiter text ambiguous.
  func rawStringPoundCount(lines: [String]) -> Int {
    var maximumPounds = 0
    let quote = UInt8(ascii: "\"")
    let pound = UInt8(ascii: "#")
    for line in lines {
      var line = line
      line.withUTF8 { bytes in
        var index = 0
        while index + 2 < bytes.count {
          if bytes[index] == quote, bytes[index + 1] == quote, bytes[index + 2] == quote {
            var poundIndex = index + 3
            var pounds = 0
            while poundIndex < bytes.count, bytes[poundIndex] == pound {
              pounds += 1
              poundIndex += 1
            }
            maximumPounds = max(maximumPounds, pounds)
          }
          index += 1
        }
      }
    }
    return maximumPounds + 1
  }

  /// Render one section page in the shard's canonical generated form.
  ///
  /// The renderer uses the same markdown transformation as the fidelity
  /// checker, so regeneration cannot use a different interpretation of list
  /// structure, continuation indentation or source provenance. The exact
  /// scaffolding remains deterministic generated output; the verifier's
  /// fidelity contract still compares payload content rather than requiring a
  /// byte-for-byte scaffolding match.
  public mutating func renderSectionPage(
    _ number: Int,
    markdownLines: [String],
    span: (start: Int, end: Int)
  ) -> String? {
    guard let fileName = Self.sectionFiles[number] else { return nil }
    let (start, end) = span
    guard start >= 1, end >= start, end <= markdownLines.count else {
      fail("render", "§\(number): invalid source span \(start)-\(end)")
      return nil
    }

    let heading = markdownLines[start - 1]
    guard let headingParts = sectionHeadingParts(heading) else {
      fail("render", "§\(number): unparseable markdown heading \(debug(heading))")
      return nil
    }
    let titlePart = headingParts.titlePart
    let status = headingParts.status
    let body = Array(markdownLines[start..<end])
    let nodes = transformBody(body, firstSourceLine: start + 1)
    for node in nodes where node.level == -1 {
      fail("render", "§\(number): cannot render structurally invalid unbulleted ledger rows")
    }

    let digest = sourceSpanDigest(markdownLines: markdownLines, start: start, end: end)
    let enumName = String(fileName.dropLast(".swift".count))
    let title = "§\(number) \(titlePart) — \(status)"
    let escapedTitle = swiftStringLiteralContent(title)
    let escapedStatus = swiftStringLiteralContent(status)
    let path = canonicalDocPath(sectionNumber: number, titlePart: titlePart)
    let lowerStatus = status.lowercased()

    var output = [
      "import DocKit",
      "",
      "/// Specification audit for §\(number), \(titlePart). Status: \(status).",
      "///",
      "/// Converted at full fidelity from `tessera-packages/tarwin/docs/spec-audit.md` lines \(start)–\(end).",
      "/// The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end.",
      "@DocPage(title: \"\(escapedTitle)\", path: \"\(path)\")",
      "enum \(enumName) {",
      "    static let content: [DocNode] = DocContentBuilder.build {",
      "        DocText(\"Status: \(escapedStatus)\")",
      "            .docAttribute(\"audit-status\", \"\(lowerStatus)\")",
      "",
      "        DocText(#\"\"\"",
      "        This page preserves every requirement audit, mechanism, partial-mechanism and gap assessment, evidence citation and unresolved gap from the markdown ledger. The original audit-entry order, hard-wrapped evidence lines and list nesting are preserved. Ledger prose is carried in DocKit markdown nodes, so inline code spans, emphasis and links remain exact markdown rather than being flattened or stripped. Markdown list markers are represented as typed DocKit list levels rather than substitute visible glyphs; parent continuation indentation is structural metadata rather than whitespace that extraction can normalise away. Every payload node carries one-based `audit-node-index` and exact `audit-node-source-lines` provenance metadata. Source span: `tessera-packages/tarwin/docs/spec-audit.md` lines \(start)–\(end). The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end; this conversion does not delete or rewrite it.",
      "        \"\"\"#)",
      "            .docAttribute(\"audit-source-path\", \"tessera-packages/tarwin/docs/spec-audit.md\")",
      "            .docAttribute(\"audit-source-lines\", \"\(start)-\(end)\")",
      "            .docAttribute(\"audit-source-sha256\", \"\(digest)\")",
      "",
      "        DocText(\"Requirement and evidence ledger\").docHeading(1).tocID(\"requirement-and-evidence-ledger\")",
      "",
    ]

    for (index, node) in nodes.enumerated() {
      let pounds = String(repeating: "#", count: rawStringPoundCount(lines: node.lines))
      output.append("        DocMarkdown(\(pounds)\"\"\"")
      for line in node.lines {
        output.append("        " + line)
      }
      output.append("        \"\"\"\(pounds))")
      if let level = node.level {
        output.append("            .docListItem(level: \(level + 1))")
        output.append("            .docAttribute(\"audit-list-level\", \"\(level)\")")
      } else if let continuationLevel = node.continuationLevel {
        output.append("            .docAttribute(\"audit-continuation-level\", \"\(continuationLevel)\")")
      }
      output.append("            .docAttribute(\"audit-node-index\", \"\(index + 1)\")")
      output.append("            .docAttribute(\"audit-node-source-lines\", \"\(node.sourceStart)-\(node.sourceEnd)\")")
      output.append("")
    }

    output.append("    }")
    output.append("}")
    return output.joined(separator: "\n") + "\n"
  }

  /// Render the systems shard index in its canonical generated form.
  ///
  /// The fixed prose is part of the shard contract. Section titles, statuses,
  /// canonical paths, catalogue links and the machine-readable status census
  /// are derived from the same markdown headings as the section pages, so a
  /// rolling-ledger status fold cannot leave the shard index behind.
  mutating func renderShardIndex(
    markdownLines: [String],
    spans: [Int: (start: Int, end: Int)]
  ) -> String? {
    var sections: [(number: Int, titlePart: String, status: String, path: String)] = []
    var statusCensus: [String: [Int]] = [
      "mechanism": [],
      "partial": [],
      "gap": [],
    ]

    for number in Self.sectionFiles.keys.sorted() {
      guard let span = spans[number] else {
        fail("render-index", "§\(number): no markdown heading found")
        return nil
      }
      let (start, end) = span
      guard start >= 1, end >= start, end <= markdownLines.count else {
        fail("render-index", "§\(number): invalid source span \(start)-\(end)")
        return nil
      }
      let heading = markdownLines[start - 1]
      guard let headingParts = sectionHeadingParts(heading) else {
        fail("render-index", "§\(number): unparseable markdown heading \(debug(heading))")
        return nil
      }
      let path = canonicalDocPath(sectionNumber: number, titlePart: headingParts.titlePart)
      sections.append((
        number: number,
        titlePart: headingParts.titlePart,
        status: headingParts.status,
        path: path
      ))
      statusCensus[headingParts.status.lowercased(), default: []].append(number)
    }

    guard let statusSummary = expectedStatusSummary(statusCensus) else {
      fail("render-index", "status census lacks mechanism, partial or gap metadata")
      return nil
    }
    let mechanismSections = (statusCensus["mechanism"] ?? []).map { String($0) }.joined(separator: ",")
    let partialSections = (statusCensus["partial"] ?? []).map { String($0) }.joined(separator: ",")
    let gapSections = (statusCensus["gap"] ?? []).map { String($0) }.joined(separator: ",")

    var output = [
      "import DocKit",
      "",
      "/// Index of the systems portion of the Tarwin specification audit.",
      "///",
      "/// This shard index is local to the §19–§35 conversion; the central documentation index is owned separately.",
      "/// Section statuses, catalogue links and status census metadata are regenerated mechanically by `convert-systems-spec-audit`.",
      "@DocPage(title: \"Tarwin specification audit — systems\", path: \"tarwin/spec-audit/systems\")",
      "enum SystemsSpecAuditIndex {",
      "    static let content: [DocNode] = DocContentBuilder.build {",
      "        DocText(#\"\"\"",
      "        This index covers the system-service sections of the rolling specification audit: device access, storage, networking, GPU and accelerator support, virtualization, security, power, observability, update and recovery, LibTessera, limits, versioning, conformance and diagnostics. Each page preserves the source ledger entry order, hard-wrapped evidence lines, list nesting, mechanism, partial or gap status, evidence citations and every unresolved gap. The seventeen section catalogue entries below are validated DocKit links whose visible text retains the exact section title, status and canonical path.",
      "        \"\"\"#)",
      "",
      "        DocText(\"Conversion contract\").docHeading(1).tocID(\"conversion-contract\")",
      "",
      "        DocText(#\"\"\"",
      "        Each of §19–§35 is one page. The page title carries the source section title and status; a separate leading status node keeps that state visible before the fidelity note. The ledger body then follows in source order. No requirement audit, mechanism assessment, partial-mechanism assessment, gap assessment, evidence citation or unresolved gap is summarised, reordered or omitted.",
      "        \"\"\"#)",
      "",
      "        DocText(#\"\"\"",
      "        The conversion invariant is line exact after only the structural flat-DocKit transformations documented on every page: markdown list indentation and dash markers become typed DocKit list levels, and parent-continuation indentation becomes `audit-continuation-level` metadata, while every inline code span, emphasis delimiter, link label and link target remains exact markdown source inside `DocMarkdown` nodes. Hard-wrapped evidence lines and uninterrupted continuation indentation are retained inside the nodes; blank markdown lines remain layout separators rather than content.",
      "        \"\"\"#)",
      "",
      "        DocText(#\"\"\"",
      "        A refresh of this shard is complete only when every nonblank transformed ledger line equals the corresponding payload line exactly and in order for all seventeen pages, every ledger bullet carries the correct typed DocKit list level and every page parses as Swift. The leading status node of every audit page carries machine-readable `audit-status` metadata, the fidelity note carries exact source-span metadata and an `audit-source-sha256` digest, every ledger bullet carries zero-based `audit-list-level` metadata beside its one-based typed DocKit list level, and every payload node carries one-based `audit-node-index` and exact `audit-node-source-lines` provenance metadata. This contract is deliberately mechanical so later audit folds can be checked without reinterpreting the evidence ledger.",
      "        \"\"\"#)",
      "",
      "        DocText(\"Reading the ledger\").docHeading(1).tocID(\"reading-the-ledger\")",
      "",
      "        DocText(#\"\"\"",
      "        \(statusSummary) A Mechanism status is not release acceptance: it means the section's rules exist as package code with host tests, while no linked kernel runs them on a target.",
      "        \"\"\"#)",
      "            .docAttribute(\"audit-mechanism-sections\", \"\(mechanismSections)\")",
      "            .docAttribute(\"audit-partial-sections\", \"\(partialSections)\")",
      "            .docAttribute(\"audit-gap-sections\", \"\(gapSections)\")",
      "",
      "        DocText(#\"\"\"",
      "        Within each page every source bullet starts a `DocMarkdown` payload node in source scan order. Top-level audit entries have zero-based audit level `0` and typed DocKit list level `1`; first-level and second-level nested rows use audit levels `1` and `2` with typed list levels `2` and `3`. When a parent bullet resumes after nested rows, that resumed continuation block is a separate unlisted markdown node carrying `audit-continuation-level` metadata, so its parent relationship remains structural evidence without being misread as a new list item or normalised away as whitespace. Every one-based `audit-node-index` follows that source scan order and every `audit-node-source-lines` span points back to the bounding rolling-ledger lines, including continuation blocks. A `Gap` statement remains unresolved unless the same or a later ledger entry explicitly records its closure or supersedes the earlier assessment.",
      "        \"\"\"#)",
      "",
      "        DocText(\"Audit pages\").docHeading(1).tocID(\"audit-pages\")",
      "",
    ]

    for section in sections {
      let linkTitle = "§\(section.number) \(section.titlePart) — \(section.status). DocKit path `\(section.path)`."
      output.append("        DocLink(")
      output.append("            title: \"\(swiftStringLiteralContent(linkTitle))\",")
      output.append("            destination: \"doc:\(section.path)\"")
      output.append("        )")
      output.append("")
    }

    output.append(contentsOf: [
      "        DocText(\"Conversion verification\").docHeading(1).tocID(\"conversion-verification\")",
      "",
      "        DocLink(",
      "            title: \"Tarwin systems specification audit verification. DocKit path `tarwin/spec-audit/systems/conversion-verification`.\",",
      "            destination: \"doc:tarwin/spec-audit/systems/conversion-verification\"",
      "        )",
      "",
      "    }",
      "}",
    ])
    return output.joined(separator: "\n") + "\n"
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
      if let first = node.lines.first, hasVisibleSubstituteBulletMarker(first) {
        fail("list-structure", "§\(number) node \(index): visible substitute bullet residue: \(debug(first))")
      }
      if let level = node.level, !Self.bulletLevels.contains(level) {
        fail("list-structure", "§\(number) node \(index): unsupported audit-list-level \(level)")
      }
      if node.level == nil && node.continuationLevel == nil {
        fail("list-structure", "§\(number) node \(index): continuation node lacks audit-continuation-level metadata")
      }
      if node.level != nil && node.continuationLevel != nil {
        fail("list-structure", "§\(number) node \(index): bullet node unexpectedly carries continuation metadata")
      }

      if let level = node.level {
        let typedLevel = level + 1
        if node.typedListItemOccurrences != 1 || (node.typedListItemCounts[typedLevel] ?? 0) != 1 {
          fail(
            "list-structure",
            "§\(number) node \(index): typed list items \(node.typedListItemOccurrences), correct level entries \(node.typedListItemCounts[typedLevel] ?? 0) != exactly one level \(typedLevel) item"
          )
        }
        if node.listLevelAttributeOccurrences != 1 || (node.listLevelAttributeCounts[level] ?? 0) != 1 {
          fail(
            "list-structure",
            "§\(number) node \(index): audit-list-level attributes \(node.listLevelAttributeOccurrences), correct level entries \(node.listLevelAttributeCounts[level] ?? 0) != exactly one level \(level) attribute"
          )
        }
        if node.continuationAttributeCount != 0 {
          fail("list-structure", "§\(number) node \(index): bullet node carries \(node.continuationAttributeCount) continuation attributes")
        }
      } else {
        if node.typedListItemOccurrences != 0 {
          fail("list-structure", "§\(number) node \(index): continuation node carries \(node.typedListItemOccurrences) typed list items")
        }
        if node.listLevelAttributeOccurrences != 0 {
          fail("list-structure", "§\(number) node \(index): continuation node carries \(node.listLevelAttributeOccurrences) audit-list-level attributes")
        }
        if node.continuationAttributeCount != 1 {
          fail("list-structure", "§\(number) node \(index): continuation attribute count \(node.continuationAttributeCount) != 1")
        }
      }
      if node.nodeIndexAttributeCount != 1 {
        fail("node-provenance", "§\(number) node \(index): audit-node-index attribute count \(node.nodeIndexAttributeCount) != 1")
      }
      if node.nodeSourceLinesAttributeCount != 1 {
        fail("node-provenance", "§\(number) node \(index): audit-node-source-lines attribute count \(node.nodeSourceLinesAttributeCount) != 1")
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
    guard let headingParts = sectionHeadingParts(heading) else {
      fail("provenance", "§\(number): unparseable markdown heading \(debug(heading))")
      return SectionCheckResult(markdownNodes: markdownNodes, payloadNodes: payload, title: nil, docPath: nil, status: nil)
    }
    let titlePart = headingParts.titlePart
    let status = headingParts.status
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
      payloadNodes: payload,
      title: pageMatch.map { capture($0, 1, in: text) },
      docPath: pageMatch.map { capture($0, 2, in: text) },
      status: status
    )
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
      var position = index
      for byte in literal.utf8 {
        guard position < bytes.count, bytes[position] == byte else { return false }
        position += 1
      }
      return true
    }

    func findLiteral(_ literal: String, from index: Int) -> Int? {
      let literalLength = literal.utf8.count
      guard literalLength > 0, index < bytes.count else { return nil }
      var position = index
      while position + literalLength <= bytes.count {
        if hasLiteral(literal, at: position) {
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
            Array(path.prefix(3)) == ["tarwin", "spec-audit", "systems"] else { continue }
      extractedPageCount += 1
      if let nodes = unit["nodes"] as? [Any] {
        extractedFlatNodeCount += nodes.count
      } else {
        fail("extracted-bundle", "extracted page \(path.joined(separator: "/")) lacks a nodes array")
      }
    }
    if let expectedFlatPages, extractedPageCount != expectedFlatPages {
      fail("extracted-bundle", "extracted systems page count \(extractedPageCount) != structural census \(expectedFlatPages)")
    }
    if let expectedFlatNodes, extractedFlatNodeCount != expectedFlatNodes {
      fail("extracted-bundle", "extracted systems flat-node count \(extractedFlatNodeCount) != structural census \(expectedFlatNodes)")
    }

    var totalNodes = 0
    for number in Self.sectionFiles.keys.sorted() {
      guard let span = spans[number] else { continue }
      let (start, end) = span
      let heading = markdownLines[start - 1]
      guard let headingParts = sectionHeadingParts(heading) else {
        fail("extracted-bundle", "§\(number): unparseable markdown heading \(debug(heading))")
        continue
      }
      let wantedPath = canonicalDocPath(sectionNumber: number, titlePart: headingParts.titlePart)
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
        } else if extracted.typedListLevel != nil
          || extracted.attributes["audit-list-level"] != nil
          || extracted.attributes["audit-continuation-level"] != nil {
          fail("extracted-bundle", "\(label): structureless payload unexpectedly carries list structure")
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
    let shardDirectory = (repository as NSString).appendingPathComponent("tessera-packages/tarwin/documentation/spec-audit/systems")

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
      var payloadAttributeCensus = [0: 0, 1: 0, 2: 0]
      var payloadTypedCensus = [1: 0, 2: 0, 3: 0]
      var continuationAttributeCount = 0
      var nodeIndexAttributeCount = 0
      var nodeSourceLinesAttributeCount = 0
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
        continuationCount += result.markdownNodes.filter { $0.level == nil }.count
        for node in result.markdownNodes {
          if let level = node.level, Self.bulletLevels.contains(level) {
            levelCensus[level, default: 0] += 1
          }
        }
        for node in result.payloadNodes {
          for (level, count) in node.listLevelAttributeCounts {
            payloadAttributeCensus[level, default: 0] += count
          }
          for (level, count) in node.typedListItemCounts {
            payloadTypedCensus[level, default: 0] += count
          }
          continuationAttributeCount += node.continuationAttributeCount
          nodeIndexAttributeCount += node.nodeIndexAttributeCount
          nodeSourceLinesAttributeCount += node.nodeSourceLinesAttributeCount
        }
      }

      checkShardIndex(
        shardDirectory: shardDirectory,
        pageMetadata: pageMetadata
      )

      let typedCensus = checkListCensuses(
        levelCensus: levelCensus,
        continuationCount: continuationCount,
        totalNodes: totalNodes,
        attributeCensus: payloadAttributeCensus,
        typedCensus: payloadTypedCensus,
        continuationAttributeCount: continuationAttributeCount,
        nodeIndexAttributeCount: nodeIndexAttributeCount,
        nodeSourceLinesAttributeCount: nodeSourceLinesAttributeCount
      )

      checkVerificationCensus(
        shardDirectory: shardDirectory,
        levelCensus: levelCensus,
        continuationCount: continuationCount,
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
          + "\(continuationCount) continuation blocks, node provenance and source digests verified, "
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
    let indexPath = (shardDirectory as NSString).appendingPathComponent("SystemsSpecAuditIndex.swift")
    guard FileManager.default.fileExists(atPath: indexPath),
          let indexText = try? String(contentsOfFile: indexPath, encoding: .utf8) else {
      fail("shard-index", "SystemsSpecAuditIndex.swift missing")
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
    levelCensus: [Int: Int],
    continuationCount: Int,
    totalNodes: Int,
    attributeCensus: [Int: Int],
    typedCensus: [Int: Int],
    continuationAttributeCount: Int,
    nodeIndexAttributeCount: Int,
    nodeSourceLinesAttributeCount: Int
  ) -> [Int: Int] {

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
    totalNodes: Int,
    totalLines: Int,
    perSection: [Int: (topLevelEntries: Int, lines: Int, nodes: Int)]
  ) {
    let verificationPath = (shardDirectory as NSString).appendingPathComponent("SystemsSpecAuditConversionVerification.swift")
    guard FileManager.default.fileExists(atPath: verificationPath),
          let verificationText = try? String(contentsOfFile: verificationPath, encoding: .utf8) else {
      fail("verification-census", "SystemsSpecAuditConversionVerification.swift missing")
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

    for (number, census) in perSection.sorted(by: { $0.key < $1.key }) {
      let rowPattern = "§\(number) [^\\n]*: \(census.topLevelEntries) entries, \(decimalWithCommas(census.lines)) payload lines, \(census.nodes) payload nodes"
      if firstMatch(pattern: rowPattern, in: verificationText) == nil {
        fail(
          "verification-census",
          "§\(number): documented census row missing or stale (expected \(census.topLevelEntries) entries, \(census.lines) payload lines, \(census.nodes) payload nodes)"
        )
      }
    }
  }

  mutating func checkFlatNodeCensus(shardDirectory: String) -> (pages: Int, nodes: Int) {
    var flatPages = 0
    var flatNodes = 0
    let verificationPath = (shardDirectory as NSString).appendingPathComponent("SystemsSpecAuditConversionVerification.swift")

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

  /// Infer the repository root by walking upward to the rolling audit ledger.
  public func inferRepositoryRoot(from path: String) -> String? {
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
    print("usage: verify-systems-spec-audit [--repo <repository-root>] [--extracted-bundle <documentation-bundle.json>]")
    print("Verifies the §19–§35 systems specification-audit DocKit conversion.")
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
