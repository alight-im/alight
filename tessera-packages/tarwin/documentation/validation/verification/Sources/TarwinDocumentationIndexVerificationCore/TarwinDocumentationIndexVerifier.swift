import Foundation

/// Executable checker for the central Tarwin documentation index and the
/// operator-guide conversion map.
///
/// The verifier intentionally reads the conversion contract from the landed
/// DocKit pages rather than carrying a second hand-maintained manifest. It
/// proves four separate properties: the source/page map is complete and well
/// formed, every converted markdown event survives in order, the aggregate
/// audit numbers in both ledgers match the tree, and the central catalogue
/// names every non-decision page plus the current additive decision-shard
/// inventory.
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

  public struct PageShape {
    public var title: String
    public var path: String
    public var events: [Event]
  }

  public struct ConversionTotals {
    var pairs: Int
    var contentLines: Int
    var exactTitles: Int
    var typedHeadings: Int
  }

  public struct CatalogueInventory {
    var nonDecisionPages: Set<String>
    var decisionRootPages: Set<String>
    var decisionRowCounts: [String: Int]
    var pageUnitCount: Int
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
    #"`([^`]+\.md)` — ([0-9]+) carried lines?(?:, ([0-9]+) typed headings?)?, page `([^`]+)`, `([^`]+\.swift)`\."#
  )
  static let pageExpression = RegularExpression(
    ##"@DocPage\(title: "((?:\\.|[^"])*)", path: "([^"]+)"\)"##
  )
  static let typedHeadingExpression = RegularExpression(
    #"DocText\("((?:\\.|[^"])*)"\)\s*\.docHeading\(([0-9]+)\)"#
  )
  static let catalogueFileExpression = RegularExpression(
    #"— `([^`]+\.swift)`\."#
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
  static let decisionRowCountExpression = RegularExpression(
    #"prefix shards carrying ([0-9,]+) row pages"#
  )
  static let decisionShardCountExpression = RegularExpression(
    #"`decisions/([a-z0-9]+)` \(([0-9]+) pages?\)"#
  )

  public private(set) var failures: [Failure] = []

  public init() {}

  mutating func fail(_ check: String, _ message: String) {
    failures.append(Failure(check: check, message: message))
    print("FAIL [\(check)] \(message)")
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

    for line in markdown.components(separatedBy: "\n") {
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

  /// Parse the visible conversion event stream of a DocKit page in source
  /// order. Raw `DocMarkdown` payloads contribute their nonblank lines;
  /// `DocText(...).docHeading(...)` nodes contribute typed heading events.
  public static func parsePageEvents(_ page: String) -> PageShape? {
    guard let pageMatch = pageExpression.firstMatch(in: page),
          let rawTitle = capture(pageMatch, 1, in: page),
          let pagePath = capture(pageMatch, 2, in: page) else {
      return nil
    }

    var events: [Event] = []
    let lines = page.components(separatedBy: "\n")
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
        events.append(.heading(level: level, text: swiftUnescape(rawText)))
      }
      index += 1
    }

    return PageShape(
      title: swiftUnescape(rawTitle),
      path: pagePath,
      events: events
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
      if relative.hasSuffix(".md") || relative.hasSuffix(".markdown") {
        result.append(relative)
      }
    }
    return result.sorted()
  }

  static func documentationPageFiles(under root: String) -> [String] {
    guard let enumerator = FileManager.default.enumerator(atPath: root) else { return [] }
    var result: [String] = []
    for case let relative as String in enumerator {
      let components = relative.split(separator: "/").map(String.init)
      if components.contains(".build") || components.contains(".git") {
        enumerator.skipDescendants()
        continue
      }
      guard relative.hasSuffix(".swift"), relative != "TarwinDocumentationIndex.swift" else { continue }
      let fullPath = path(root, relative)
      guard let text = try? readText(fullPath) else { continue }
      if text.components(separatedBy: "\n").contains(where: { $0.hasPrefix("@DocPage(") }) {
        result.append(relative)
      }
    }
    return result.sorted()
  }

  static func ledgerMarkdownSources(in indexText: String) -> Set<String> {
    var result = Set<String>()
    for rawLine in indexText.components(separatedBy: "\n") {
      let line = rawLine.trimmingCharacters(in: .whitespaces)
      guard line.hasPrefix("`"), line.contains("` — ") else { continue }
      guard let closing = line.dropFirst().firstIndex(of: "`") else { continue }
      let source = String(line.dropFirst()[..<closing])
      if source.hasSuffix(".md") || source.hasSuffix(".markdown") {
        result.insert(source)
      }
    }
    return result
  }

  static func catalogueInventory(documentationRoot: String) -> CatalogueInventory {
    let pages = documentationPageFiles(under: documentationRoot)
    var nonDecision = Set<String>()
    var decisionRoot = Set<String>()
    var rowCounts: [String: Int] = [:]

    for page in pages {
      guard page.hasPrefix("decisions/") else {
        nonDecision.insert(page)
        continue
      }
      let parts = page.split(separator: "/").map(String.init)
      if parts.count == 2 {
        decisionRoot.insert(page)
      } else if parts.count == 3 {
        rowCounts[parts[1], default: 0] += 1
      }
    }

    return CatalogueInventory(
      nonDecisionPages: nonDecision,
      decisionRootPages: decisionRoot,
      decisionRowCounts: rowCounts,
      pageUnitCount: pages.count + 1
    )
  }

  static func catalogueEntries(in indexText: String) -> Set<String> {
    let conversionHeading = #"DocText("Conversion coverage")"#
    let endIndex = indexText.range(of: conversionHeading)?.lowerBound ?? indexText.endIndex
    let catalogueText = String(indexText[..<endIndex])
    var result = Set<String>()
    for match in catalogueFileExpression.matches(in: catalogueText) {
      if let file = capture(match, 1, in: catalogueText) {
        result.insert(file)
      }
    }
    return result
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

  func discoverTarwinRoot(from startPath: String) -> String? {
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
  /// is embedded in the tool.
  public mutating func run(arguments: [String]) -> Int {
    var explicitRoot: String?
    var index = 1
    while index < arguments.count {
      let argument = arguments[index]
      if argument == "--help" {
        print("usage: verify-tarwin-documentation-index [--tarwin-root <tessera-packages/tarwin>]")
        return 0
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

    verify(tarwinRoot: tarwinRoot)
    if failures.isEmpty {
      print("PASS: Tarwin documentation index and operator conversion audit satisfied")
      return 0
    }
    print("FAIL: \(failures.count) documentation-index audit check groups failed")
    return 1
  }

  mutating func verify(tarwinRoot: String) {
    let documentationRoot = Self.path(tarwinRoot, "documentation")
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
      verifyMarkdownInventory(indexText: indexText, tarwinRoot: tarwinRoot)
      verifyCatalogue(
        indexText: indexText,
        conversionIntegrityText: conversionIntegrity,
        documentationRoot: documentationRoot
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

  mutating func verifyMarkdownInventory(indexText: String, tarwinRoot: String) {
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
  }

  mutating func verifyCatalogue(indexText: String, conversionIntegrityText: String, documentationRoot: String) {
    let inventory = Self.catalogueInventory(documentationRoot: documentationRoot)
    let entries = Self.catalogueEntries(in: indexText)
    let nonDecisionEntries = Set(entries.filter { !$0.hasPrefix("decisions/") })
    let decisionRootEntries = Set(entries.filter { entry in
      entry.hasPrefix("decisions/") && entry.split(separator: "/").count == 2
    })

    let missingNonDecision = inventory.nonDecisionPages.subtracting(nonDecisionEntries)
    let extraNonDecision = nonDecisionEntries.subtracting(inventory.nonDecisionPages)
    if !missingNonDecision.isEmpty {
      fail("catalogue-nondecision", "\(missingNonDecision.count) landed pages are absent from the central catalogue: \(Self.summarize(missingNonDecision))")
    }
    if !extraNonDecision.isEmpty {
      fail("catalogue-nondecision", "\(extraNonDecision.count) central-catalogue entries name absent pages: \(Self.summarize(extraNonDecision))")
    }

    let missingDecisionRoot = inventory.decisionRootPages.subtracting(decisionRootEntries)
    let extraDecisionRoot = decisionRootEntries.subtracting(inventory.decisionRootPages)
    if !missingDecisionRoot.isEmpty {
      fail("catalogue-decisions", "\(missingDecisionRoot.count) decision root or gateway pages are absent from the catalogue: \(Self.summarize(missingDecisionRoot))")
    }
    if !extraDecisionRoot.isEmpty {
      fail("catalogue-decisions", "\(extraDecisionRoot.count) decision catalogue entries name absent root or gateway pages: \(Self.summarize(extraDecisionRoot))")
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
    if documentedShards != inventory.decisionRowCounts {
      let keys = Set(documentedShards.keys).union(inventory.decisionRowCounts.keys)
      let differences = keys.filter { documentedShards[$0] != inventory.decisionRowCounts[$0] }.sorted()
      let summary = differences.prefix(8).map { key in
        "\(key): documented \(documentedShards[key].map(String.init) ?? "absent"), actual \(inventory.decisionRowCounts[key].map(String.init) ?? "absent")"
      }.joined(separator: ", ")
      fail("catalogue-decision-shards", "decision row shard counts differ: \(summary)")
    }
  }
}
