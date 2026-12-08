import Foundation

/// Executable checker for the central Tarwin documentation index and the
/// operator-guide conversion map.
///
/// The verifier intentionally reads the conversion contract from the landed
/// DocKit pages rather than carrying a second hand-maintained manifest. It
/// proves four separate properties: the source/page map is complete and well
/// formed, every converted markdown event survives in order with additive raw
/// markdown visibly separated behind a typed heading, the aggregate audit
/// numbers in both ledgers match the tree, and the central catalogue names
/// every non-decision page plus the current additive decision-shard inventory.
public struct TarwinDocumentationIndexVerifier {
  public struct Failure {
    public var check: String
    public var message: String
  }

  public struct Pair {
    var sourcePath: String
    var recordedContentLines: Int
    var recordedTypedHeadings: Int
    var pagePath: String
    var filePath: String
  }

  public enum Event: Equatable {
    case heading(level: Int, text: String)
    case content(String)

    var isContent: Bool {
      if case .content = self { return true }
      return false
    }

    var isHeading: Bool {
      if case .heading = self { return true }
      return false
    }

    var debugDescription: String {
      switch self {
      case let .heading(level, text):
        return "heading(\(level), \(TarwinDocumentationIndexVerifier.debug(text)))"
      case let .content(line):
        return "content(\(TarwinDocumentationIndexVerifier.debug(line)))"
      }
    }
  }

  public struct MarkdownShape {
    public var firstHeadingLevel: Int?
    public var firstHeadingText: String?
    public var events: [Event]
  }

  public struct PageAnnotation {
    var title: String
    var path: String
  }

  public struct PageShape {
    public var title: String
    public var path: String
    public var events: [Event]
    public var additiveNodeLocations: [AdditiveNodeLocation]
    var headingAnchors: [HeadingAnchor]
  }

  public struct AdditiveNodeLocation {
    public var eventOffset: Int
    public var component: String
  }

  struct HeadingAnchor {
    var eventOffset: Int
    var text: String
    var anchor: String?
  }

  public struct ConversionTotals {
    var pairs: Int
    var contentLines: Int
    var exactTitles: Int
    var typedHeadings: Int
  }

  /// Scale dimensions of one complete audit. The benchmark mode prints these
  /// dimensions with the elapsed time so the host tool's cost is measured at
  /// the real tree size rather than against a fixed fixture.
  public struct AuditStatistics: Equatable {
    public var markdownSources: Int
    public var strictSourcePagePairs: Int
    public var carriedContentLines: Int
    public var typedHeadings: Int
    public var documentationPageUnits: Int

    public init(
      markdownSources: Int = 0,
      strictSourcePagePairs: Int = 0,
      carriedContentLines: Int = 0,
      typedHeadings: Int = 0,
      documentationPageUnits: Int = 0
    ) {
      self.markdownSources = markdownSources
      self.strictSourcePagePairs = strictSourcePagePairs
      self.carriedContentLines = carriedContentLines
      self.typedHeadings = typedHeadings
      self.documentationPageUnits = documentationPageUnits
    }
  }

  public struct CatalogueInventory {
    var nonDecisionPages: Set<String>
    var decisionRootPages: Set<String>
    var decisionRowCounts: [String: Int]
    var pageUnitCount: Int
    var pageAnnotations: [String: PageAnnotation]
    var malformedAnnotationPages: Set<String>
    var unexpectedDecisionPages: Set<String>
  }

  struct DocumentationTreeScan {
    var annotations: [String: PageAnnotation]
    var malformedAnnotationPages: Set<String>
    var unannotatedSwiftFiles: Set<String>
    var validVerificationRoots: Set<String>
    var invalidVerificationRoots: Set<String>
    var rootAnnotation: PageAnnotation?
    var malformedRootAnnotation: Bool
  }

  public enum ConversionDisposition: Equatable {
    case converted
    case inProgress
    case pending
    case unrecognized(String)
  }

  public struct ConversionLedgerEntry {
    var sourcePath: String
    var disposition: ConversionDisposition
    var text: String
  }

  public struct ConversionStateCounts {
    var total: Int
    var converted: Int
    var inProgress: Int
    var pending: Int
  }

  public struct CatalogueEntry {
    var title: String
    var pagePath: String
    var visiblePagePath: String
    var filePath: String
    var usesTypedLink: Bool
  }

  public struct RegularExpression: @unchecked Sendable {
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

  static let pairExpression = RegularExpression(
    #"`([^`]+\.(?:[mM][dD]|[mM][aA][rR][kK][dD][oO][wW][nN]))` — ([0-9]+) carried lines?(?:, ([0-9]+) typed headings?)?, page `([^`]+)`, `([^`]+\.swift)`\."#
  )
  // Annotation arguments are whitespace-tolerant because the attribute is
  // ordinary Swift: a lane may break the argument list across lines, and
  // rejecting that layout would fault a page DocKit itself accepts.
  static let pageExpression = RegularExpression(
    ##"@DocPage\(\s*title:\s*"((?:\\.|[^"])*)",\s*path:\s*"([^"]+)"\s*\)"##
  )
  static let typedHeadingExpression = RegularExpression(
    #"DocText\("((?:\\.|[^"])*)"\)\s*\.docHeading\(([0-9]+)\)(?:\s*\.tocID\("((?:\\.|[^"])*)"\))?"#
  )
  static let catalogueEntryLineExpression = RegularExpression(
    #"^(.+) \(`([^`]+)`\) — `([^`]+\.swift)`\.$"#
  )
  static let catalogueLinkExpression = RegularExpression(
    #"DocLink\(\s*title:\s*"((?:\\.|[^"])*)",\s*destination:\s*"doc:([^"]+)"\s*\)"#
  )
  static let sourcePairCountExpression = RegularExpression(
    #"([0-9]+) source/page pairs"#
  )
  static let contentLineCountExpression = RegularExpression(
    #"([0-9,]+) ordered nonheading content lines"#
  )
  static let exactTitleCountExpression = RegularExpression(
    #"([0-9]+) exact first-heading page titles"#
  )
  static let typedHeadingCountExpression = RegularExpression(
    #"([0-9]+) typed lower-level headings"#
  )
  static let pageUnitCountExpression = RegularExpression(
    #"processed ([0-9,]+) page units"#
  )
  static let conversionPageUnitCountExpression = RegularExpression(
    #"end-to-end: ([0-9,]+) page units"#
  )
  static let nonDecisionCatalogueCountExpression = RegularExpression(
    #"all ([0-9]+) other non-decision DocKit page files"#
  )
  static let decisionGatewayCountExpression = RegularExpression(
    #"the ([0-9]+) additive decision shard gateway pages"#
  )
  static let decisionRootCountExpression = RegularExpression(
    #"as are the ([0-9]+) root decision-ledger pages"#
  )
  static let decisionRowCountExpression = RegularExpression(
    #"prefix shards carrying ([0-9,]+) row pages"#
  )
  static let decisionShardCountExpression = RegularExpression(
    #"`decisions/([a-z0-9]+)` \(([0-9]+) pages?\)"#
  )
  static let conversionStateCountExpression = RegularExpression(
    #"state counts at this ledger revision: ([0-9,]+) sources, ([0-9,]+) converted, ([0-9,]+) in progress, ([0-9,]+) pending"#
  )

  public private(set) var failures: [Failure] = []
  /// Scale dimensions gathered by the most recent complete audit invocation.
  /// They are reset at the start of `verify` and are meaningful for benchmark
  /// reporting even when individual checks fail.
  public private(set) var statistics = AuditStatistics()
  var printsFailures = true

  public init() {}

  mutating func fail(_ check: String, _ message: String) {
    failures.append(Failure(check: check, message: message))
    if printsFailures {
      print("FAIL [\(check)] \(message)")
    }
  }

  static func capture(_ result: NSTextCheckingResult, _ index: Int, in text: String) -> String? {
    guard index < result.numberOfRanges else { return nil }
    let range = result.range(at: index)
    guard range.location != NSNotFound, range.length > 0, let swiftRange = Range(range, in: text) else {
      return nil
    }
    return String(text[swiftRange])
  }

  static func firstCapture(_ expression: RegularExpression, in text: String, index: Int = 1) -> String? {
    guard let match = expression.firstMatch(in: text) else { return nil }
    return capture(match, index, in: text)
  }

  static func integerCapture(_ expression: RegularExpression, in text: String) -> Int? {
    guard let value = firstCapture(expression, in: text) else { return nil }
    return Int(value.filter { $0 != "," })
  }

  static func isBlank(_ line: String) -> Bool {
    line.trimmingCharacters(in: .whitespaces).isEmpty
  }

  /// Markdown and Swift line endings are file encoding rather than content.
  /// Normalize them before event extraction so a checkout or generated page
  /// using CRLF remains verifiable without copying a carriage return into the
  /// documentation payload.
  static func logicalLines(_ text: String) -> [String] {
    text
      .replacingOccurrences(of: "\r\n", with: "\n")
      .replacingOccurrences(of: "\r", with: "\n")
      .components(separatedBy: "\n")
  }

  /// Anchor derivation matching DocKit's `DocSlug.make`: lowercase the
  /// heading, retain Unicode letters and numbers, collapse every other run to
  /// one dash and trim trailing dashes. Keeping the same derivation here makes
  /// the operator conversion's stable-anchor contract executable without a
  /// package dependency on DocKit.
  static func docSlug(_ value: String, fallback: String = "section") -> String {
    var result = ""
    var previousWasDash = false
    for character in value.lowercased() {
      if character.isLetter || character.isNumber {
        result.append(character)
        previousWasDash = false
      } else if !result.isEmpty && !previousWasDash {
        result.append("-")
        previousWasDash = true
      }
    }
    while result.hasSuffix("-") {
      result.removeLast()
    }
    return result.isEmpty ? fallback : result
  }

  static func benchmarkReport(elapsedMilliseconds: Int, statistics: AuditStatistics) -> String {
    "BENCHMARK tarwin-documentation-index-audit elapsed_ms=\(elapsedMilliseconds) " +
      "page_units=\(statistics.documentationPageUnits) markdown_sources=\(statistics.markdownSources) " +
      "strict_pairs=\(statistics.strictSourcePagePairs) carried_lines=\(statistics.carriedContentLines)"
  }

