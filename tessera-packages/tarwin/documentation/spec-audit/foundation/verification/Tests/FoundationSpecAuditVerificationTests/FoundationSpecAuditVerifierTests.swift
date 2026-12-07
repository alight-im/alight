import Foundation
import XCTest

@testable import FoundationSpecAuditVerificationCore

final class FoundationSpecAuditVerifierTests: XCTestCase {
  func testMarkdownTransformationPreservesNestingContinuationAndProvenance() {
    var verifier = FoundationSpecAuditVerifier()
    let nodes = verifier.transformBody([
      "- top requirement",
      "  continued evidence",
      "",
      "  - nested citation",
      "    nested continuation",
      "  parent resumes",
      "    deeper parent continuation",
      "",
      "- next requirement",
    ], firstSourceLine: 10)

    XCTAssertEqual(nodes.count, 4)
    XCTAssertEqual(nodes[0].level, 0)
    XCTAssertEqual(nodes[0].lines, ["top requirement", "  continued evidence"])
    XCTAssertEqual(nodes[0].sourceStart, 10)
    XCTAssertEqual(nodes[0].sourceEnd, 11)
    XCTAssertEqual(nodes[1].level, 1)
    XCTAssertEqual(nodes[1].lines, ["nested citation", "    nested continuation"])
    XCTAssertEqual(nodes[1].sourceStart, 13)
    XCTAssertEqual(nodes[1].sourceEnd, 14)
    XCTAssertNil(nodes[2].level)
    XCTAssertEqual(nodes[2].continuationLevel, 0)
    XCTAssertEqual(nodes[2].lines, ["parent resumes", "  deeper parent continuation"])
    XCTAssertEqual(nodes[2].sourceStart, 15)
    XCTAssertEqual(nodes[2].sourceEnd, 16)
    XCTAssertEqual(nodes[3].level, 0)
    XCTAssertEqual(nodes[3].lines, ["next requirement"])
    XCTAssertEqual(nodes[3].sourceStart, 18)
    XCTAssertEqual(nodes[3].sourceEnd, 18)
    XCTAssertTrue(verifier.failures.isEmpty, failureText(verifier))
  }

  func testMarkdownTransformationPreservesUnbulletedInformativeBody() {
    var verifier = FoundationSpecAuditVerifier()
    let nodes = verifier.transformBody([
      "Terminology is informative prose.",
      "wrapped without list markers.",
      "",
      "A second hard-wrapped row remains in the same node.",
    ], firstSourceLine: 20)

    XCTAssertEqual(nodes.count, 1)
    XCTAssertNil(nodes[0].level)
    XCTAssertNil(nodes[0].continuationLevel)
    XCTAssertEqual(nodes[0].lines, [
      "Terminology is informative prose.",
      "wrapped without list markers.",
      "A second hard-wrapped row remains in the same node.",
    ])
    XCTAssertEqual(nodes[0].sourceStart, 20)
    XCTAssertEqual(nodes[0].sourceEnd, 23)
    XCTAssertTrue(verifier.failures.isEmpty, failureText(verifier))
  }

  func testPayloadExtractionReadsStructuralAndProvenanceMetadata() {
    let source = ##"""
        DocMarkdown(#"""
            first `code`
              second **strong**
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "7")
            .docAttribute("audit-node-source-lines", "20-22")

        DocMarkdown(#"""
            parent continuation
        """#)
            .docAttribute("audit-continuation-level", "10")
            .docAttribute("audit-node-index", "8")
            .docAttribute("audit-node-source-lines", "24-24")

        DocMarkdown(#"""
            unbulleted informative body
        """#)
            .docAttribute("audit-node-index", "9")
            .docAttribute("audit-node-source-lines", "26-26")
    """##

    let payload = FoundationSpecAuditVerifier().extractSwiftBlocks(source)

    XCTAssertEqual(payload.count, 3)
    XCTAssertEqual(payload[0].lines, ["first `code`", "  second **strong**"])
    XCTAssertEqual(payload[0].level, 1)
    XCTAssertEqual(payload[0].typedListLevel, 2)
    XCTAssertEqual(payload[0].nodeIndex, 7)
    XCTAssertEqual(payload[0].sourceStart, 20)
    XCTAssertEqual(payload[0].sourceEnd, 22)
    XCTAssertNil(payload[1].level)
    XCTAssertNil(payload[1].typedListLevel)
    XCTAssertEqual(payload[1].continuationLevel, 10)
    XCTAssertEqual(payload[1].nodeIndex, 8)
    XCTAssertEqual(payload[1].sourceStart, 24)
    XCTAssertEqual(payload[1].sourceEnd, 24)
    XCTAssertNil(payload[2].level)
    XCTAssertNil(payload[2].typedListLevel)
    XCTAssertNil(payload[2].continuationLevel)
    XCTAssertEqual(payload[2].nodeIndex, 9)
    XCTAssertEqual(payload[2].sourceStart, 26)
    XCTAssertEqual(payload[2].sourceEnd, 26)
  }

  func testPayloadExtractionReadsWidenedRawStringDelimiters() {
    let source = "DocMarkdown(##\"\"\"\n"
      + "        evidence with terminator \"\"\"# and escape \\#(interpolation)\n"
      + "        \"\"\"##)\n"
      + "            .docListItem(level: 12)\n"
      + "            .docAttribute(\"audit-list-level\", \"11\")\n"
      + "            .docAttribute(\"audit-node-index\", \"1\")\n"
      + "            .docAttribute(\"audit-node-source-lines\", \"2-2\")\n"

    let payload = FoundationSpecAuditVerifier().extractSwiftBlocks(source)

    XCTAssertEqual(payload.count, 1)
    XCTAssertEqual(payload.first?.lines, ["evidence with terminator \"\"\"# and escape \\#(interpolation)"])
    XCTAssertEqual(payload.first?.level, 11)
    XCTAssertEqual(payload.first?.typedListLevel, 12)
    XCTAssertEqual(payload.first?.nodeIndex, 1)
  }

  func testSectionSpansEndAtFinalNonblankRowBeforeNextSection() {
    let spans = FoundationSpecAuditVerifier().sectionSpans([
      "intro",
      "### §1 Status, scope and rules for implementers — Partial",
      "",
      "- evidence",
      "",
      "### §2 Terminology — Informative",
      "terminology evidence",
      "",
    ])

    XCTAssertEqual(spans[1]?.start, 2)
    XCTAssertEqual(spans[1]?.end, 4)
    XCTAssertEqual(spans[2]?.start, 6)
    XCTAssertEqual(spans[2]?.end, 7)
  }

  func testSHA256MatchesStandardWorkedExample() {
    XCTAssertEqual(
      SHA256.hexDigest(bytes: Array("abc".utf8)),
      "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
    )
  }

  func testFlatBuilderCountIgnoresStringPunctuationAndModifierChains() {
    let source = ###"""
    import DocKit

    enum Fixture {
      static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        A ) ] } inside payload text is not structure.
        """#)
          .docAttribute("kind", "prose")
        DocMarkdown(#"""
        Ledger punctuation: [x] (y) {z}.
        """#)
          .docListItem(level: 1)
          .docAttribute("audit-list-level", "0")
        DocMarkdown(##"""
        Widened raw transport keeps punctuation [x] (y) {z} and a terminator-shaped """# row inside payload text.
        """##)
          .docListItem(level: 1)
          .docAttribute("audit-list-level", "0")
        DocLink(title: "A link", destination: "doc:fixture")
      }
    }
    """###

    XCTAssertEqual(FoundationSpecAuditVerifier().countFlatBuilderItems(source), 4)
  }

  func testCanonicalDocPathNormalisesAuditSectionTitles() {
    let verifier = FoundationSpecAuditVerifier()

    XCTAssertEqual(
      verifier.canonicalDocPath(
        sectionNumber: 1,
        titlePart: "Status, scope and rules for implementers"
      ),
      "tarwin/spec-audit/foundation/01-status-scope-and-rules"
    )
    XCTAssertEqual(
      verifier.canonicalDocPath(sectionNumber: 3, titlePart: "Goals, non-goals and related work"),
      "tarwin/spec-audit/foundation/03-goals-non-goals-and-related-work"
    )
    XCTAssertEqual(
      verifier.canonicalDocPath(sectionNumber: 18, titlePart: "Interrupts, exceptions and traps"),
      "tarwin/spec-audit/foundation/18-interrupts-exceptions-and-traps"
    )
  }

  func testStatusSectionCensusExtractsMachineReadableIndexMetadata() {
    var verifier = FoundationSpecAuditVerifier()
    let indexText = #"""
        .docAttribute("audit-informative-sections", "2")
        .docAttribute("audit-mechanism-sections", "4")
        .docAttribute("audit-partial-sections", "1")
    """#
    let documented = verifier.extractStatusSectionCensus(indexText)
    let actual = verifier.statusSectionCensus(pageMetadata: [
      1: (title: "§1 Status — Partial", docPath: "path/01", status: "Partial"),
      2: (title: "§2 Terminology — Informative", docPath: "path/02", status: "Informative"),
      4: (title: "§4 Architecture — Mechanism", docPath: "path/04", status: "Mechanism"),
    ])

    XCTAssertEqual(documented, actual)
    let summary = verifier.expectedStatusSummary(actual)
    XCTAssertTrue(summary?.contains("one Informative section (§2)") == true)
    XCTAssertTrue(summary?.contains("one Mechanism section (§4)") == true)
    XCTAssertTrue(summary?.contains("one Partial section (§1)") == true)
    XCTAssertEqual(verifier.sectionList([4, 7, 9]), "§4, §7 and §9")
    XCTAssertTrue(verifier.failures.isEmpty, failureText(verifier))
  }

  func testShardIndexCheckRejectsStatusCensusMismatch() throws {
    let temporaryRoot = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(atPath: temporaryRoot) }
    let indexText = #"""
        .docAttribute("audit-partial-sections", "2")
        DocLink(
            title: "§1 Status, scope and rules for implementers — Partial. DocKit path `path/01`.",
            destination: "doc:path/01"
        )
    """#
    try indexText.write(
      toFile: (temporaryRoot as NSString).appendingPathComponent("FoundationSpecAuditIndex.swift"),
      atomically: true,
      encoding: .utf8
    )

    var verifier = FoundationSpecAuditVerifier()
    verifier.checkShardIndex(
      shardDirectory: temporaryRoot,
      pageMetadata: [
        1: (title: "§1 Status, scope and rules for implementers — Partial", docPath: "path/01", status: "Partial"),
      ]
    )

    XCTAssertTrue(
      verifier.failures.contains { $0.check == "shard-index" && $0.message.contains("status section census") },
      failureText(verifier)
    )
  }

  func testSectionCheckAcceptsExactSyntheticConversion() throws {
    let temporaryRoot = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(atPath: temporaryRoot) }
    let shardDirectory = (temporaryRoot as NSString).appendingPathComponent("shard")
    try FileManager.default.createDirectory(atPath: shardDirectory, withIntermediateDirectories: true)

    let markdownLines = syntheticMarkdownLines()
    try writeSyntheticSection18Page(markdownLines: markdownLines, shardDirectory: shardDirectory)

    var verifier = FoundationSpecAuditVerifier()
    let result = verifier.checkSection(
      18,
      markdownLines: markdownLines,
      span: (start: 1, end: 8),
      shardDirectory: shardDirectory
    )

    XCTAssertTrue(verifier.failures.isEmpty, failureText(verifier))
    XCTAssertEqual(result?.markdownNodes.count, 4)
    XCTAssertEqual(result?.title, "§18 Interrupts, exceptions and traps — Partial")
    XCTAssertEqual(result?.docPath, "tarwin/spec-audit/foundation/18-interrupts-exceptions-and-traps")
    XCTAssertEqual(result?.status, "Partial")
  }

  func testSectionCheckRejectsOneChangedEvidenceCharacter() throws {
    let temporaryRoot = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(atPath: temporaryRoot) }
    let shardDirectory = (temporaryRoot as NSString).appendingPathComponent("shard")
    try FileManager.default.createDirectory(atPath: shardDirectory, withIntermediateDirectories: true)

    let markdownLines = syntheticMarkdownLines(firstRequirement: "First requiremenx")
    try writeSyntheticSection18Page(markdownLines: markdownLines, shardDirectory: shardDirectory)

    var verifier = FoundationSpecAuditVerifier()
    _ = verifier.checkSection(
      18,
      markdownLines: markdownLines,
      span: (start: 1, end: 8),
      shardDirectory: shardDirectory
    )

    XCTAssertTrue(
      verifier.failures.contains { $0.check == "ledger" },
      failureText(verifier)
    )
  }

  func testSectionCheckRejectsChangedSourceDigest() throws {
    let temporaryRoot = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(atPath: temporaryRoot) }
    let shardDirectory = (temporaryRoot as NSString).appendingPathComponent("shard")
    try FileManager.default.createDirectory(atPath: shardDirectory, withIntermediateDirectories: true)

    let markdownLines = syntheticMarkdownLines()
    try writeSyntheticSection18Page(
      markdownLines: markdownLines,
      shardDirectory: shardDirectory,
      transform: { page in
        page.replacingOccurrences(
          of: FoundationSpecAuditVerifier().sourceSpanDigest(markdownLines: markdownLines, start: 1, end: 8),
          with: String(repeating: "0", count: 64)
        )
      }
    )

    var verifier = FoundationSpecAuditVerifier()
    _ = verifier.checkSection(
      18,
      markdownLines: markdownLines,
      span: (start: 1, end: 8),
      shardDirectory: shardDirectory
    )

    XCTAssertTrue(
      verifier.failures.contains { $0.check == "source-digest" },
      failureText(verifier)
    )
  }

  func testSectionCheckRejectsNonCanonicalDocPath() throws {
    let temporaryRoot = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(atPath: temporaryRoot) }
    let shardDirectory = (temporaryRoot as NSString).appendingPathComponent("shard")
    try FileManager.default.createDirectory(atPath: shardDirectory, withIntermediateDirectories: true)

    let markdownLines = syntheticMarkdownLines()
    try writeSyntheticSection18Page(
      markdownLines: markdownLines,
      shardDirectory: shardDirectory,
      transform: { page in
        page.replacingOccurrences(of: "18-interrupts-exceptions-and-traps", with: "18-interrupt-exceptions-and-traps")
      }
    )

    var verifier = FoundationSpecAuditVerifier()
    _ = verifier.checkSection(
      18,
      markdownLines: markdownLines,
      span: (start: 1, end: 8),
      shardDirectory: shardDirectory
    )

    XCTAssertTrue(
      verifier.failures.contains { $0.check == "provenance" && $0.message.contains("canonical") },
      failureText(verifier)
    )
  }

  func testGeneratorReproducesCurrentFoundationSectionPages() throws {
    let repository = try XCTUnwrap(repositoryRoot())
    let result = FoundationSpecAuditGenerator().generate(repository: repository)

    XCTAssertTrue(result.errors.isEmpty, result.errors.joined(separator: "\n"))
    let shardDirectory = (repository as NSString).appendingPathComponent("tessera-packages/tarwin/documentation/spec-audit/foundation")
    let mismatches = result.files.filter { file in
      let path = (shardDirectory as NSString).appendingPathComponent(file.name)
      guard let existing = try? String(contentsOfFile: path, encoding: .utf8) else { return true }
      return existing != file.content
    }.map(\.name)
    XCTAssertEqual(mismatches, [])
  }

  func testGeneratorScansFoundationScaleLedger() throws {
    let repository = try XCTUnwrap(repositoryRoot())

    measure {
      let result = FoundationSpecAuditGenerator().generate(repository: repository)
      XCTAssertTrue(result.errors.isEmpty, result.errors.joined(separator: "\n"))
      XCTAssertEqual(result.files.count, FoundationSpecAuditVerifier.sectionFiles.count)
    }
  }

  func testGeneratorWriteCheckRoundTripDetectsStalePage() throws {
    let repository = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(atPath: repository) }
    let markdownDirectory = (repository as NSString).appendingPathComponent("tessera-packages/tarwin/docs")
    let shardDirectory = (repository as NSString).appendingPathComponent("tessera-packages/tarwin/documentation/spec-audit/foundation")
    try FileManager.default.createDirectory(atPath: markdownDirectory, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(atPath: shardDirectory, withIntermediateDirectories: true)
    try minimalMarkdown().write(
      toFile: (markdownDirectory as NSString).appendingPathComponent("spec-audit.md"),
      atomically: true,
      encoding: .utf8
    )

    let generator = FoundationSpecAuditGenerator()
    XCTAssertEqual(generator.run(arguments: ["generate-foundation-spec-audit", "--write", "--repo", repository]), 0)
    XCTAssertEqual(generator.run(arguments: ["generate-foundation-spec-audit", "--check", "--repo", repository]), 0)

    let sectionPath = (shardDirectory as NSString).appendingPathComponent("SpecAudit04Architecture.swift")
    let existing = try String(contentsOfFile: sectionPath, encoding: .utf8)
    try (existing + "\n// stale\n").write(toFile: sectionPath, atomically: true, encoding: .utf8)
    XCTAssertEqual(generator.run(arguments: ["generate-foundation-spec-audit", "--check", "--repo", repository]), 1)
  }

  func testGeneratorWidensRawStringDelimitersForExactEvidenceTransport() {
    let generator = FoundationSpecAuditGenerator()
    let node = FoundationSpecAuditVerifier.MarkdownNode(
      level: 0,
      continuationLevel: nil,
      lines: ["evidence with a terminator \"\"\"# inside"],
      bullet: 0,
      sourceStart: 2,
      sourceEnd: 2
    )

    XCTAssertEqual(generator.rawStringDelimiterWidth(lines: node.lines), 2)
    XCTAssertNil(generator.rawStringTransportError(section: 1, nodes: [node]))
    XCTAssertEqual(generator.rawStringDelimiterWidth(lines: ["a bare \"\"\" sequence remains inert"]), 1)
    XCTAssertEqual(generator.rawStringDelimiterWidth(lines: ["a bare \\ remains inert"]), 1)

    var escapeNode = node
    escapeNode.lines = ["evidence with a raw escape \\#(interpolation) inside"]
    XCTAssertEqual(generator.rawStringDelimiterWidth(lines: escapeNode.lines), 2)
    XCTAssertNil(generator.rawStringTransportError(section: 1, nodes: [escapeNode]))

    var widerNode = node
    widerNode.lines = ["evidence with a wider escape \\##(interpolation) inside"]
    XCTAssertEqual(generator.rawStringDelimiterWidth(lines: widerNode.lines), 3)

    var combinedEscapeNode = node
    combinedEscapeNode.lines = [
      "evidence with a raw escape \\#(interpolation) inside",
      "evidence with a wider escape \\##(interpolation) inside",
    ]
    XCTAssertEqual(generator.rawStringDelimiterWidth(lines: combinedEscapeNode.lines), 3)
    XCTAssertEqual(generator.rawStringDelimiterWidth(lines: ["a terminator with extra hashes \"\"\"## inside"]), 3)
    XCTAssertEqual(generator.rawStringDelimiterWidth(lines: ["a long quote row \"\"\"\"# inside"]), 2)

    let rendered = generator.renderSectionPage(
      number: 1,
      typeName: "SpecAudit01StatusScopeAndRules",
      titlePart: "Status, scope and rules for implementers",
      status: "Partial",
      documentPath: "tarwin/spec-audit/foundation/01-status-scope-and-rules",
      start: 1,
      end: 2,
      digest: "digest",
      nodes: [node]
    )
    XCTAssertTrue(rendered.contains("DocMarkdown(##\"\"\""))
    XCTAssertTrue(rendered.contains("\"\"\"##)"))
    XCTAssertEqual(FoundationSpecAuditVerifier().extractSwiftBlocks(rendered).first?.lines, node.lines)

    let exactWidthRendered = generator.renderSectionPage(
      number: 1,
      typeName: "SpecAudit01StatusScopeAndRules",
      titlePart: "Status, scope and rules for implementers",
      status: "Partial",
      documentPath: "tarwin/spec-audit/foundation/01-status-scope-and-rules",
      start: 1,
      end: 2,
      digest: "digest",
      nodes: [combinedEscapeNode]
    )
    XCTAssertTrue(exactWidthRendered.contains("DocMarkdown(###\"\"\""))
    XCTAssertTrue(exactWidthRendered.contains("\"\"\"###)"))
    XCTAssertEqual(FoundationSpecAuditVerifier().extractSwiftBlocks(exactWidthRendered).first?.lines, combinedEscapeNode.lines)

    var carriageReturnNode = node
    carriageReturnNode.lines = ["evidence with a carriage return \r inside"]
    XCTAssertNotNil(generator.rawStringTransportError(section: 1, nodes: [carriageReturnNode]))

    var controlCharacterNode = node
    controlCharacterNode.lines = ["evidence with a control character \u{1b} inside"]
    XCTAssertNotNil(generator.rawStringTransportError(section: 1, nodes: [controlCharacterNode]))
  }

  func testParseArgumentsCarriesExtractedBundlePath() {
    let repository = NSTemporaryDirectory()
    let parsed = FoundationSpecAuditVerifier().parseArguments([
      "verify-foundation-spec-audit",
      "--repo", repository,
      "--extracted-bundle", "documentation-bundle.json",
    ])

    XCTAssertEqual(
      [parsed.repository, parsed.error, parsed.extractedBundle],
      [URL(fileURLWithPath: repository).standardizedFileURL.path, nil, "documentation-bundle.json"]
    )
  }

  func testExtractedBundleCheckAcceptsCompactWirePayload() throws {
    let fixture = try writeExtractedBundleFixture()
    defer { try? FileManager.default.removeItem(atPath: (fixture.bundlePath as NSString).deletingLastPathComponent) }
    var verifier = FoundationSpecAuditVerifier()

    let nodeCount = verifier.checkExtractedBundle(
      bundlePath: fixture.bundlePath,
      markdownLines: fixture.markdownLines,
      spans: fixture.spans,
      expectedFlatPages: FoundationSpecAuditVerifier.sectionFiles.count,
      expectedFlatNodes: fixture.flatNodeCount
    )

    XCTAssertEqual(nodeCount, fixture.payloadNodeCount)
    XCTAssertTrue(verifier.failures.isEmpty, failureText(verifier))
  }

  func testExtractedBundleCheckAcceptsWireReconstructedFromFoundationSwiftPages() throws {
    let repository = try XCTUnwrap(repositoryRoot())
    let markdownPath = (repository as NSString).appendingPathComponent("tessera-packages/tarwin/docs/spec-audit.md")
    let markdownLines = try String(contentsOfFile: markdownPath, encoding: .utf8).components(separatedBy: "\n")
    let shardDirectory = (repository as NSString).appendingPathComponent("tessera-packages/tarwin/documentation/spec-audit/foundation")
    let extractionVerifier = FoundationSpecAuditVerifier()
    let spans = extractionVerifier.sectionSpans(markdownLines)
    var units: [[String: Any]] = []
    var payloadNodeCount = 0

    for number in FoundationSpecAuditVerifier.sectionFiles.keys.sorted() {
      let span = try XCTUnwrap(spans[number])
      let fileName = try XCTUnwrap(FoundationSpecAuditVerifier.sectionFiles[number])
      let heading = markdownLines[span.start - 1]
      let headingMatch = try XCTUnwrap(extractionVerifier.firstMatch(pattern: ##"^### §[0-9]+ (.*) — ([A-Za-z]+)$"##, in: heading))
      let titlePart = extractionVerifier.capture(headingMatch, 1, in: heading)
      let path = extractionVerifier.canonicalDocPath(sectionNumber: number, titlePart: titlePart)
      let sourcePath = (shardDirectory as NSString).appendingPathComponent(fileName)
      let source = try String(contentsOfFile: sourcePath, encoding: .utf8)
      let payloadNodes = extractionVerifier.extractSwiftBlocks(source)
      payloadNodeCount += payloadNodes.count
      let wireNodes = payloadNodes.enumerated().map { offset, node in
        compactExtractedWireNode(payload: node, fallbackIndex: offset + 1)
      }
      units.append([
        "kind": "page",
        "path": path.split(separator: "/").map(String.init),
        "nodes": [compactExtractedScaffoldNode(text: "leading scaffold")]
          + wireNodes
          + [compactExtractedScaffoldNode(text: "trailing scaffold")],
      ])
    }

    let temporaryRoot = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(atPath: temporaryRoot) }
    let bundlePath = (temporaryRoot as NSString).appendingPathComponent("documentation-bundle.json")
    let data = try JSONSerialization.data(withJSONObject: ["units": units, "diagnostics": []])
    try data.write(to: URL(fileURLWithPath: bundlePath), options: .atomic)

    var verifier = FoundationSpecAuditVerifier()
    let nodeCount = verifier.checkExtractedBundle(
      bundlePath: bundlePath,
      markdownLines: markdownLines,
      spans: spans,
      expectedFlatPages: FoundationSpecAuditVerifier.sectionFiles.count
    )

    XCTAssertEqual(nodeCount, payloadNodeCount)
    XCTAssertTrue(verifier.failures.isEmpty, failureText(verifier))
  }

  func testExtractedBundleCheckRejectsFlatNodeCensusMismatch() throws {
    let fixture = try writeExtractedBundleFixture()
    defer { try? FileManager.default.removeItem(atPath: (fixture.bundlePath as NSString).deletingLastPathComponent) }
    var verifier = FoundationSpecAuditVerifier()

    _ = verifier.checkExtractedBundle(
      bundlePath: fixture.bundlePath,
      markdownLines: fixture.markdownLines,
      spans: fixture.spans,
      expectedFlatPages: FoundationSpecAuditVerifier.sectionFiles.count,
      expectedFlatNodes: fixture.flatNodeCount + 1
    )

    XCTAssertTrue(
      verifier.failures.contains { $0.check == "extracted-bundle" },
      failureText(verifier)
    )
  }

  func testExtractedBundleCheckRejectsExtractionDiagnostics() throws {
    let fixture = try writeExtractedBundleFixture(includeExtractionDiagnostic: true)
    defer { try? FileManager.default.removeItem(atPath: (fixture.bundlePath as NSString).deletingLastPathComponent) }
    var verifier = FoundationSpecAuditVerifier()

    _ = verifier.checkExtractedBundle(
      bundlePath: fixture.bundlePath,
      markdownLines: fixture.markdownLines,
      spans: fixture.spans
    )

    XCTAssertTrue(
      verifier.failures.contains { $0.check == "extracted-bundle" },
      failureText(verifier)
    )
  }

  func testExtractedBundleCheckRejectsOneChangedExtractedCharacter() throws {
    let fixture = try writeExtractedBundleFixture(corruptFirstPayload: true)
    defer { try? FileManager.default.removeItem(atPath: (fixture.bundlePath as NSString).deletingLastPathComponent) }
    var verifier = FoundationSpecAuditVerifier()

    _ = verifier.checkExtractedBundle(
      bundlePath: fixture.bundlePath,
      markdownLines: fixture.markdownLines,
      spans: fixture.spans
    )

    XCTAssertTrue(
      verifier.failures.contains { $0.check == "extracted-bundle" },
      failureText(verifier)
    )
  }

  func testExtractedBundleCheckRejectsMissingTypedListLevel() throws {
    let fixture = try writeExtractedBundleFixture(dropFirstListLevel: true)
    defer { try? FileManager.default.removeItem(atPath: (fixture.bundlePath as NSString).deletingLastPathComponent) }
    var verifier = FoundationSpecAuditVerifier()

    _ = verifier.checkExtractedBundle(
      bundlePath: fixture.bundlePath,
      markdownLines: fixture.markdownLines,
      spans: fixture.spans
    )

    XCTAssertTrue(
      verifier.failures.contains { $0.check == "extracted-bundle" },
      failureText(verifier)
    )
  }

  func testExtractedBundleCheckRejectsMalformedCompactWireShape() throws {
    let fixture = try writeExtractedBundleFixture(malformFirstPayloadNode: true)
    defer { try? FileManager.default.removeItem(atPath: (fixture.bundlePath as NSString).deletingLastPathComponent) }
    var verifier = FoundationSpecAuditVerifier()

    _ = verifier.checkExtractedBundle(
      bundlePath: fixture.bundlePath,
      markdownLines: fixture.markdownLines,
      spans: fixture.spans
    )

    XCTAssertTrue(
      verifier.failures.contains { $0.check == "extracted-bundle" && $0.message.contains("malformed compact wire node") },
      failureText(verifier)
    )
  }

  func testExtractedBundleCheckScansFoundationScalePayload() throws {
    let repository = try XCTUnwrap(repositoryRoot())
    let markdownPath = (repository as NSString).appendingPathComponent("tessera-packages/tarwin/docs/spec-audit.md")
    let markdownLines = try String(contentsOfFile: markdownPath, encoding: .utf8).components(separatedBy: "\n")
    let fixture = try writeExtractedBundleFixture(markdownLines: markdownLines)
    defer { try? FileManager.default.removeItem(atPath: (fixture.bundlePath as NSString).deletingLastPathComponent) }

    measure {
      var verifier = FoundationSpecAuditVerifier()
      let nodeCount = verifier.checkExtractedBundle(
        bundlePath: fixture.bundlePath,
        markdownLines: fixture.markdownLines,
        spans: fixture.spans,
        expectedFlatPages: FoundationSpecAuditVerifier.sectionFiles.count,
        expectedFlatNodes: fixture.flatNodeCount
      )
      XCTAssertEqual(nodeCount, fixture.payloadNodeCount)
      XCTAssertTrue(verifier.failures.isEmpty, failureText(verifier))
    }
  }

  private func repositoryRoot() -> String? {
    var url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    let marker = "tessera-packages/tarwin/docs/spec-audit.md"
    while true {
      if FileManager.default.fileExists(atPath: url.appendingPathComponent(marker).path) {
        return url.path
      }
      let parent = url.deletingLastPathComponent()
      guard parent.path != url.path else { return nil }
      url = parent
    }
  }

  private func minimalMarkdown() -> String {
    let titles = [
      1: "Status, scope and rules for implementers — Partial",
      2: "Terminology — Informative",
      3: "Goals, non-goals and related work — Informative",
      4: "Architecture — Mechanism",
      5: "Hardware requirements — Partial",
      6: "Boot — Partial",
      7: "Images and the loader — Mechanism",
      8: "The Swift kernel profile — Partial",
      9: "Objects, handles and rights — Mechanism",
      10: "System calls — Mechanism",
      11: "Processes, jobs and threads — Mechanism",
      12: "Scheduling — Mechanism",
      13: "Virtual memory — Mechanism",
      14: "Kernel memory allocation — Partial",
      15: "Synchronization — Mechanism",
      16: "Inter-process communication — Mechanism",
      17: "Time and timers — Partial",
      18: "Interrupts, exceptions and traps — Partial",
    ]
    return titles.keys.sorted().map { number in
      "### §\(number) \(titles[number] ?? "Untitled — Partial")\n- requirement \(number)\n"
    }.joined(separator: "\n")
  }

  private func syntheticMarkdownLines(firstRequirement: String = "First requirement") -> [String] {
    [
      "### §18 Interrupts, exceptions and traps — Partial",
      "- \(firstRequirement)",
      "  continued `evidence`",
      "",
      "  - nested citation",
      "  parent continuation",
      "",
      "- Second requirement **gap**",
    ]
  }

  private func writeSyntheticSection18Page(
    markdownLines: [String],
    shardDirectory: String,
    transform: (String) -> String = { $0 }
  ) throws {
    let digestVerifier = FoundationSpecAuditVerifier()
    let digest = digestVerifier.sourceSpanDigest(markdownLines: markdownLines, start: 1, end: 8)
    let page = transform(syntheticSection18Page(digest: digest))
    try page.write(
      toFile: (shardDirectory as NSString).appendingPathComponent("SpecAudit18InterruptsExceptionsAndTraps.swift"),
      atomically: true,
      encoding: .utf8
    )
  }

  private func writeExtractedBundleFixture(
    markdownLines suppliedMarkdownLines: [String]? = nil,
    corruptFirstPayload: Bool = false,
    dropFirstListLevel: Bool = false,
    includeExtractionDiagnostic: Bool = false,
    malformFirstPayloadNode: Bool = false
  ) throws -> (
    bundlePath: String,
    markdownLines: [String],
    spans: [Int: (start: Int, end: Int)],
    payloadNodeCount: Int,
    flatNodeCount: Int
  ) {
    let markdownLines = suppliedMarkdownLines ?? minimalMarkdown().components(separatedBy: "\n")
    var transformer = FoundationSpecAuditVerifier()
    let spans = transformer.sectionSpans(markdownLines)
    var units: [[String: Any]] = []
    var payloadNodeCount = 0
    var flatNodeCount = 0

    for number in FoundationSpecAuditVerifier.sectionFiles.keys.sorted() {
      guard let span = spans[number] else { continue }
      let heading = markdownLines[span.start - 1]
      guard let headingMatch = transformer.firstMatch(pattern: ##"^### §[0-9]+ (.*) — ([A-Za-z]+)$"##, in: heading) else {
        continue
      }
      let titlePart = transformer.capture(headingMatch, 1, in: heading)
      let path = transformer.canonicalDocPath(sectionNumber: number, titlePart: titlePart)
      let body = Array(markdownLines[span.start..<span.end])
      let payloadNodes = transformer.transformBody(body, firstSourceLine: span.start + 1)
      payloadNodeCount += payloadNodes.count
      let wireNodes = payloadNodes.enumerated().map { offset, node in
        compactExtractedWireNode(
          node: node,
          index: offset + 1,
          corruptText: corruptFirstPayload && number == 1 && offset == 0,
          dropListLevel: dropFirstListLevel && number == 1 && offset == 0
        )
      }
      let unitWireNodes = [compactExtractedScaffoldNode(text: "leading scaffold")]
        + wireNodes
        + [compactExtractedScaffoldNode(text: "trailing scaffold")]
      flatNodeCount += unitWireNodes.count
      units.append([
        "kind": "page",
        "path": path.split(separator: "/").map(String.init),
        "nodes": unitWireNodes,
      ])
    }

    if malformFirstPayloadNode,
       var firstUnit = units.first,
       var wireNodes = firstUnit["nodes"] as? [Any],
       wireNodes.count > 1,
       var firstPayload = wireNodes[1] as? [Any] {
      firstPayload.append("extraneous compact-wire field")
      wireNodes[1] = firstPayload
      firstUnit["nodes"] = wireNodes
      units[0] = firstUnit
    }

    let temporaryRoot = try makeTemporaryDirectory()
    let bundlePath = (temporaryRoot as NSString).appendingPathComponent("documentation-bundle.json")
    let diagnostics: [[String: String]] = includeExtractionDiagnostic
      ? [["severity": "warning", "message": "fixture diagnostic"]]
      : []
    let data = try JSONSerialization.data(withJSONObject: ["units": units, "diagnostics": diagnostics])
    try data.write(to: URL(fileURLWithPath: bundlePath), options: .atomic)
    return (bundlePath, markdownLines, spans, payloadNodeCount, flatNodeCount)
  }

  private func compactExtractedScaffoldNode(text: String) -> [Any] {
    [[0, text], "fixture-scaffold"]
  }

  private func compactExtractedWireNode(
    payload: FoundationSpecAuditVerifier.PayloadNode,
    fallbackIndex: Int
  ) -> [Any] {
    var attributes = ["format": "markdown"]
    if let nodeIndex = payload.nodeIndex {
      attributes["audit-node-index"] = "\(nodeIndex)"
    }
    if let sourceStart = payload.sourceStart, let sourceEnd = payload.sourceEnd {
      attributes["audit-node-source-lines"] = "\(sourceStart)-\(sourceEnd)"
    }
    var metadata: [String: Any] = [:]
    if let typedListLevel = payload.typedListLevel {
      metadata["n"] = typedListLevel
    }
    if let level = payload.level {
      attributes["audit-list-level"] = "\(level)"
    }
    if let continuationLevel = payload.continuationLevel {
      attributes["audit-continuation-level"] = "\(continuationLevel)"
    }
    metadata["x"] = attributes
    return [[0, payload.lines.joined(separator: "\n")], "fixture-swift-node-\(fallbackIndex)", metadata]
  }

  private func compactExtractedWireNode(
    node: FoundationSpecAuditVerifier.MarkdownNode,
    index: Int,
    corruptText: Bool,
    dropListLevel: Bool
  ) -> [Any] {
    var text = node.lines.joined(separator: "\n")
    if corruptText {
      text.append("x")
    }
    var attributes = [
      "format": "markdown",
      "audit-node-index": "\(index)",
      "audit-node-source-lines": "\(node.sourceStart)-\(node.sourceEnd)",
    ]
    var metadata: [String: Any] = [:]
    if let level = node.level {
      if !dropListLevel {
        metadata["n"] = level + 1
      }
      attributes["audit-list-level"] = "\(level)"
    } else if let continuationLevel = node.continuationLevel {
      attributes["audit-continuation-level"] = "\(continuationLevel)"
    }
    metadata["x"] = attributes
    return [[0, text], "fixture-node-\(index)", metadata]
  }

  private func makeTemporaryDirectory() throws -> String {
    let path = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("foundation-spec-audit-verifier-tests")
      .appendingPathComponent(UUID().uuidString)
      .path
    try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
    return path
  }

  private func failureText(_ verifier: FoundationSpecAuditVerifier) -> String {
    verifier.failures.map { "\($0.check): \($0.message)" }.joined(separator: "\n")
  }

  private func syntheticSection18Page(digest: String) -> String {
    ##"""
    import DocKit

    /// Specification audit for §18, Interrupts, exceptions and traps. Status: Partial.
    ///
    /// Converted at full fidelity from `tessera-packages/tarwin/docs/spec-audit.md` lines 1–8.
    /// The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end.
    @DocPage(title: "§18 Interrupts, exceptions and traps — Partial", path: "tarwin/spec-audit/foundation/18-interrupts-exceptions-and-traps")
    enum SpecAudit18InterruptsExceptionsAndTraps {
        static let content: [DocNode] = DocContentBuilder.build {
            DocText("Status: Partial")
                .docAttribute("audit-status", "partial")

            DocText(#"""
            This page preserves every requirement audit, mechanism, partial-mechanism and gap assessment, evidence citation and unresolved gap from the markdown ledger. Source span: `tessera-packages/tarwin/docs/spec-audit.md` lines 1–8.
            """#)
                .docAttribute("audit-source-path", "tessera-packages/tarwin/docs/spec-audit.md")
                .docAttribute("audit-source-lines", "1-8")
                .docAttribute("audit-source-sha256", "__DIGEST__")

            DocText("Requirement and evidence ledger").docHeading(1).tocID("requirement-and-evidence-ledger")

            DocMarkdown(#"""
            First requirement
              continued `evidence`
            """#)
                .docListItem(level: 1)
                .docAttribute("audit-list-level", "0")
                .docAttribute("audit-node-index", "1")
                .docAttribute("audit-node-source-lines", "2-3")

            DocMarkdown(#"""
            nested citation
            """#)
                .docListItem(level: 2)
                .docAttribute("audit-list-level", "1")
                .docAttribute("audit-node-index", "2")
                .docAttribute("audit-node-source-lines", "5-5")

            DocMarkdown(#"""
            parent continuation
            """#)
                .docAttribute("audit-continuation-level", "0")
                .docAttribute("audit-node-index", "3")
                .docAttribute("audit-node-source-lines", "6-6")

            DocMarkdown(#"""
            Second requirement **gap**
            """#)
                .docListItem(level: 1)
                .docAttribute("audit-list-level", "0")
                .docAttribute("audit-node-index", "4")
                .docAttribute("audit-node-source-lines", "8-8")
        }
    }
    """##.replacingOccurrences(of: "__DIGEST__", with: digest)
  }
}