  static func debug(_ value: String) -> String {
    var result = "'"
    for character in value {
      switch character {
      case "\\": result += "\\\\"
      case "'": result += "\\'"
      case "\n": result += "\\n"
      case "\t": result += "\\t"
      default: result.append(character)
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

  static func path(_ root: String, _ relative: String) -> String {
    (root as NSString).appendingPathComponent(relative)
  }

  static func readText(_ path: String) throws -> String {
    try String(contentsOfFile: path, encoding: .utf8)
  }

  static func swiftUnescape(_ value: String) -> String {
    var result = ""
    var index = value.startIndex
    while index < value.endIndex {
      let character = value[index]
      guard character == "\\" else {
        result.append(character)
        index = value.index(after: index)
        continue
      }
      let next = value.index(after: index)
      guard next < value.endIndex else {
        result.append(character)
        index = next
        continue
      }
      let escaped = value[next]
      switch escaped {
      case "n": result.append("\n")
      case "r": result.append("\r")
      case "t": result.append("\t")
      case "\\": result.append("\\")
      case "\"": result.append("\"")
      case "'": result.append("'")
      default: result.append(escaped)
      }
      index = value.index(after: next)
    }
    return result
  }

  static func parsePairs(in conversionIntegrity: String) -> [Pair] {
    pairExpression.matches(in: conversionIntegrity).compactMap { match in
      guard let sourcePath = capture(match, 1, in: conversionIntegrity),
            let lineCountText = capture(match, 2, in: conversionIntegrity),
            let contentLines = Int(lineCountText),
            let pagePath = capture(match, 4, in: conversionIntegrity),
            let filePath = capture(match, 5, in: conversionIntegrity) else {
        return nil
      }
      let typedHeadings = capture(match, 3, in: conversionIntegrity).flatMap(Int.init) ?? 0
      return Pair(
        sourcePath: sourcePath,
        recordedContentLines: contentLines,
        recordedTypedHeadings: typedHeadings,
        pagePath: pagePath,
        filePath: filePath
      )
    }
  }

  static func parseFenceMarker(_ line: String) -> (character: Character, count: Int)? {
    var index = line.startIndex
    var spaces = 0
    while index < line.endIndex, line[index] == " ", spaces < 4 {
      spaces += 1
      index = line.index(after: index)
    }
    guard spaces <= 3, index < line.endIndex else { return nil }
    let marker = line[index]
    guard marker == "`" || marker == "~" else { return nil }
    var count = 0
    while index < line.endIndex, line[index] == marker {
      count += 1
      index = line.index(after: index)
    }
    guard count >= 3 else { return nil }
    return (marker, count)
  }

  static func parseATXHeading(_ line: String) -> (level: Int, text: String)? {
    var index = line.startIndex
    var spaces = 0
    while index < line.endIndex, line[index] == " ", spaces < 4 {
      spaces += 1
      index = line.index(after: index)
    }
    guard spaces <= 3, index < line.endIndex, line[index] == "#" else { return nil }
    var level = 0
    while index < line.endIndex, line[index] == "#", level < 7 {
      level += 1
      index = line.index(after: index)
    }
    guard level <= 6 else { return nil }
    if index < line.endIndex {
      let separator = line[index]
      guard separator == " " || separator == "\t" else { return nil }
    }
    var text = String(line[index...]).trimmingCharacters(in: .whitespaces)
    if let closingRange = text.range(of: #"[ \t]+#+$"#, options: .regularExpression) {
      text.removeSubrange(closingRange)
      text = text.trimmingCharacters(in: .whitespaces)
    }
    return (level, text)
  }

  /// Parse the line-preserving event stream of a markdown source. The first
  /// heading is metadata represented by the DocKit page annotation, so the
  /// event stream starts after it. Blank lines are spacing rather than
  /// content; every other line and every lower-level heading retains order.
  public static func parseMarkdownEvents(_ markdown: String) -> MarkdownShape {
    var firstHeadingLevel: Int?
    var firstHeadingText: String?
    var events: [Event] = []
    var openFence: (character: Character, count: Int)?

    for line in logicalLines(markdown) {
      if let fence = parseFenceMarker(line) {
        if let open = openFence {
          if fence.character == open.character && fence.count >= open.count {
            openFence = nil
          }
        } else {
          openFence = fence
        }
      } else if openFence == nil, let heading = parseATXHeading(line) {
        if firstHeadingText == nil {
          firstHeadingLevel = heading.level
          firstHeadingText = heading.text
        } else {
          events.append(.heading(level: heading.level - 1, text: heading.text))
        }
        continue
      }

      if !isBlank(line) {
        events.append(.content(line))
      }
    }

    return MarkdownShape(
      firstHeadingLevel: firstHeadingLevel,
      firstHeadingText: firstHeadingText,
      events: events
    )
  }

  /// A source markdown document cannot be emitted as one lossless DocKit
  /// conversion page. These errors are explicit because a conversion tool
  /// must fail closed rather than dropping a level, title or delimiter the
  /// line-preserving representation cannot carry.
  public enum ConversionEmissionError: Error, Equatable, CustomStringConvertible {
    /// Nonblank markdown content precedes the first heading, so the page
    /// title transformation would have to drop it.
    case contentBeforeFirstHeading
    /// The source has no level-one heading to become the DocKit page title.
    case missingFirstHeading
    /// A later level-one heading cannot become a lower-level typed DocKit
    /// heading without losing the source's structure.
    case repeatedTopLevelHeading(String)
    /// The existing Swift file does not carry a parseable `@DocPage`
    /// annotation whose title can be renewed.
    case missingPageAnnotation
    /// The existing Swift file does not have the standard content-builder
    /// body into which converted nodes are emitted.
    case missingContentBuilder
    /// One source line begins with the raw-string closing delimiter shape and
    /// therefore cannot be represented safely in the generated literal.
    case rawDelimiterConflict
    /// One source line exactly equals the mechanical source-end marker, so
    /// emitting it would make converted content indistinguishable from the
    /// additive-integration boundary.
    case sourceEndMarkerConflict
    /// The existing page carries visible additive integration nodes but does
    /// not mark where the converted source stream ends, so rewriting it could
    /// silently discard that integration material.
    case additiveContentWithoutSourceEndMarker
    /// The existing page's visible event stream cannot be reconstructed well
    /// enough to prove rewriting it is safe.
    case unparseableExistingPage

    public var description: String {
      switch self {
      case .contentBeforeFirstHeading:
        return "nonblank content precedes the first markdown heading"
      case .missingFirstHeading:
        return "the markdown source has no level-one first heading"
      case let .repeatedTopLevelHeading(text):
        return "lower-level conversion cannot represent repeated level-one heading \(TarwinDocumentationIndexVerifier.debug(text))"
      case .missingPageAnnotation:
        return "the existing page has no parseable @DocPage annotation"
      case .missingContentBuilder:
        return "the existing page has no DocContentBuilder content body"
      case .rawDelimiterConflict:
        return "a markdown source line is exactly the raw-string closing delimiter"
      case .sourceEndMarkerConflict:
        return "a markdown source line is exactly the conversion source-end marker"
      case .additiveContentWithoutSourceEndMarker:
        return "the existing page carries additive integration nodes without a conversion source-end marker"
      case .unparseableExistingPage:
        return "the existing page event stream could not be parsed"
      }
    }
  }

  /// Invisible boundary emitted after the strict source conversion. Later
  /// conversion runs preserve every additive integration node after this
  /// marker instead of treating the whole page body as replaceable source
  /// content. The verifier ignores the comment, so it does not perturb the
  /// audited event stream.
  static let conversionSourceEndMarker = "// tarwin-operator-conversion-source-end"

  struct ConversionSegment {
    var heading: (level: Int, text: String)?
    var lines: [String] = []
  }

  static func swiftEscape(_ value: String) -> String {
    var result = ""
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
    return result
  }

  static func conversionSegments(_ markdown: String) throws -> (title: String, segments: [ConversionSegment]) {
    var firstHeading: (level: Int, text: String)?
    var segments: [ConversionSegment] = []
    var current: ConversionSegment?
    var openFence: (character: Character, count: Int)?
    var hasContentBeforeFirstHeading = false

    for line in logicalLines(markdown) {
      var heading: (level: Int, text: String)?
      if let fence = parseFenceMarker(line) {
        if let open = openFence {
          if fence.character == open.character && fence.count >= open.count {
            openFence = nil
          }
        } else {
          openFence = fence
        }
      } else if openFence == nil {
        heading = parseATXHeading(line)
      }

      if let heading {
        if firstHeading != nil {
          if heading.level == 1 {
            throw ConversionEmissionError.repeatedTopLevelHeading(heading.text)
          }
          if var completed = current {
            while let last = completed.lines.last, isBlank(last) {
              completed.lines.removeLast()
            }
            segments.append(completed)
          }
          current = ConversionSegment(heading: heading, lines: [])
        } else {
          firstHeading = heading
          if heading.level != 1 {
            throw ConversionEmissionError.missingFirstHeading
          }
          current = ConversionSegment(heading: nil, lines: [])
        }
        continue
      }

      if var existing = current {
        existing.lines.append(line)
        current = existing
      } else if !isBlank(line) {
        hasContentBeforeFirstHeading = true
      }
    }

    if hasContentBeforeFirstHeading {
      throw ConversionEmissionError.contentBeforeFirstHeading
    }
    guard let first = firstHeading else {
      throw ConversionEmissionError.missingFirstHeading
    }
    if var completed = current {
      while let last = completed.lines.last, isBlank(last) {
        completed.lines.removeLast()
      }
      segments.append(completed)
    }
    return (first.text, segments)
  }

  /// Rewrite the converted content body of an existing DocKit page from its
  /// markdown source using the line-preserving operator conversion contract.
  /// The page's file documentation, enum name and DocKit path are retained;
  /// the annotation title is renewed from the source's first heading. Blank
  /// lines remain markdown spacing inside their section, while leading and
  /// trailing blank runs around a section are not emitted as nodes.
  public static func rewrittenDocKitPage(markdown: String, existingPage: String) throws -> String {
    let parsed = try conversionSegments(markdown)
    guard pageExpression.firstMatch(in: existingPage) != nil else {
      throw ConversionEmissionError.missingPageAnnotation
    }
    let staticLine = "    static let content: [DocNode] = DocContentBuilder.build {\n"
    guard let builderRange = existingPage.range(of: staticLine) else {
      throw ConversionEmissionError.missingContentBuilder
    }

    let bodyRemainder = existingPage[builderRange.upperBound...]
    guard let contentEndRange = bodyRemainder.range(of: "\n    }\n}") else {
      throw ConversionEmissionError.missingContentBuilder
    }
    let existingBody = String(bodyRemainder[..<contentEndRange.lowerBound])
    let markerLine = "        \(conversionSourceEndMarker)"
    var preservedSuffix = ""
    if let markerRange = existingBody.range(of: markerLine) {
      preservedSuffix = String(existingBody[markerRange.upperBound...])
      while preservedSuffix.hasPrefix("\n") {
        preservedSuffix.removeFirst()
      }
    } else {
      guard let existingShape = parsePageEvents(existingPage) else {
        throw ConversionEmissionError.unparseableExistingPage
      }
      let convertedEventCount = parseMarkdownEvents(markdown).events.count
      if !existingShape.additiveNodeLocations.isEmpty || existingShape.events.count > convertedEventCount {
        throw ConversionEmissionError.additiveContentWithoutSourceEndMarker
      }
    }

    var output = String(existingPage[..<builderRange.upperBound])
    guard let outputPageMatch = pageExpression.firstMatch(in: output),
          let outputTitleRange = Range(outputPageMatch.range(at: 1), in: output) else {
      throw ConversionEmissionError.missingPageAnnotation
    }
    output.replaceSubrange(outputTitleRange, with: swiftEscape(parsed.title))

    var wroteNode = false
    func beginNode() {
      if wroteNode {
        output += "\n"
      }
      wroteNode = true
    }

    for segment in parsed.segments {
      var content = segment.lines
      while let first = content.first, isBlank(first) {
        content.removeFirst()
      }
      while let last = content.last, isBlank(last) {
        content.removeLast()
      }

      if let heading = segment.heading {
        beginNode()
        let escapedHeading = swiftEscape(heading.text)
        output += "        DocText(\"\(escapedHeading)\").docHeading(\(heading.level - 1)).tocID(\"\(docSlug(heading.text))\")\n"
      }

      guard !content.isEmpty else { continue }
      for line in content {
        if line.trimmingCharacters(in: .whitespaces).hasPrefix("\"\"\"#") {
          throw ConversionEmissionError.rawDelimiterConflict
        }
        if line == conversionSourceEndMarker {
          throw ConversionEmissionError.sourceEndMarkerConflict
        }
      }
      beginNode()
      output += "        DocMarkdown(#\"\"\"\n"
      for line in content {
        if isBlank(line) {
          output += "\n"
        } else {
          output += "        \(line)\n"
        }
      }
      output += "        \"\"\"#)\n"
    }

    output += "\n        \(conversionSourceEndMarker)\n"
    if !preservedSuffix.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      output += "\n"
      output += preservedSuffix
      if !preservedSuffix.hasSuffix("\n") {
        output += "\n"
      }
    }
    output += "    }\n}\n"
    return output
  }

  static func markdownClosingIndent(_ line: String) -> String? {
    var indent = ""
    var index = line.startIndex
    while index < line.endIndex && (line[index] == " " || line[index] == "\t") {
      indent.append(line[index])
      index = line.index(after: index)
    }
    guard index < line.endIndex else { return nil }
    return String(line[index...]) == "\"\"\"#)" ? indent : nil
  }

  static func parsePageAnnotation(_ page: String) -> PageAnnotation? {
    guard let pageMatch = pageExpression.firstMatch(in: page),
          let rawTitle = capture(pageMatch, 1, in: page),
          let pagePath = capture(pageMatch, 2, in: page) else {
      return nil
    }
    return PageAnnotation(title: swiftUnescape(rawTitle), path: pagePath)
  }

  static let additiveNodeComponentNames = [
    "DocText",
    "DocParagraph",
    "DocCode",
    "DocLink",
    "DocListItem",
    "DocSection",
    "DocNode",
    "BitfieldDiagram",
    "MemoryMap",
  ]

  /// Identify a visible DocKit node that cannot carry part of the strict
  /// markdown event stream. `DocText` nodes with a typed heading modifier on
  /// the same source line are conversion events rather than additive prose.
  static func additiveNodeComponent(in line: String) -> String? {
    let trimmed = line.drop(while: { $0 == " " || $0 == "\t" })
    for component in additiveNodeComponentNames where trimmed.hasPrefix(component + "(") {
      if component == "DocText", typedHeadingExpression.firstMatch(in: line) != nil {
        return nil
      }
      return component
    }
    return nil
  }

  static func multilineStringOpening(in line: String) -> (raw: Bool, delimiter: String)? {
    if let range = line.range(of: "#\"\"\"") {
      let remainder = line[range.upperBound...]
      return remainder.contains("\"\"\"#") ? nil : (true, "\"\"\"#")
    }
    if let range = line.range(of: "\"\"\"") {
      let remainder = line[range.upperBound...]
      return remainder.contains("\"\"\"") ? nil : (false, "\"\"\"")
    }
    return nil
  }

  static func closesMultilineString(_ line: String, delimiter: String) -> Bool {
    let trimmed = line.drop(while: { $0 == " " || $0 == "\t" })
    return trimmed.hasPrefix(delimiter)
  }

  /// Parse the visible conversion event stream of a DocKit page in source
  /// order. Raw `DocMarkdown` payloads contribute their nonblank lines;
  /// `DocText(...).docHeading(...)` nodes contribute typed heading events.
  /// Other visible nodes cannot carry converted markdown and are recorded by
  /// the event offset at which they appear, so the pair audit can reject
  /// additive prose interleaved with a source rather than merely appended
  /// after that source is complete.
  public static func parsePageEvents(_ page: String) -> PageShape? {
    guard let annotation = parsePageAnnotation(page) else {
      return nil
    }

    var events: [Event] = []
    var additiveNodeLocations: [AdditiveNodeLocation] = []
    var headingAnchors: [HeadingAnchor] = []
    let lines = logicalLines(page)
    var index = 0
    while index < lines.count {
      let line = lines[index]
      if line.contains("DocMarkdown(#\"\"\"") {
        var payloadLines: [String] = []
        var closingIndent: String?
        index += 1
        while index < lines.count {
          if let indent = markdownClosingIndent(lines[index]) {
            closingIndent = indent
            break
          }
          payloadLines.append(lines[index])
          index += 1
        }
        guard let indent = closingIndent else { return nil }
        for payloadLine in payloadLines {
          var visibleLine = payloadLine
          if !indent.isEmpty, visibleLine.hasPrefix(indent) {
            visibleLine.removeFirst(indent.count)
          }
          if !isBlank(visibleLine) {
            events.append(.content(visibleLine))
          }
        }
      } else if let headingMatch = typedHeadingExpression.firstMatch(in: line),
                let rawText = capture(headingMatch, 1, in: line),
                let levelText = capture(headingMatch, 2, in: line),
                let level = Int(levelText) {
        let text = swiftUnescape(rawText)
        let anchor = capture(headingMatch, 3, in: line).map(swiftUnescape)
        headingAnchors.append(HeadingAnchor(eventOffset: events.count, text: text, anchor: anchor))
        events.append(.heading(level: level, text: text))
      } else if let component = additiveNodeComponent(in: line) {
        additiveNodeLocations.append(AdditiveNodeLocation(eventOffset: events.count, component: component))
        if let opening = multilineStringOpening(in: line) {
          var closed = false
          index += 1
          while index < lines.count {
            if closesMultilineString(lines[index], delimiter: opening.delimiter) {
              closed = true
              break
            }
            index += 1
          }
          if !closed { return nil }
        }
      }
      index += 1
    }

    return PageShape(
      title: annotation.title,
      path: annotation.path,
      events: events,
      additiveNodeLocations: additiveNodeLocations,
      headingAnchors: headingAnchors
    )
  }

  static func firstMismatch(expected: [Event], actual: [Event]) -> (index: Int, expected: Event?, actual: Event?)? {
    let count = min(expected.count, actual.count)
    for index in 0..<count where expected[index] != actual[index] {
      return (index, expected[index], actual[index])
    }
    if actual.count < expected.count {
      return (count, expected[count], nil)
    }
    return nil
  }

  static func markdownFiles(under root: String) -> [String] {
    guard let enumerator = FileManager.default.enumerator(atPath: root) else { return [] }
    var result: [String] = []
    for case let relative as String in enumerator {
      let components = relative.split(separator: "/").map(String.init)
      if components.contains(".build") || components.contains(".git") {
        enumerator.skipDescendants()
        continue
      }
      let lowercaseRelative = relative.lowercased()
      if lowercaseRelative.hasSuffix(".md") || lowercaseRelative.hasSuffix(".markdown") {
        result.append(relative)
      }
    }
    return result.sorted()
  }

  static func verificationRoot(in components: [String]) -> String? {
    guard let verificationIndex = components.firstIndex(of: "verification") else { return nil }
    return components[...verificationIndex].joined(separator: "/")
  }

  /// A valid `verification` package inside the documentation tree is
  /// executable host tooling for an audit lane rather than documentation
  /// content. Such files are exempt from the page-annotation requirement and
  /// are never counted as documentation pages even when their source text
  /// mentions the `@DocPage` attribute spelling inside strings or comments.
  static func isVerificationTooling(_ relative: String, validRoots: Set<String>) -> Bool {
    let components = relative.split(separator: "/").map(String.init)
    guard let verificationRoot = verificationRoot(in: components) else { return false }
    return validRoots.contains(verificationRoot)
  }

  /// Scan the documentation tree once for the catalogue audit. Only a
  /// `verification` directory carrying a Swift package manifest is executable
  /// host tooling; the package boundary keeps a stray directory named
  /// `verification` from hiding unmanaged documentation sources from the page
  /// inventory. The single scan then classifies every remaining Swift source
  /// as a catalogue page, a malformed page or unmanaged drift without rereading
  /// the whole tree for each check.
  static func scanDocumentationTree(under root: String) -> DocumentationTreeScan {
    var result = DocumentationTreeScan(
      annotations: [:],
      malformedAnnotationPages: [],
      unannotatedSwiftFiles: [],
      validVerificationRoots: [],
      invalidVerificationRoots: [],
      rootAnnotation: nil,
      malformedRootAnnotation: false
    )
    guard let enumerator = FileManager.default.enumerator(atPath: root) else { return result }

    var swiftFiles: [String] = []
    var verificationCandidates = Set<String>()
    for case let relative as String in enumerator {
      let components = relative.split(separator: "/").map(String.init)
      if components.contains(".build") || components.contains(".git") {
        enumerator.skipDescendants()
        continue
      }
      if let verificationRoot = verificationRoot(in: components) {
        verificationCandidates.insert(verificationRoot)
      }
      if relative.hasSuffix(".swift") {
        swiftFiles.append(relative)
      }
    }

    for candidate in verificationCandidates {
      let manifest = path(root, candidate + "/Package.swift")
      if FileManager.default.fileExists(atPath: manifest) {
        result.validVerificationRoots.insert(candidate)
      } else {
        result.invalidVerificationRoots.insert(candidate)
      }
    }

    for relative in swiftFiles.sorted() {
      if isVerificationTooling(relative, validRoots: result.validVerificationRoots) { continue }
      guard let text = try? readText(path(root, relative)) else {
        result.unannotatedSwiftFiles.insert(relative)
        continue
      }
      let carriesAnnotation = text.hasPrefix("@DocPage(") || text.contains("\n@DocPage(")

      if relative == "TarwinDocumentationIndex.swift" {
        if let annotation = parsePageAnnotation(text) {
          result.rootAnnotation = annotation
        } else {
          result.malformedRootAnnotation = true
        }
        continue
      }

      guard carriesAnnotation else {
        result.unannotatedSwiftFiles.insert(relative)
        continue
      }
      if let annotation = parsePageAnnotation(text) {
        result.annotations[relative] = annotation
      } else {
        result.malformedAnnotationPages.insert(relative)
      }
    }
    return result
  }

  static func parseLedgerEntries(in indexText: String) -> [ConversionLedgerEntry] {
    func parseEntryStart(_ line: String) -> (source: String, text: String)? {
      guard line.hasPrefix("`") else { return nil }
      let afterOpening = line.index(after: line.startIndex)
      guard let closing = line[afterOpening...].firstIndex(of: "`") else { return nil }
      let source = String(line[afterOpening..<closing])
      let lowercaseSource = source.lowercased()
      guard lowercaseSource.hasSuffix(".md") || lowercaseSource.hasSuffix(".markdown") else { return nil }
      let afterClosing = line.index(after: closing)
      let separator = String(line[afterClosing...])
      guard separator.hasPrefix(" — ") else { return nil }
      return (source, String(separator.dropFirst(3)))
    }

    var result: [ConversionLedgerEntry] = []
    var openSource: String?
    var openText = ""

    func flushOpenEntry() {
      guard let source = openSource else { return }
      let lowered = openText.lowercased()
      let disposition: ConversionDisposition
      if lowered.hasPrefix("converted") {
        disposition = .converted
      } else if lowered.hasPrefix("in progress") {
        disposition = .inProgress
      } else if lowered.hasPrefix("pending") {
        disposition = .pending
      } else {
        disposition = .unrecognized(openText)
      }
      result.append(ConversionLedgerEntry(sourcePath: source, disposition: disposition, text: openText))
      openSource = nil
      openText = ""
    }

    for rawLine in logicalLines(indexText) {
      let line = rawLine.trimmingCharacters(in: .whitespaces)
      if line.isEmpty {
        flushOpenEntry()
        continue
      }
      if line.hasPrefix("\"\"\"#)") || line.hasPrefix("DocText(") || line.hasPrefix("DocMarkdown(") || line == "}" {
        flushOpenEntry()
        continue
      }
      if let entry = parseEntryStart(line) {
        flushOpenEntry()
        openSource = entry.source
        openText = entry.text
      } else if openSource != nil {
        openText += " " + line
      }
    }
    flushOpenEntry()
    return result
  }

  static func ledgerMarkdownSources(in indexText: String) -> Set<String> {
    Set(parseLedgerEntries(in: indexText).map(\.sourcePath))
  }

  static func conversionIntegrityFiles(under root: String) -> [String] {
    guard let enumerator = FileManager.default.enumerator(atPath: root) else { return [] }
    var result: [String] = []
    for case let relative as String in enumerator {
      let components = relative.split(separator: "/").map(String.init)
      if components.contains(".build") || components.contains(".git") {
        enumerator.skipDescendants()
        continue
      }
      if relative.hasSuffix("ConversionIntegrity.swift") {
        result.append(relative)
      }
    }
    return result.sorted()
  }

  static func catalogueInventory(scan: DocumentationTreeScan) -> CatalogueInventory {
    let pageFiles = Set(scan.annotations.keys).union(scan.malformedAnnotationPages)
    var nonDecision = Set<String>()
    var decisionRoot = Set<String>()
    var rowCounts: [String: Int] = [:]
    var unexpectedDecisionPages = Set<String>()

    for page in pageFiles {
      guard page.hasPrefix("decisions/") else {
        nonDecision.insert(page)
        continue
      }
      let parts = page.split(separator: "/").map(String.init)
      if parts.count == 2 {
        decisionRoot.insert(page)
      } else if parts.count == 3 {
        rowCounts[parts[1], default: 0] += 1
      } else {
        unexpectedDecisionPages.insert(page)
      }
    }

    return CatalogueInventory(
      nonDecisionPages: nonDecision,
      decisionRootPages: decisionRoot,
      decisionRowCounts: rowCounts,
      pageUnitCount: pageFiles.count + 1,
      pageAnnotations: scan.annotations,
      malformedAnnotationPages: scan.malformedAnnotationPages,
      unexpectedDecisionPages: unexpectedDecisionPages
    )
  }

  static func catalogueEntry(titleText: String, destinationPagePath: String, usesTypedLink: Bool) -> CatalogueEntry? {
    guard let match = catalogueEntryLineExpression.firstMatch(in: titleText),
          let title = capture(match, 1, in: titleText),
          let visiblePagePath = capture(match, 2, in: titleText),
          let filePath = capture(match, 3, in: titleText) else {
      return nil
    }
    return CatalogueEntry(
      title: title,
      pagePath: destinationPagePath,
      visiblePagePath: visiblePagePath,
      filePath: filePath,
      usesTypedLink: usesTypedLink
    )
  }

  /// Parse catalogue rows in either their plain audit-text spelling or the
  /// navigable `DocLink` spelling. Both forms carry the same visible row:
  /// exact page title, visible DocKit path and source file. For a link the
  /// typed destination is audited against that visible path below so a
  /// navigation target cannot drift while the text still looks correct.
  static func parseCatalogueEntries(in indexText: String) -> [CatalogueEntry] {
    let conversionHeading = #"DocText("Conversion coverage")"#
    let endIndex = indexText.range(of: conversionHeading)?.lowerBound ?? indexText.endIndex
    let catalogueText = String(indexText[..<endIndex])
    var result: [CatalogueEntry] = []
    for rawLine in logicalLines(catalogueText) {
      let line = rawLine.trimmingCharacters(in: .whitespaces)
      // A typed link also spells its visible row in a string literal. That
      // spelling belongs to the link parse below, never to the plain-row
      // compatibility parse, or one catalogue entry would be seen twice with
      // the Swift call included in its title.
      if line.hasPrefix("DocLink(") || line.hasPrefix("title:") || line.hasPrefix("destination:") {
        continue
      }
      guard let match = catalogueEntryLineExpression.firstMatch(in: line),
            let pagePath = capture(match, 2, in: line) else {
        continue
      }
      if let entry = catalogueEntry(titleText: line, destinationPagePath: pagePath, usesTypedLink: false) {
        result.append(entry)
      }
    }
    for match in catalogueLinkExpression.matches(in: catalogueText) {
      guard let rawTitle = capture(match, 1, in: catalogueText),
            let destination = capture(match, 2, in: catalogueText) else {
        continue
      }
      if let entry = catalogueEntry(titleText: swiftUnescape(rawTitle), destinationPagePath: destination, usesTypedLink: true) {
        result.append(entry)
      }
    }
    return result
  }

  static func catalogueEntries(in indexText: String) -> Set<String> {
    Set(parseCatalogueEntries(in: indexText).map(\.filePath))
  }

  /// Mechanical integration material for pages landed in the documentation
  /// tree but not yet catalogued in the central index. The rows are emitted
  /// in exactly the audited `DocLink` spelling with the page's annotated
  /// title, visible DocKit path and source-file provenance, so integrating a
  /// lane's newly landed pages is a paste of verified rows rather than a
  /// hand-copying exercise that can drift. The count fields carry the correct
  /// documented totals for the same request, because the index prose records
  /// them and the audit rejects a catalogue row without its count update.
  public struct CatalogueIntegration: Equatable {
    public var missingRows: [String]
    public var staleCataloguedFiles: [String]
    public var decisionShardCounts: [String: Int]
    public var nonDecisionPageCount: Int
    public var decisionRootPageCount: Int
    public var decisionGatewayPageCount: Int
    public var decisionRowPageTotal: Int
    public var pageUnitCount: Int

    public init(
      missingRows: [String],
      staleCataloguedFiles: [String],
      decisionShardCounts: [String: Int],
      nonDecisionPageCount: Int,
      decisionRootPageCount: Int,
      decisionGatewayPageCount: Int,
      decisionRowPageTotal: Int,
      pageUnitCount: Int
    ) {
      self.missingRows = missingRows
      self.staleCataloguedFiles = staleCataloguedFiles
      self.decisionShardCounts = decisionShardCounts
      self.nonDecisionPageCount = nonDecisionPageCount
      self.decisionRootPageCount = decisionRootPageCount
      self.decisionGatewayPageCount = decisionGatewayPageCount
      self.decisionRowPageTotal = decisionRowPageTotal
      self.pageUnitCount = pageUnitCount
    }
  }

  /// Build the mechanical integration material by scanning the documentation
  /// tree once and comparing it against the parsed central catalogue. A page
  /// whose annotation is malformed has no trustworthy title or path, so it is
  /// excluded from emission and remains an audit failure to repair first.
  public static func catalogueIntegration(indexText: String, documentationRoot: String) -> CatalogueIntegration {
    let scan = scanDocumentationTree(under: documentationRoot)
    let inventory = catalogueInventory(scan: scan)
    let entries = parseCatalogueEntries(in: indexText)
    let cataloguedFiles = Set(entries.map(\.filePath))

    var missingFiles = inventory.nonDecisionPages.union(inventory.decisionRootPages)
    missingFiles.subtract(cataloguedFiles)
    missingFiles.subtract(inventory.malformedAnnotationPages)

    let rows = missingFiles.sorted().compactMap { file -> String? in
      guard let annotation = scan.annotations[file] else { return nil }
      let visibleRow = "\(annotation.title) (`\(annotation.path)`) — `\(file)`."
      return "        DocLink(title: \"\(swiftEscape(visibleRow))\", destination: \"doc:\(annotation.path)\")"
    }

    let staleFiles = cataloguedFiles
      .subtracting(inventory.nonDecisionPages)
      .subtracting(inventory.decisionRootPages)
      .sorted()

    let gatewayPageCount = inventory.decisionRootPages.filter { page in
      page.split(separator: "/").last?.hasPrefix("DecisionShard") == true
    }.count

    return CatalogueIntegration(
      missingRows: rows,
      staleCataloguedFiles: staleFiles,
      decisionShardCounts: inventory.decisionRowCounts,
      nonDecisionPageCount: inventory.nonDecisionPages.count,
      decisionRootPageCount: inventory.decisionRootPages.count - gatewayPageCount,
      decisionGatewayPageCount: gatewayPageCount,
      decisionRowPageTotal: inventory.decisionRowCounts.values.reduce(0, +),
      pageUnitCount: inventory.pageUnitCount
    )
  }

  /// Render the integration report printed by `--emit-integration`. The row
  /// spelling is exactly what the central index builder carries, including
  /// the eight-space content indentation, so a lane integrates by pasting
  /// the lines into the appropriate shard group of the catalogue.
  public static func renderCatalogueIntegration(_ integration: CatalogueIntegration) -> String {
    var output = ""
    if integration.missingRows.isEmpty {
      output += "integration: no uncatalogued pages\n"
    } else {
      output += "integration: \(integration.missingRows.count) uncatalogued pages, paste these rows into the matching shard groups:\n"
      for row in integration.missingRows {
        output += row + "\n"
      }
    }
    for file in integration.staleCataloguedFiles {
      output += "integration: stale catalogue entry naming absent page \(debug(file)); remove or repair its row\n"
    }
    let shards = integration.decisionShardCounts.keys.sorted().map { shard in
      "`decisions/\(shard)` (\(integration.decisionShardCounts[shard] ?? 0) pages)"
    }.joined(separator: ", ")
    output += "integration counts: non-decision \(integration.nonDecisionPageCount), " +
      "decision-root \(integration.decisionRootPageCount), " +
      "decision-gateway \(integration.decisionGatewayPageCount), " +
      "decision-row \(integration.decisionRowPageTotal), " +
      "page-unit \(integration.pageUnitCount)\n"
    output += "integration decision shards: \(shards.isEmpty ? "none" : shards)\n"
    return output
  }

  /// The outcome of a mechanical batch conversion repair. Pages are only
  /// ever rewritten through the same audited one-pair transformation; the
  /// batch driver exists because other lanes legitimately edit package-owned
  /// markdown sources in their own requests, so the strict conversion map
  /// drifts underneath this lane and repairing it by hand is a recurring
  /// transcription cost rather than a one-time migration.
  public struct ConversionRepairReport: Equatable {
    public var rewrittenPages: [String]
    public var recountedPairs: [String]
    public var failures: [String]
    public var unchangedPairs: Int

    public init(
      rewrittenPages: [String],
      recountedPairs: [String],
      failures: [String],
      unchangedPairs: Int
    ) {
      self.rewrittenPages = rewrittenPages
      self.recountedPairs = recountedPairs
      self.failures = failures
      self.unchangedPairs = unchangedPairs
    }
  }

  static func replaceFirstCount(in text: String, pattern: String, replacement: String) -> String {
    guard let range = text.range(of: pattern, options: .regularExpression) else { return text }
    var result = text
    result.replaceSubrange(range, with: replacement)
    return result
  }

  /// Repair every strict source/page conversion pair in place: re-emit any
  /// page whose markdown source drifted using the audited line-preserving
  /// transformation, then move the per-pair and aggregate conversion counts
  /// in both conversion ledgers to the recomputed values. A pair the emitter
  /// refuses is left byte-for-byte untouched and reported rather than
  /// partially rewritten, so a repair run never destroys content the audit
  /// would otherwise pin. Count replacement uses the ledger spellings the
  /// audit itself checks; a spelling that is absent is left alone because the
  /// audit will report the drift exactly.
  public static func repairOperatorConversions(tarwinRoot: String) -> ConversionRepairReport {
    let documentationRoot = path(tarwinRoot, "documentation")
    let conversionIntegrityPath = path(documentationRoot, "validation/ConversionIntegrity.swift")
    let indexPath = path(documentationRoot, "TarwinDocumentationIndex.swift")

    var report = ConversionRepairReport(rewrittenPages: [], recountedPairs: [], failures: [], unchangedPairs: 0)
    guard var conversionIntegrity = try? readText(conversionIntegrityPath),
          var indexText = try? readText(indexPath) else {
      report.failures.append("unable to read the conversion ledgers")
      return report
    }
    let pairs = parsePairs(in: conversionIntegrity)
    guard !pairs.isEmpty else {
      report.failures.append("no source/page pairs were parsed from ConversionIntegrity.swift")
      return report
    }

    var totalContentLines = 0
    var totalTypedHeadings = 0
    var exactTitles = 0
    var recounts: [(sourcePath: String, replacement: String)] = []

    for pair in pairs {
      let sourcePath = path(tarwinRoot, pair.sourcePath)
      let pagePath = path(documentationRoot, pair.filePath)
      guard let markdownText = try? readText(sourcePath),
            let pageText = try? readText(pagePath) else {
        report.failures.append("\(pair.sourcePath): unable to read source or page")
        continue
      }
      let markdown = parseMarkdownEvents(markdownText)
      let pairContentLines = markdown.events.filter { $0.isContent }.count
      let pairTypedHeadings = markdown.events.filter { $0.isHeading }.count
      totalContentLines += pairContentLines
      totalTypedHeadings += pairTypedHeadings

      var effectivePage = pageText
      do {
        let rewritten = try rewrittenDocKitPage(markdown: markdownText, existingPage: pageText)
        if rewritten != pageText {
          try rewritten.write(toFile: pagePath, atomically: true, encoding: .utf8)
          report.rewrittenPages.append(pair.filePath)
          effectivePage = rewritten
        } else {
          report.unchangedPairs += 1
        }
      } catch {
        report.failures.append("\(pair.sourcePath): \(error)")
        if let existingShape = parsePageEvents(pageText),
           let firstHeading = markdown.firstHeadingText,
           existingShape.title == firstHeading {
          exactTitles += 1
        }
        continue
      }

      if let firstHeading = markdown.firstHeadingText,
         let shape = parsePageEvents(effectivePage),
         shape.title == firstHeading {
        exactTitles += 1
      }

      if pairContentLines != pair.recordedContentLines || pairTypedHeadings != pair.recordedTypedHeadings {
        let carriedUnit = pairContentLines == 1 ? "carried line" : "carried lines"
        // Per-pair entries carry plain digits rather than the comma-grouped
        // aggregate prose spelling: the audited entry pattern is exactly
        // `([0-9]+) carried lines`, so a grouped count would silently drop the
        // pair out of the strict map the audit parses.
        var replacement = "`\(pair.sourcePath)` — \(pairContentLines) \(carriedUnit)"
        if pairTypedHeadings > 0 {
          let headingUnit = pairTypedHeadings == 1 ? "typed heading" : "typed headings"
          replacement += ", \(pairTypedHeadings) \(headingUnit)"
        }
        recounts.append((sourcePath: pair.sourcePath, replacement: replacement))
        report.recountedPairs.append(pair.sourcePath)
      }
    }

    // The conversion ledgers are re-read after the pair loop rather than
    // patched in memory: `docs/README.md` converts into the central index
    // itself, so re-emitting that pair rewrites the very file the aggregate
    // count update is about to patch, and writing the stale pre-emission
    // text back would clobber the rewrite it just validated.
    if let reread = try? readText(conversionIntegrityPath) {
      conversionIntegrity = reread
    }
    if let reread = try? readText(indexPath) {
      indexText = reread
    }

    for (sourcePath, replacement) in recounts {
      let entryPattern = "`\(NSRegularExpression.escapedPattern(for: sourcePath))` — [0-9,]+ carried lines?(?:, [0-9,]+ typed headings?)?"
      conversionIntegrity = replaceFirstCount(in: conversionIntegrity, pattern: entryPattern, replacement: replacement)
    }

    let totals: [(pattern: String, replacement: String)] = [
      (#"[0-9,]+ ordered nonheading content lines"#, "\(commaGrouped(totalContentLines)) ordered nonheading content lines"),
      (#"[0-9]+ typed lower-level headings"#, "\(totalTypedHeadings) typed lower-level headings"),
      (#"[0-9]+ exact first-heading page titles"#, "\(exactTitles) exact first-heading page titles"),
    ]
    for (pattern, replacement) in totals {
      conversionIntegrity = replaceFirstCount(in: conversionIntegrity, pattern: pattern, replacement: replacement)
      indexText = replaceFirstCount(in: indexText, pattern: pattern, replacement: replacement)
    }

    try? conversionIntegrity.write(toFile: conversionIntegrityPath, atomically: true, encoding: .utf8)
    try? indexText.write(toFile: indexPath, atomically: true, encoding: .utf8)
    return report
  }

  static func documentedDecisionShardCounts(in catalogueText: String) -> [String: Int] {
    var result: [String: Int] = [:]
    for match in decisionShardCountExpression.matches(in: catalogueText) {
      guard let shard = capture(match, 1, in: catalogueText),
            let countText = capture(match, 2, in: catalogueText),
            let count = Int(countText) else { continue }
      result[shard] = count
    }
    return result
  }

  static func summarize(_ values: Set<String>, limit: Int = 8) -> String {
    values.sorted().prefix(limit).joined(separator: ", ")
  }

  public func discoverTarwinRoot(from startPath: String) -> String? {
    var directory = URL(fileURLWithPath: startPath).standardizedFileURL
    while true {
      let direct = directory.appendingPathComponent("documentation/validation/ConversionIntegrity.swift").path
      if FileManager.default.fileExists(atPath: direct) {
        return directory.path
      }
      let nestedTarwin = directory.appendingPathComponent("tessera-packages/tarwin")
      let nested = nestedTarwin.appendingPathComponent("documentation/validation/ConversionIntegrity.swift").path
      if FileManager.default.fileExists(atPath: nested) {
        return nestedTarwin.path
      }
      let parent = directory.deletingLastPathComponent()
      if parent.path == directory.path { return nil }
      directory = parent
    }
  }

  /// Run the complete audit. The optional `--tarwin-root` argument points at
  /// `tessera-packages/tarwin`; without it the verifier discovers that root by
  /// walking upward from the invocation directory, so no machine-specific path
  /// is embedded in the tool. `--benchmark` performs the same audit and prints
  /// the elapsed time with the audited scale dimensions.
  public mutating func run(arguments: [String]) -> Int {
    var explicitRoot: String?
    var benchmark = false
    var emitIntegration = false
    var index = 1
    while index < arguments.count {
      let argument = arguments[index]
      if argument == "--help" {
        print("usage: verify-tarwin-documentation-index [--tarwin-root <tessera-packages/tarwin>] [--benchmark] [--emit-integration]")
        return 0
      }
      if argument == "--benchmark" {
        benchmark = true
        index += 1
        continue
      }
      if argument == "--emit-integration" {
        emitIntegration = true
        index += 1
        continue
      }
      if argument == "--tarwin-root" {
        index += 1
        guard index < arguments.count else {
          print("FAIL [arguments] --tarwin-root requires a path")
          return 2
        }
        explicitRoot = arguments[index]
      } else if argument == "-j" || argument == "--jobs" {
        index += 1
        guard index < arguments.count, Int(arguments[index]) != nil else {
          print("FAIL [arguments] \(argument) requires a numeric job count when injected by the SwiftPM runner")
          return 2
        }
      } else if argument.hasPrefix("--jobs=") {
        guard Int(argument.dropFirst("--jobs=".count)) != nil else {
          print("FAIL [arguments] --jobs requires a numeric job count when injected by the SwiftPM runner")
          return 2
        }
      } else if argument == "-Xswiftc" {
        index += 1
        guard index < arguments.count else {
          print("FAIL [arguments] -Xswiftc requires a value when injected by the SwiftPM runner")
          return 2
        }
      } else if argument.hasPrefix("--tarwin-root=") {
        explicitRoot = String(argument.dropFirst("--tarwin-root=".count))
      } else {
        print("FAIL [arguments] unknown argument \(Self.debug(argument))")
        return 2
      }
      index += 1
    }

    let start = FileManager.default.currentDirectoryPath
    guard let tarwinRoot = explicitRoot ?? discoverTarwinRoot(from: start) else {
      print("FAIL [root] could not discover tessera-packages/tarwin above \(Self.debug(start)); pass --tarwin-root")
      return 2
    }

    let auditStarted = Date()
    verify(tarwinRoot: tarwinRoot)
    if emitIntegration {
      let documentationRoot = Self.path(tarwinRoot, "documentation")
      let indexPath = Self.path(documentationRoot, "TarwinDocumentationIndex.swift")
      if let indexText = try? Self.readText(indexPath) {
        let integration = Self.catalogueIntegration(indexText: indexText, documentationRoot: documentationRoot)
        print(Self.renderCatalogueIntegration(integration), terminator: "")
      } else {
        print("integration: unable to read the central index at \(Self.debug(indexPath))")
      }
    }
    if benchmark {
      let elapsedMilliseconds = Int((Date().timeIntervalSince(auditStarted) * 1000).rounded())
      print(Self.benchmarkReport(elapsedMilliseconds: elapsedMilliseconds, statistics: statistics))
    }
    if failures.isEmpty {
      print("PASS: Tarwin documentation index and operator conversion audit satisfied")
      return 0
    }
    print("FAIL: \(failures.count) documentation-index audit check groups failed")
    return 1
  }

  mutating func verify(tarwinRoot: String) {
    statistics = AuditStatistics()
    let documentationRoot = Self.path(tarwinRoot, "documentation")
    let repositoryRoot = URL(fileURLWithPath: tarwinRoot, isDirectory: true)
      .deletingLastPathComponent().deletingLastPathComponent()
    let migratedRoot = repositoryRoot.appendingPathComponent("docs/tessera-packages/Sources/TesseraPackagesDocumentation")
    let migratedBook = migratedRoot.appendingPathComponent("TarwinDesignDecisions.swift")
    let usesTypedCatalogue = FileManager.default.fileExists(atPath: migratedBook.path)
    let conversionIntegrityPath = Self.path(documentationRoot, "validation/ConversionIntegrity.swift")
    let indexPath = Self.path(documentationRoot, "TarwinDocumentationIndex.swift")

    do {
      let conversionIntegrity = try Self.readText(conversionIntegrityPath)
      let indexText = try Self.readText(indexPath)
      let pairs = Self.parsePairs(in: conversionIntegrity)
      if pairs.isEmpty {
        fail("source-map", "no source/page pairs were parsed from ConversionIntegrity.swift")
        return
      }

      let totals = verifyPairs(
        pairs,
        tarwinRoot: tarwinRoot,
        documentationRoot: documentationRoot
      )
      if !usesTypedCatalogue {
        verifyDocumentedTotals(
          label: "conversion-integrity",
          text: conversionIntegrity,
          totals: totals
        )
        verifyDocumentedTotals(
          label: "central-index",
          text: indexText,
          totals: totals
        )
      }
      let markdownSourceCount = verifyMarkdownInventory(indexText: indexText, tarwinRoot: tarwinRoot)
      verifyConversionStates(
        indexText: indexText,
        pairs: pairs,
        documentationRoot: documentationRoot,
        verifyDocumentedCounts: !usesTypedCatalogue
      )
      let catalogueInventory = verifyCatalogue(
        indexText: indexText,
        conversionIntegrityText: conversionIntegrity,
        documentationRoot: documentationRoot,
        migratedRoot: usesTypedCatalogue ? migratedRoot.deletingLastPathComponent() : nil
      )
      statistics = AuditStatistics(
        markdownSources: markdownSourceCount,
        strictSourcePagePairs: totals.pairs,
        carriedContentLines: totals.contentLines,
        typedHeadings: totals.typedHeadings,
        documentationPageUnits: catalogueInventory.pageUnitCount
      )
    } catch {
      fail("read", "unable to read conversion ledgers under \(Self.debug(tarwinRoot)): \(error.localizedDescription)")
    }
  }

  mutating func verifyPairs(
    _ pairs: [Pair],
    tarwinRoot: String,
    documentationRoot: String
  ) -> ConversionTotals {
    var seenSources = Set<String>()
    var contentLines = 0
    var typedHeadings = 0
    var exactTitles = 0

    for pair in pairs {
      let check = "pair:\(pair.sourcePath)"
      if !seenSources.insert(pair.sourcePath).inserted {
        fail(check, "duplicate source in the conversion map")
      }

      do {
        let source = try Self.readText(Self.path(tarwinRoot, pair.sourcePath))
        let pageText = try Self.readText(Self.path(documentationRoot, pair.filePath))
        let markdown = Self.parseMarkdownEvents(source)
        guard let page = Self.parsePageEvents(pageText) else {
          fail(check, "could not parse the DocKit page annotation or event stream in \(pair.filePath)")
          continue
        }

        if markdown.firstHeadingLevel != 1 {
          fail(check, "first markdown heading is level \(markdown.firstHeadingLevel.map { String($0) } ?? "missing"), not #")
        }
        if let firstHeading = markdown.firstHeadingText, firstHeading == page.title {
          exactTitles += 1
        } else {
          fail(
            check,
            "page title \(Self.debug(page.title)) does not equal first heading \(Self.debug(markdown.firstHeadingText ?? "<missing>"))"
          )
        }
        if page.path != pair.pagePath {
          fail(check, "page path \(Self.debug(page.path)) does not equal map path \(Self.debug(pair.pagePath))")
        }

        let pairContentLines = markdown.events.filter { $0.isContent }.count
        let pairTypedHeadings = markdown.events.filter { $0.isHeading }.count
        contentLines += pairContentLines
        typedHeadings += pairTypedHeadings

        if pairContentLines != pair.recordedContentLines {
          fail(
            check,
            "map records \(pair.recordedContentLines) carried lines but the source carries \(pairContentLines)"
          )
        }
        if pairTypedHeadings != pair.recordedTypedHeadings {
          fail(
            check,
            "map records \(pair.recordedTypedHeadings) typed headings but the source carries \(pairTypedHeadings)"
          )
        }
        if markdown.events.contains(where: { event in
          if case let .heading(level, _) = event { return level < 1 }
          return false
        }) {
          fail(check, "a level-one markdown heading after the page title cannot map to a typed DocKit heading")
        }

        if let mismatch = Self.firstMismatch(expected: markdown.events, actual: page.events) {
          let expectedDescription = mismatch.expected?.debugDescription ?? "<missing>"
          let actualDescription = mismatch.actual?.debugDescription ?? "<missing>"
          fail(
            check,
            "event stream diverges at index \(mismatch.index): expected \(expectedDescription), page has \(actualDescription)"
          )
        } else {
          for (eventIndex, event) in markdown.events.enumerated() {
            guard case let .heading(_, text) = event else { continue }
            guard let headingAnchor = page.headingAnchors.first(where: { $0.eventOffset == eventIndex }) else {
              fail(check, "typed heading \(Self.debug(text)) has no recoverable table-of-contents anchor metadata")
              continue
            }
            guard let anchor = headingAnchor.anchor else {
              fail(check, "typed heading \(Self.debug(text)) has no stable table-of-contents anchor")
              continue
            }
            let expectedAnchor = Self.docSlug(text)
            if anchor != expectedAnchor {
              fail(
                check,
                "typed heading \(Self.debug(text)) anchor \(Self.debug(anchor)) does not equal the deterministic DocKit slug \(Self.debug(expectedAnchor))"
              )
            }
          }

          if let interleaved = page.additiveNodeLocations.first(where: { $0.eventOffset < markdown.events.count }) {
            fail(
              check,
              "\(interleaved.component) additive prose is interleaved after \(interleaved.eventOffset) of \(markdown.events.count) source events; conversion and integration prose may follow the complete source sequence, never split it"
            )
          }

          let carriesAdditiveAfterSource = page.events.count > markdown.events.count ||
            page.additiveNodeLocations.contains(where: { $0.eventOffset >= markdown.events.count })
          if carriesAdditiveAfterSource, !pageText.contains(Self.conversionSourceEndMarker) {
            fail(
              check,
              "page carries additive material after the complete source sequence without the \(Self.conversionSourceEndMarker) boundary; mechanical conversion would not know what to preserve"
            )
          }

          var additiveHeadingSeen = false
          var unheadedAdditiveLine: String?
          for event in page.events.dropFirst(markdown.events.count) {
            switch event {
            case .heading:
              additiveHeadingSeen = true
            case let .content(line):
              if !additiveHeadingSeen {
                unheadedAdditiveLine = line
              }
            }
            if unheadedAdditiveLine != nil { break }
          }
          if let line = unheadedAdditiveLine {
            fail(
              check,
              "page carries unheaded additive markdown after the complete source sequence: \(Self.debug(line)); additive prose must start behind a typed DocKit heading so source drift cannot masquerade as conversion"
            )
          }
        }
      } catch {
        fail(check, "unable to read source or page: \(error.localizedDescription)")
      }
    }

    return ConversionTotals(
      pairs: pairs.count,
      contentLines: contentLines,
      exactTitles: exactTitles,
      typedHeadings: typedHeadings
    )
  }

  mutating func verifyDocumentedTotal(
    label: String,
    text: String,
    expression: RegularExpression,
    actual: Int,
    name: String
  ) {
    guard let documented = Self.integerCapture(expression, in: text) else {
      fail(label, "missing documented \(name) count")
      return
    }
    if documented != actual {
      fail(label, "documented \(name) count \(Self.commaGrouped(documented)) differs from audited \(Self.commaGrouped(actual))")
    }
  }

  mutating func verifyDocumentedTotals(label: String, text: String, totals: ConversionTotals) {
    verifyDocumentedTotal(
      label: label,
      text: text,
      expression: Self.sourcePairCountExpression,
      actual: totals.pairs,
      name: "source/page-pair"
    )
    verifyDocumentedTotal(
      label: label,
      text: text,
      expression: Self.contentLineCountExpression,
      actual: totals.contentLines,
      name: "content-line"
    )
    verifyDocumentedTotal(
      label: label,
      text: text,
      expression: Self.exactTitleCountExpression,
      actual: totals.exactTitles,
      name: "exact-title"
    )
    verifyDocumentedTotal(
      label: label,
      text: text,
      expression: Self.typedHeadingCountExpression,
      actual: totals.typedHeadings,
      name: "typed-heading"
    )
  }

  @discardableResult
  mutating func verifyMarkdownInventory(indexText: String, tarwinRoot: String) -> Int {
    let actual = Set(Self.markdownFiles(under: tarwinRoot))
    let ledger = Self.ledgerMarkdownSources(in: indexText)
    let missing = actual.subtracting(ledger)
    let stale = ledger.subtracting(actual)
    if !missing.isEmpty {
      fail("markdown-inventory", "\(missing.count) markdown files are absent from the conversion ledger: \(Self.summarize(missing))")
    }
    if !stale.isEmpty {
      fail("markdown-inventory", "\(stale.count) conversion-ledger entries name absent markdown files: \(Self.summarize(stale))")
    }
    return actual.count
  }

  static func stateCounts(of entries: [ConversionLedgerEntry]) -> ConversionStateCounts {
    var result = ConversionStateCounts(total: 0, converted: 0, inProgress: 0, pending: 0)
    for entry in entries {
      result.total += 1
      switch entry.disposition {
      case .converted: result.converted += 1
      case .inProgress: result.inProgress += 1
      case .pending: result.pending += 1
      case .unrecognized: break
      }
    }
    return result
  }

  mutating func verifyDocumentedStateCounts(indexText: String, actual: ConversionStateCounts) {
    guard let match = Self.conversionStateCountExpression.firstMatch(in: indexText),
          let totalText = Self.capture(match, 1, in: indexText),
          let convertedText = Self.capture(match, 2, in: indexText),
          let inProgressText = Self.capture(match, 3, in: indexText),
          let pendingText = Self.capture(match, 4, in: indexText),
          let total = Int(totalText.filter { $0 != "," }),
          let converted = Int(convertedText.filter { $0 != "," }),
          let inProgress = Int(inProgressText.filter { $0 != "," }),
          let pending = Int(pendingText.filter { $0 != "," }) else {
      fail("conversion-states", "missing documented markdown conversion-state counts")
      return
    }
    let documented = ConversionStateCounts(
      total: total,
      converted: converted,
      inProgress: inProgress,
      pending: pending
    )
    if documented.total != actual.total ||
        documented.converted != actual.converted ||
        documented.inProgress != actual.inProgress ||
        documented.pending != actual.pending {
      fail(
        "conversion-states",
        "documented conversion-state counts \(documented.total)/\(documented.converted)/\(documented.inProgress)/\(documented.pending) differ from audited \(actual.total)/\(actual.converted)/\(actual.inProgress)/\(actual.pending) (total/converted/in-progress/pending)"
      )
    }
  }

  /// Check the central ledger's per-source conversion state machine. Strict
  /// one-page conversions must be in the executable source-pair map. A
  /// converted source outside that map is valid only when a conversion-
  /// integrity page in the documentation tree names the source as the owner
  /// of its shard-specific contract.
  mutating func verifyConversionStates(indexText: String, pairs: [Pair], documentationRoot: String, verifyDocumentedCounts: Bool = true) {
    let entries = Self.parseLedgerEntries(in: indexText)
    var seenSources = Set<String>()
    var entriesBySource: [String: ConversionLedgerEntry] = [:]
    for entry in entries {
      if !seenSources.insert(entry.sourcePath).inserted {
        fail("conversion-states", "duplicate conversion-ledger entry for \(entry.sourcePath)")
      }
      entriesBySource[entry.sourcePath] = entry
      if case let .unrecognized(text) = entry.disposition {
        fail("conversion-states", "conversion-ledger entry for \(entry.sourcePath) has no converted, in-progress or pending state: \(Self.debug(text))")
      }
    }

    let actualCounts = Self.stateCounts(of: entries)
    if verifyDocumentedCounts { verifyDocumentedStateCounts(indexText: indexText, actual: actualCounts) }

    var seenPairFiles = Set<String>()
    var seenPairPages = Set<String>()
    for pair in pairs {
      if !seenPairFiles.insert(pair.filePath).inserted {
        fail("conversion-states", "duplicate strict conversion file \(pair.filePath) in the source-pair map")
      }
      if !seenPairPages.insert(pair.pagePath).inserted {
        fail("conversion-states", "duplicate strict conversion page \(pair.pagePath) in the source-pair map")
      }
    }

    let pairSources = Set(pairs.map(\.sourcePath))
    var convertedOutsideStrictMap = Set<String>()
    for entry in entries {
      let inStrictMap = pairSources.contains(entry.sourcePath)
      switch entry.disposition {
      case .converted:
        if !inStrictMap {
          convertedOutsideStrictMap.insert(entry.sourcePath)
        }
      case .inProgress, .pending:
        if inStrictMap {
          fail("conversion-states", "\(entry.sourcePath) is not marked converted but appears in the strict source-pair map")
        }
      case .unrecognized:
        break
      }
    }

    for pair in pairs {
      guard let entry = entriesBySource[pair.sourcePath] else {
        fail("conversion-states", "strict source-pair map entry \(pair.sourcePath) is absent from the central conversion ledger")
        continue
      }
      if entry.disposition != .converted {
        fail("conversion-states", "strict source-pair map entry \(pair.sourcePath) is not marked converted in the central ledger")
      }
      if !entry.text.contains("`\(pair.filePath)`") {
        fail("conversion-states", "central conversion entry for \(pair.sourcePath) does not name the strict conversion file `\(pair.filePath)`")
      }
      if !entry.text.contains("`\(pair.pagePath)`") {
        fail("conversion-states", "central conversion entry for \(pair.sourcePath) does not name the strict conversion page `\(pair.pagePath)`")
      }
    }

    var integrityTexts: [(file: String, text: String)] = []
    for file in Self.conversionIntegrityFiles(under: documentationRoot) where file != "validation/ConversionIntegrity.swift" {
      if let text = try? Self.readText(Self.path(documentationRoot, file)), Self.parsePageAnnotation(text) != nil {
        integrityTexts.append((file: file, text: text))
      }
    }
    for source in convertedOutsideStrictMap.sorted() {
      let owner = integrityTexts.first { integrity in
        integrity.text.contains("`\(source)`") || integrity.text.contains("tessera-packages/tarwin/\(source)")
      }
      if owner == nil {
        fail("conversion-states", "\(source) is marked converted outside the strict source-pair map but no conversion-integrity page names that source")
      }
    }
  }

  /// Check the catalogue's machine-readable integration contract: every
  /// individually catalogued page names exactly the title and DocKit path of
  /// the `@DocPage` annotation in the file it names. Decision-row pages are
  /// intentionally represented by shard counts rather than row-by-row
  /// navigation entries.
  mutating func verifyCatalogueEntryDetails(
    indexText: String,
    inventory: CatalogueInventory
  ) {
    let entries = Self.parseCatalogueEntries(in: indexText)
    var seenFiles = Set<String>()
    var seenPagePaths = Set<String>()
    for entry in entries {
      if !seenFiles.insert(entry.filePath).inserted {
        fail("catalogue-details", "duplicate catalogue file entry \(entry.filePath)")
      }
      if !seenPagePaths.insert(entry.pagePath).inserted {
        fail("catalogue-details", "duplicate catalogue page path \(entry.pagePath)")
      }

      let representedIndividually = inventory.nonDecisionPages.contains(entry.filePath) ||
        inventory.decisionRootPages.contains(entry.filePath)
      guard representedIndividually else { continue }

      guard let page = inventory.pageAnnotations[entry.filePath] else {
        fail("catalogue-details", "could not parse the DocKit page annotation in \(entry.filePath)")
        continue
      }
      if !entry.usesTypedLink {
        fail(
          "catalogue-details",
          "catalogue row for \(entry.filePath) is plain text rather than typed DocLink navigation"
        )
      }
      if entry.visiblePagePath != entry.pagePath {
        fail(
          "catalogue-details",
          "catalogue destination \(Self.debug(entry.pagePath)) for \(entry.filePath) differs from its visible path \(Self.debug(entry.visiblePagePath))"
        )
      }
      if page.title != entry.title {
        fail(
          "catalogue-details",
          "catalogue title \(Self.debug(entry.title)) for \(entry.filePath) differs from the page title \(Self.debug(page.title))"
        )
      }
      if page.path != entry.pagePath {
        fail(
          "catalogue-details",
          "catalogue path \(Self.debug(entry.pagePath)) for \(entry.filePath) differs from the page path \(Self.debug(page.path))"
        )
      }
    }
  }

  /// Verify that migrated typed links name an article placed in a book.
  /// Read one source at a time so memory stays bounded by the largest page.
  static func migratedCatalogueProblems(indexText: String, sourceRoot: URL) throws -> [String] {
    guard let files = FileManager.default.enumerator(at: sourceRoot, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) else {
      throw CocoaError(.fileReadNoSuchFile)
    }
    let articlePattern = RegularExpression(#"\b(?:enum|struct|class)\s+(\w+)\s*:\s*Doc(?:Sectioned)?Article\b"#)
    let bookPattern = RegularExpression(#"\b(?:enum|struct|class)\s+\w+\s*:\s*DocBook\b"#)
    let referencePattern = RegularExpression(#"\b(\w+)\.self\b"#)
    let linkPattern = RegularExpression(#"DocLink\(\s*to:\s*(\w+)\.self\s*\)"#)
    var articles: [String: Int] = [:]
    var placements: [String: Int] = [:]
    var decisionPages = Set<String>()
    for case let file as URL in files where file.pathExtension == "swift" {
      guard try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
      let source = try String(contentsOf: file, encoding: .utf8)
      for match in articlePattern.matches(in: source) {
        if let name = capture(match, 1, in: source) { articles[name, default: 0] += 1 }
      }
      if bookPattern.firstMatch(in: source) != nil {
        for match in referencePattern.matches(in: source) {
          if let name = capture(match, 1, in: source) {
            placements[name, default: 0] += 1
            if file.lastPathComponent == "TarwinDesignDecisions.swift" { decisionPages.insert(name) }
          }
        }
      }
    }
    let end = indexText.range(of: #"DocText("Conversion coverage")"#)?.lowerBound ?? indexText.endIndex
    let catalogue = String(indexText[..<end])
    var problems: [String] = []
    var linked = Set<String>()
    for match in linkPattern.matches(in: catalogue) {
      guard let name = capture(match, 1, in: catalogue) else { continue }
      if !linked.insert(name).inserted { problems.append("duplicate typed catalogue link to \(name)") }
      if articles[name] != 1 { problems.append("typed catalogue link to \(name) does not identify exactly one article") }
      if placements[name] != 1 { problems.append("typed catalogue link to \(name) is not placed exactly once in a documentation book") }
    }
    for name in decisionPages where !linked.contains(name) {
      problems.append("decision article \(name) is absent from the catalogue")
    }
    return problems.sorted()
  }

  @discardableResult
  mutating func verifyCatalogue(indexText: String, conversionIntegrityText: String, documentationRoot: String, migratedRoot: URL? = nil) -> CatalogueInventory {
    let treeScan = Self.scanDocumentationTree(under: documentationRoot)
    let inventory = Self.catalogueInventory(scan: treeScan)
    let entries = Self.catalogueEntries(in: indexText)
    let nonDecisionEntries = Set(entries.filter { !$0.hasPrefix("decisions/") })
    let decisionRootEntries = Set(entries.filter { entry in
      entry.hasPrefix("decisions/") && entry.split(separator: "/").count == 2
    })

    if !inventory.malformedAnnotationPages.isEmpty {
      fail("catalogue-annotations", "\(inventory.malformedAnnotationPages.count) DocKit page files have malformed @DocPage annotations: \(Self.summarize(inventory.malformedAnnotationPages))")
    }

    if treeScan.malformedRootAnnotation {
      fail("catalogue-annotations", "TarwinDocumentationIndex.swift has a malformed or missing @DocPage annotation")
    }

    if !treeScan.unannotatedSwiftFiles.isEmpty {
      fail("catalogue-swift-files", "\(treeScan.unannotatedSwiftFiles.count) swift files outside verification host tooling carry no @DocPage annotation and are neither catalogued pages nor exempt audit tools: \(Self.summarize(treeScan.unannotatedSwiftFiles))")
    }

    if !treeScan.invalidVerificationRoots.isEmpty {
      fail("catalogue-verification-tooling", "\(treeScan.invalidVerificationRoots.count) verification directories have no Package.swift host-tool manifest and therefore cannot exempt sources from the documentation page inventory: \(Self.summarize(treeScan.invalidVerificationRoots))")
    }

    let missingNonDecision = inventory.nonDecisionPages.subtracting(nonDecisionEntries)
    let extraNonDecision = nonDecisionEntries.subtracting(inventory.nonDecisionPages)
    if !missingNonDecision.isEmpty {
      fail("catalogue-nondecision", "\(missingNonDecision.count) landed pages are absent from the central catalogue: \(Self.summarize(missingNonDecision))")
    }
    if !extraNonDecision.isEmpty {
      fail("catalogue-nondecision", "\(extraNonDecision.count) central-catalogue entries name absent pages: \(Self.summarize(extraNonDecision))")
    }

    let decisionRowEntries = entries.filter { entry in
      entry.hasPrefix("decisions/") && entry.split(separator: "/").count == 3
    }
    if !decisionRowEntries.isEmpty {
      fail("catalogue-decisions", "\(decisionRowEntries.count) additive decision-row pages are catalogued individually instead of through shard counts: \(Self.summarize(decisionRowEntries))")
    }

    let invalidDecisionEntries = entries.filter { entry in
      guard entry.hasPrefix("decisions/") else { return false }
      let depth = entry.split(separator: "/").count
      return depth != 2 && depth != 3
    }
    if !invalidDecisionEntries.isEmpty {
      fail("catalogue-decisions", "\(invalidDecisionEntries.count) decision catalogue entries are neither shard root pages nor additive row pages: \(Self.summarize(invalidDecisionEntries))")
    }

    if !inventory.unexpectedDecisionPages.isEmpty {
      fail("catalogue-decisions", "\(inventory.unexpectedDecisionPages.count) decision pages are neither shard root pages nor additive row pages: \(Self.summarize(inventory.unexpectedDecisionPages))")
    }

    let missingDecisionRoot = inventory.decisionRootPages.subtracting(decisionRootEntries)
    let extraDecisionRoot = decisionRootEntries.subtracting(inventory.decisionRootPages)
    if !missingDecisionRoot.isEmpty {
      fail("catalogue-decisions", "\(missingDecisionRoot.count) decision root or gateway pages are absent from the catalogue: \(Self.summarize(missingDecisionRoot))")
    }
    if !extraDecisionRoot.isEmpty {
      fail("catalogue-decisions", "\(extraDecisionRoot.count) decision catalogue entries name absent root or gateway pages: \(Self.summarize(extraDecisionRoot))")
    }

    var pagePathOwners: [String: [String]] = [:]
    if let rootAnnotation = treeScan.rootAnnotation {
      pagePathOwners[rootAnnotation.path, default: []].append("TarwinDocumentationIndex.swift")
    }
    for (file, annotation) in inventory.pageAnnotations {
      pagePathOwners[annotation.path, default: []].append(file)
    }
    let duplicatePagePaths = pagePathOwners.filter { $0.value.count > 1 }
    if !duplicatePagePaths.isEmpty {
      let summary = duplicatePagePaths.keys.sorted().prefix(8).map { path in
        "\(path): \(pagePathOwners[path]?.sorted().joined(separator: ", ") ?? "")"
      }.joined(separator: "; ")
      fail("catalogue-page-paths", "\(duplicatePagePaths.count) DocKit page paths have multiple page files: \(summary)")
    }

    verifyCatalogueEntryDetails(indexText: indexText, inventory: inventory)

    if let migratedRoot {
      do {
        for problem in try Self.migratedCatalogueProblems(indexText: indexText, sourceRoot: migratedRoot) {
          fail("catalogue-typed-links", problem)
        }
      } catch {
        fail("catalogue-typed-links", "unable to read typed documentation catalogue: \(error.localizedDescription)")
      }
      return inventory
    }

    verifyDocumentedTotal(
      label: "catalogue-counts",
      text: indexText,
      expression: Self.nonDecisionCatalogueCountExpression,
      actual: inventory.nonDecisionPages.count,
      name: "non-decision-page"
    )
    let gatewayPageCount = inventory.decisionRootPages.filter { page in
      page.split(separator: "/").last?.hasPrefix("DecisionShard") == true
    }.count
    verifyDocumentedTotal(
      label: "catalogue-counts",
      text: indexText,
      expression: Self.decisionRootCountExpression,
      actual: inventory.decisionRootPages.count - gatewayPageCount,
      name: "decision-root"
    )
    verifyDocumentedTotal(
      label: "catalogue-counts",
      text: indexText,
      expression: Self.decisionGatewayCountExpression,
      actual: gatewayPageCount,
      name: "decision-gateway"
    )
    let rowPageTotal = inventory.decisionRowCounts.values.reduce(0, +)
    verifyDocumentedTotal(
      label: "catalogue-counts",
      text: indexText,
      expression: Self.decisionRowCountExpression,
      actual: rowPageTotal,
      name: "decision-row"
    )
    verifyDocumentedTotal(
      label: "render-count",
      text: indexText,
      expression: Self.pageUnitCountExpression,
      actual: inventory.pageUnitCount,
      name: "page-unit"
    )
    verifyDocumentedTotal(
      label: "conversion-render-count",
      text: conversionIntegrityText,
      expression: Self.conversionPageUnitCountExpression,
      actual: inventory.pageUnitCount,
      name: "page-unit"
    )

    let conversionHeading = #"DocText("Conversion coverage")"#
    let endIndex = indexText.range(of: conversionHeading)?.lowerBound ?? indexText.endIndex
    let catalogueText = String(indexText[..<endIndex])
    let documentedShards = Self.documentedDecisionShardCounts(in: catalogueText)
    let documentedShardRecordCount = Self.decisionShardCountExpression.matches(in: catalogueText).count
    if documentedShardRecordCount != documentedShards.count {
      fail("catalogue-decision-shards", "duplicate decision row shard count entries in the central catalogue")
    }
    if documentedShards != inventory.decisionRowCounts {
      let keys = Set(documentedShards.keys).union(inventory.decisionRowCounts.keys)
      let differences = keys.filter { documentedShards[$0] != inventory.decisionRowCounts[$0] }.sorted()
      let summary = differences.prefix(8).map { key in
        "\(key): documented \(documentedShards[key].map(String.init) ?? "absent"), actual \(inventory.decisionRowCounts[key].map(String.init) ?? "absent")"
      }.joined(separator: ", ")
      fail("catalogue-decision-shards", "decision row shard counts differ: \(summary)")
    }
    return inventory
  }
}
