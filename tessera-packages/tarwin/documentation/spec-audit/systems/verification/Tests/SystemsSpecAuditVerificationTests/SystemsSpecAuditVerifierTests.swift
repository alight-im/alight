import Foundation
import XCTest

@testable import SystemsSpecAuditVerificationCore

final class SystemsSpecAuditVerifierTests: XCTestCase {
  func testMarkdownTransformationPreservesNestingContinuationAndProvenance() {
    var verifier = SystemsSpecAuditVerifier()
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

  func testMarkdownTransformationRejectsUnbulletedRows() {
    var verifier = SystemsSpecAuditVerifier()

    let nodes = verifier.transformBody([
      "- top requirement",
      "unindented evidence outside the bullet",
    ], firstSourceLine: 10)

    XCTAssertTrue(
      nodes.count == 2 && nodes[1].level == -1
        && verifier.failures.contains { $0.check == "node-boundary" },
      failureText(verifier)
    )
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
            .docAttribute("audit-continuation-level", "0")
            .docAttribute("audit-node-index", "8")
            .docAttribute("audit-node-source-lines", "24-24")
    """##

    let payload = SystemsSpecAuditVerifier().extractSwiftBlocks(source)

    XCTAssertEqual(payload.count, 2)
    XCTAssertEqual(payload[0].lines, ["first `code`", "  second **strong**"])
    XCTAssertEqual(payload[0].level, 1)
    XCTAssertEqual(payload[0].typedListLevel, 2)
    XCTAssertEqual(payload[0].nodeIndex, 7)
    XCTAssertEqual(payload[0].sourceStart, 20)
    XCTAssertEqual(payload[0].sourceEnd, 22)
    XCTAssertEqual(payload[0].listLevelAttributeCounts, [1: 1])
    XCTAssertEqual(payload[0].typedListItemCounts, [2: 1])
    XCTAssertEqual(payload[0].nodeIndexAttributeCount, 1)
    XCTAssertEqual(payload[0].nodeSourceLinesAttributeCount, 1)
    XCTAssertNil(payload[1].level)
    XCTAssertNil(payload[1].typedListLevel)
    XCTAssertEqual(payload[1].continuationLevel, 0)
    XCTAssertEqual(payload[1].continuationAttributeCount, 1)
    XCTAssertEqual(payload[1].nodeIndex, 8)
    XCTAssertEqual(payload[1].sourceStart, 24)
    XCTAssertEqual(payload[1].sourceEnd, 24)
  }

  func testPayloadExtractionReadsWidenedRawStringDelimiters() {
    let source = [
      "        DocMarkdown(##\"\"\"",
      "        payload contains \"\"\"# exactly",
      "        \"\"\"##)",
      "            .docListItem(level: 1)",
      "            .docAttribute(\"audit-list-level\", \"0\")",
      "            .docAttribute(\"audit-node-index\", \"1\")",
      "            .docAttribute(\"audit-node-source-lines\", \"2-2\")",
    ].joined(separator: "\n")

    let payload = SystemsSpecAuditVerifier().extractSwiftBlocks(source)

    XCTAssertEqual(payload.count, 1)
    XCTAssertEqual(payload.first?.lines, ["payload contains \"\"\"# exactly"])
    XCTAssertEqual(payload.first?.typedListLevel, 1)
  }

  func testPayloadExtractionRequiresExactClosingDelimiterLine() {
    let source = [
      "        DocMarkdown(#\"\"\"",
      "        requirement",
      "        \"\"\"#) trailing residue",
      "            .docListItem(level: 1)",
    ].joined(separator: "\n")

    XCTAssertEqual(SystemsSpecAuditVerifier().extractSwiftBlocks(source).count, 0)
  }

  func testPayloadExtractionIgnoresMarkerTextOutsideFlatBuilderShape() {
    let source = ##"""
        DocText("prose mention DocMarkdown(#""" is not a payload opener")
      DocMarkdown(#"""
          wrong indentation
      """#)
            DocMarkdown(#"""
            requirement
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
    """##

    let payload = SystemsSpecAuditVerifier().extractSwiftBlocks(source)

    XCTAssertEqual(payload.count, 1)
    XCTAssertEqual(payload.first?.lines, ["requirement"])
  }

  func testPayloadExtractionCountsDuplicateStructuralMetadata() {
    let source = ##"""
            DocMarkdown(#"""
            requirement
        """#)
            .docListItem(level: 1)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "1")
            .docAttribute("audit-node-index", "1")
            .docAttribute("audit-node-source-lines", "2-2")
            .docAttribute("audit-node-source-lines", "2-2")
    """##

    let payload = SystemsSpecAuditVerifier().extractSwiftBlocks(source)

    XCTAssertEqual(payload.count, 1)
    XCTAssertEqual(payload.first?.typedListItemCounts, [1: 2])
    XCTAssertEqual(payload.first?.listLevelAttributeCounts, [0: 2])
    XCTAssertEqual(payload.first?.typedListItemOccurrences, 2)
    XCTAssertEqual(payload.first?.listLevelAttributeOccurrences, 2)
    XCTAssertEqual(payload.first?.nodeIndexAttributeCount, 2)
    XCTAssertEqual(payload.first?.nodeSourceLinesAttributeCount, 2)
    XCTAssertEqual(payload.first?.typedListLevel, 1)
    XCTAssertEqual(payload.first?.level, 0)
  }

  func testMarkdownTransformationScalesAcrossDocumentationSizedLedger() {
    let body = (0..<3_000).flatMap { index in
      [
        "- requirement \(index)",
        "  continued evidence \(index)",
        "  - nested citation \(index)",
        "  parent continuation \(index)",
      ]
    }

    measure {
      var verifier = SystemsSpecAuditVerifier()
      let nodes = verifier.transformBody(body, firstSourceLine: 1)
      XCTAssertEqual(nodes.count, 9_000)
      XCTAssertEqual(nodes.reduce(0) { $0 + $1.lines.count }, 12_000)
      XCTAssertTrue(verifier.failures.isEmpty, failureText(verifier))
    }
  }

  func testPayloadExtractionScalesAcrossDocumentationSizedPages() {
    let source = (0..<4_000).map { index in
      [
        "        DocMarkdown(#\"\"\"",
        "        requirement \(index)",
        "          continued evidence \(index)",
        "          further evidence \(index)",
        "        \"\"\"#)",
        "            .docListItem(level: 1)",
        "            .docAttribute(\"audit-list-level\", \"0\")",
        "            .docAttribute(\"audit-node-index\", \"\(index + 1)\")",
        "            .docAttribute(\"audit-node-source-lines\", \"\(index * 3 + 1)-\(index * 3 + 3)\")",
      ].joined(separator: "\n")
    }.joined(separator: "\n\n")

    measure {
      let payload = SystemsSpecAuditVerifier().extractSwiftBlocks(source)
      XCTAssertEqual(payload.count, 4_000)
      XCTAssertEqual(payload.reduce(0) { $0 + $1.lines.count }, 12_000)
      XCTAssertEqual(payload.last?.nodeIndex, 4_000)
      XCTAssertEqual(payload.last?.sourceEnd, 12_000)
    }
  }

  func testFlatBuilderCountScalesAcrossDocumentationSizedPages() {
    var source = "DocContentBuilder.build {\n"
    for index in 0..<2_000 {
      source += """
          DocText(#\"\"\"
          payload \(index) with ] [ ) ( } { punctuation
          and a second hard-wrapped evidence row
          \"\"\"#)
              .docAttribute(\"audit-node-index\", \"\(index + 1)\")
        """
      source += "\n"
    }
    source += "}\n"

    measure {
      XCTAssertEqual(SystemsSpecAuditVerifier().countFlatBuilderItems(source), 2_000)
    }
  }

  func testSectionRendererMatchesExactSyntheticConversion() {
    let markdownLines = syntheticMarkdownLines()
    let digest = SystemsSpecAuditVerifier().sourceSpanDigest(markdownLines: markdownLines, start: 1, end: 8)
    var verifier = SystemsSpecAuditVerifier()

    let page = verifier.renderSectionPage(
      35,
      markdownLines: markdownLines,
      span: (start: 1, end: 8)
    )

    XCTAssertEqual(page, syntheticSection35Page(digest: digest))
    XCTAssertTrue(verifier.failures.isEmpty, failureText(verifier))
  }

  func testSectionRendererWidensRawStringDelimiterForPayload() {
    var verifier = SystemsSpecAuditVerifier()

    let page = verifier.renderSectionPage(
      35,
      markdownLines: [
        "### §35 Diagnostics — Partial",
        "- payload contains \"\"\"# and cannot use a one-pound raw string",
      ],
      span: (start: 1, end: 2)
    )

    XCTAssertTrue(
      page?.contains("        DocMarkdown(##\"\"\"") == true
        && page?.contains("        \"\"\"##)") == true
        && page?.contains("        payload contains \"\"\"# and cannot use a one-pound raw string") == true
        && verifier.failures.isEmpty,
      failureText(verifier)
    )
  }

  func testSectionCheckAcceptsWidenedRawStringDelimiterConversion() throws {
    let temporaryRoot = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(atPath: temporaryRoot) }
    let shardDirectory = (temporaryRoot as NSString).appendingPathComponent("shard")
    try FileManager.default.createDirectory(atPath: shardDirectory, withIntermediateDirectories: true)
    let markdownLines = [
      "### §35 Diagnostics — Partial",
      "- payload contains \"\"\"# exactly",
    ]
    var renderer = SystemsSpecAuditVerifier()
    guard let page = renderer.renderSectionPage(
      35,
      markdownLines: markdownLines,
      span: (start: 1, end: 2)
    ) else {
      XCTFail("renderer produced no page: \(failureText(renderer))")
      return
    }
    try page.write(
      toFile: (shardDirectory as NSString).appendingPathComponent("Section35DiagnosticsAudit.swift"),
      atomically: true,
      encoding: .utf8
    )

    var verifier = SystemsSpecAuditVerifier()
    let result = verifier.checkSection(
      35,
      markdownLines: markdownLines,
      span: (start: 1, end: 2),
      shardDirectory: shardDirectory
    )

    XCTAssertEqual(result?.payloadNodes.first?.lines, ["payload contains \"\"\"# exactly"])
    XCTAssertTrue(verifier.failures.isEmpty, failureText(verifier))
  }

  func testRawStringPoundCountUsesOneMoreThanEmbeddedDelimiterRun() {
    let verifier = SystemsSpecAuditVerifier()

    XCTAssertEqual(
      [
        verifier.rawStringPoundCount(lines: ["plain payload"]),
        verifier.rawStringPoundCount(lines: ["payload contains \"\"\"#"]),
        verifier.rawStringPoundCount(lines: ["payload contains \"\"\"##"]),
        verifier.rawStringPoundCount(lines: ["payload contains \"\"\"\"#"]),
        verifier.rawStringPoundCount(lines: ["plain triple \"\"\" quotes"]),
      ],
      [1, 2, 3, 2, 1]
    )
  }

  func testSectionRendererEscapesOrdinarySwiftStringMetadata() {
    var verifier = SystemsSpecAuditVerifier()

    let page = verifier.renderSectionPage(
      35,
      markdownLines: [
        ##"### §35 Diagnostics "quoted" \ suffix — Partial"##,
        "- requirement",
      ],
      span: (start: 1, end: 2)
    )

    XCTAssertTrue(
      page?.contains(##"@DocPage(title: "§35 Diagnostics \"quoted\" \\ suffix — Partial""##) == true,
      "generated page did not escape Swift string metadata"
    )
    XCTAssertTrue(verifier.failures.isEmpty, failureText(verifier))
  }

  func testConverterProducesAllSectionsFromMinimalLedger() throws {
    let temporaryRoot = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(atPath: temporaryRoot) }
    try writeMinimalSystemsLedger(repository: temporaryRoot)

    let converted = try SystemsSpecAuditConverter().convert(repositoryOverride: temporaryRoot)

    XCTAssertEqual(converted.count, 18)
    XCTAssertTrue(
      converted["Section19DeviceAccessAndKernelSideOfDeviceKitAudit.swift"]?.contains("requirement 19") == true
        && converted["Section35DiagnosticsAudit.swift"]?.contains("requirement 35") == true
        && converted["Section35DiagnosticsAudit.swift"]?.contains("@DocPage(title: \"§35 Systems section — Partial\"") == true
        && converted["SystemsSpecAuditIndex.swift"]?.contains("title: \"§35 Systems section — Partial. DocKit path `tarwin/spec-audit/systems/35-systems-section`.\"") == true
        && converted["SystemsSpecAuditIndex.swift"]?.contains("audit-partial-sections\", \"19,20,21,22,23,24,25,26,27,28,29,30,31,32,33,34,35\"") == true
    )
  }

  func testShardIndexRendererDerivesStatusesPathsAndCensusFromLedger() {
    var markdownLines: [String] = []
    var spans: [Int: (start: Int, end: Int)] = [:]
    for number in 19...35 {
      let status = number == 19 ? "Mechanism" : number == 20 ? "Gap" : "Partial"
      spans[number] = (start: markdownLines.count + 1, end: markdownLines.count + 2)
      markdownLines.append("### §\(number) Systems section — \(status)")
      markdownLines.append("- requirement \(number)")
    }
    var verifier = SystemsSpecAuditVerifier()

    let index = verifier.renderShardIndex(markdownLines: markdownLines, spans: spans)

    let partialSections = (21...35).map { String($0) }.joined(separator: ",")
    let census = [
      "mechanism": [19],
      "partial": Array(21...35),
      "gap": [20],
    ]
    XCTAssertTrue(
      index?.contains("regenerated mechanically by `convert-systems-spec-audit`") == true
        && index?.contains(#"docAttribute("audit-mechanism-sections", "19")"#) == true
        && index?.contains(#"docAttribute("audit-partial-sections", "\#(partialSections)")"#) == true
        && index?.contains(#"docAttribute("audit-gap-sections", "20")"#) == true
        && index?.contains(verifier.expectedStatusSummary(census) ?? "missing status summary") == true
        && index?.contains("title: \"§19 Systems section — Mechanism. DocKit path `tarwin/spec-audit/systems/19-systems-section`.\"") == true
        && index?.contains("title: \"§20 Systems section — Gap. DocKit path `tarwin/spec-audit/systems/20-systems-section`.\"") == true
        && verifier.failures.isEmpty,
      failureText(verifier)
    )
  }

  func testConverterWidensRawStringDelimiterWhenPayloadNeedsIt() throws {
    let temporaryRoot = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(atPath: temporaryRoot) }
    try writeMinimalSystemsLedger(
      repository: temporaryRoot,
      sectionNineteenBody: "- payload contains \"\"\"# and cannot use a one-pound raw string"
    )

    let converted = try SystemsSpecAuditConverter().convert(repositoryOverride: temporaryRoot)

    XCTAssertEqual(converted.count, 18)
    XCTAssertTrue(
      converted["Section19DeviceAccessAndKernelSideOfDeviceKitAudit.swift"]?.contains("        DocMarkdown(##\"\"\"") == true
        && converted["Section19DeviceAccessAndKernelSideOfDeviceKitAudit.swift"]?.contains("        \"\"\"##)") == true
    )
  }

  func testConvertedPageWritingCreatesThenReusesCanonicalFiles() throws {
    let temporaryRoot = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(atPath: temporaryRoot) }
    try writeMinimalSystemsLedger(repository: temporaryRoot)
    let converter = SystemsSpecAuditConverter()
    let converted = try converter.convert(repositoryOverride: temporaryRoot)
    let shardDirectory = (temporaryRoot as NSString).appendingPathComponent(
      "tessera-packages/tarwin/documentation/spec-audit/systems"
    )

    let written = try converter.writeConvertedPages(converted, shardDirectory: shardDirectory)
    let rewritten = try converter.writeConvertedPages(converted, shardDirectory: shardDirectory)

    XCTAssertEqual(written.updated, 18)
    XCTAssertEqual(written.unchanged, 0)
    XCTAssertEqual(rewritten.updated, 0)
    XCTAssertEqual(rewritten.unchanged, 18)
    let section35Path = (shardDirectory as NSString).appendingPathComponent("Section35DiagnosticsAudit.swift")
    XCTAssertEqual(
      try? String(contentsOfFile: section35Path, encoding: .utf8),
      converted["Section35DiagnosticsAudit.swift"]
    )
  }

  func testConversionScalesAcrossDocumentationSizedLedger() throws {
    let temporaryRoot = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(atPath: temporaryRoot) }
    let entriesPerSection = 200
    try writeScaledSystemsLedger(repository: temporaryRoot, entriesPerSection: entriesPerSection)
    let converter = SystemsSpecAuditConverter()

    measure {
      do {
        let converted = try converter.convert(repositoryOverride: temporaryRoot)
        XCTAssertEqual(converted.count, 18)
        XCTAssertTrue(
          converted["Section35DiagnosticsAudit.swift"]?.contains(
            "\"audit-node-index\", \"\(entriesPerSection)\""
          ) == true
        )
      } catch {
        XCTFail("conversion failed: \(error)")
      }
    }
  }

  func testConversionDifferencesReportChangedAndMissingFiles() throws {
    let temporaryRoot = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(atPath: temporaryRoot) }
    try writeMinimalSystemsLedger(repository: temporaryRoot)
    let converter = SystemsSpecAuditConverter()
    let converted = try converter.convert(repositoryOverride: temporaryRoot)
    let shardDirectory = (temporaryRoot as NSString).appendingPathComponent(
      "tessera-packages/tarwin/documentation/spec-audit/systems"
    )
    _ = try converter.writeConvertedPages(converted, shardDirectory: shardDirectory)
    let changedPath = (shardDirectory as NSString).appendingPathComponent("Section35DiagnosticsAudit.swift")
    try "corrupted".write(toFile: changedPath, atomically: true, encoding: .utf8)
    try FileManager.default.removeItem(
      atPath: (shardDirectory as NSString).appendingPathComponent("Section32LimitsAudit.swift")
    )

    let differences = converter.conversionDifferences(converted, shardDirectory: shardDirectory)

    XCTAssertEqual(differences.count, 2)
    XCTAssertTrue(
      differences.contains { $0.contains("Section35DiagnosticsAudit.swift") && $0.contains("differs") }
        && differences.contains { $0.contains("Section32LimitsAudit.swift") && $0.contains("missing") }
    )
  }

  func testConversionDifferencesCompareExactUTF8Bytes() throws {
    let temporaryRoot = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(atPath: temporaryRoot) }
    try writeMinimalSystemsLedger(
      repository: temporaryRoot,
      sectionNineteenBody: "- requirement café"
    )
    let converter = SystemsSpecAuditConverter()
    let converted = try converter.convert(repositoryOverride: temporaryRoot)
    let shardDirectory = (temporaryRoot as NSString).appendingPathComponent(
      "tessera-packages/tarwin/documentation/spec-audit/systems"
    )
    _ = try converter.writeConvertedPages(converted, shardDirectory: shardDirectory)
    let section19Path = (shardDirectory as NSString).appendingPathComponent(
      "Section19DeviceAccessAndKernelSideOfDeviceKitAudit.swift"
    )
    let precomposed = try String(contentsOfFile: section19Path, encoding: .utf8)
    try precomposed.replacingOccurrences(of: "é", with: "e\u{301}").write(
      toFile: section19Path,
      atomically: true,
      encoding: .utf8
    )

    let differences = converter.conversionDifferences(converted, shardDirectory: shardDirectory)

    XCTAssertTrue(
      differences.contains { $0.contains("Section19DeviceAccessAndKernelSideOfDeviceKitAudit.swift") && $0.contains("differs") }
    )
  }

  func testSectionRenderingScalesAcrossDocumentationSizedLedger() {
    let entryCount = 3_000
    let markdownLines = ["### §35 Diagnostics — Partial"] + (0..<entryCount).flatMap { index in
      [
        "- requirement \(index)",
        "  continued evidence \(index)",
        "  further evidence \(index)",
        "  final evidence \(index)",
      ]
    }

    measure {
      var verifier = SystemsSpecAuditVerifier()
      let page = verifier.renderSectionPage(
        35,
        markdownLines: markdownLines,
        span: (start: 1, end: markdownLines.count)
      )
      XCTAssertTrue(page?.contains("\"audit-node-index\", \"\(entryCount)\"") == true)
      XCTAssertTrue(page?.contains("\"audit-source-sha256\"") == true)
      XCTAssertTrue(verifier.failures.isEmpty, failureText(verifier))
    }
  }

  func testVisibleSubstituteBulletDetectionMatchesListResidueContract() {
    let verifier = SystemsSpecAuditVerifier()

    XCTAssertTrue(
      verifier.hasVisibleSubstituteBulletMarker("  • requirement")
        && verifier.hasVisibleSubstituteBulletMarker("◦ nested requirement")
        && verifier.hasVisibleSubstituteBulletMarker("\t▪ nested requirement")
        && !verifier.hasVisibleSubstituteBulletMarker("- markdown requirement")
        && !verifier.hasVisibleSubstituteBulletMarker("•not-a-list-marker")
    )
  }

  func testSectionSpansEndAtFinalNonblankRowBeforeNextSection() {
    let spans = SystemsSpecAuditVerifier().sectionSpans([
      "intro",
      "### §19 Device access — Partial",
      "",
      "- evidence",
      "",
      "### §20 Storage — Partial",
      "- storage evidence",
      "",
    ])

    XCTAssertEqual(spans[19]?.start, 2)
    XCTAssertEqual(spans[19]?.end, 4)
    XCTAssertEqual(spans[20]?.start, 6)
    XCTAssertEqual(spans[20]?.end, 7)
  }

  func testSectionHeadingNumberMatchesMarkdownHeadingContract() {
    let verifier = SystemsSpecAuditVerifier()

    XCTAssertEqual(verifier.sectionHeadingNumber("### §19 Device access — Partial"), 19)
    XCTAssertNil(verifier.sectionHeadingNumber("### §19"))
    XCTAssertNil(verifier.sectionHeadingNumber("### §19x Device access"))
    XCTAssertNil(verifier.sectionHeadingNumber("## §19 Device access"))
  }

  func testSectionSpanExtractionScalesAcrossDocumentationSizedLedger() {
    var lines = (0..<30_000).map { "- evidence \($0)" }
    lines[100] = "### §19 Device access — Partial"
    lines[20_000] = "### §20 Storage — Partial"
    lines[29_999] = ""

    measure {
      let spans = SystemsSpecAuditVerifier().sectionSpans(lines)
      XCTAssertEqual(spans[19]?.start, 101)
      XCTAssertEqual(spans[19]?.end, 20_000)
      XCTAssertEqual(spans[20]?.start, 20_001)
      XCTAssertEqual(spans[20]?.end, 29_999)
    }
  }

  func testSHA256MatchesStandardWorkedExample() {
    XCTAssertEqual(
      SHA256.hexDigest(bytes: Array("abc".utf8)),
      "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
    )
  }

  func testSHA256ScalesAcrossDocumentationSizedDigest() {
    let block = Array(UInt8.min...UInt8.max)
    let bytes = (0..<1_024).flatMap { _ in block }

    measure {
      XCTAssertEqual(
        SHA256.hexDigest(bytes: bytes),
        "2312394bd99545d9de131c24efb781e765ac1aec243f2ed9347597a793a415e9"
      )
    }
  }

  func testFlatBuilderCountIgnoresStringPunctuationAndModifierChains() {
    let source = ##"""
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
        DocLink(title: "A link", destination: "doc:fixture")
      }
    }
    """##

    XCTAssertEqual(SystemsSpecAuditVerifier().countFlatBuilderItems(source), 3)
  }

  func testCanonicalDocPathNormalisesAuditSectionTitles() {
    let verifier = SystemsSpecAuditVerifier()

    XCTAssertEqual(
      verifier.canonicalDocPath(
        sectionNumber: 19,
        titlePart: "Device access and the kernel side of DeviceKit"
      ),
      "tarwin/spec-audit/systems/19-device-access-and-the-kernel-side-of-devicekit"
    )
    XCTAssertEqual(
      verifier.canonicalDocPath(sectionNumber: 22, titlePart: "GPU and accelerator support"),
      "tarwin/spec-audit/systems/22-gpu-and-accelerator-support"
    )
    XCTAssertEqual(
      verifier.canonicalDocPath(sectionNumber: 30, titlePart: "Panics, watchdogs and recovery"),
      "tarwin/spec-audit/systems/30-panics-watchdogs-and-recovery"
    )
  }

  func testStatusSectionCensusExtractsMachineReadableIndexMetadata() {
    var verifier = SystemsSpecAuditVerifier()
    let indexText = #"""
        .docAttribute("audit-mechanism-sections", "26")
        .docAttribute("audit-partial-sections", "19")
        .docAttribute("audit-gap-sections", "34")
    """#
    let documented = verifier.extractStatusSectionCensus(indexText)
    let actual = verifier.statusSectionCensus(pageMetadata: [
      19: (title: "§19 Device access — Partial", docPath: "path/19", status: "Partial"),
      26: (title: "§26 Power — Mechanism", docPath: "path/26", status: "Mechanism"),
      34: (title: "§34 Conformance — Gap", docPath: "path/34", status: "Gap"),
    ])

    XCTAssertEqual(documented, actual)
    let summary = verifier.expectedStatusSummary(actual)
    XCTAssertTrue(summary?.contains("one Mechanism section (§26)") == true)
    XCTAssertTrue(summary?.contains("one Partial section") == true)
    XCTAssertTrue(summary?.contains("one Gap section (§34)") == true)
    XCTAssertEqual(verifier.sectionList([26, 29, 33]), "§26, §29 and §33")
    XCTAssertTrue(verifier.failures.isEmpty, failureText(verifier))
  }

  func testStatusSectionCensusRepresentsEmptyStatusBuckets() {
    var verifier = SystemsSpecAuditVerifier()
    let indexText = #"""
        .docAttribute("audit-mechanism-sections", "")
        .docAttribute("audit-partial-sections", "19,20")
        .docAttribute("audit-gap-sections", "")
    """#

    let documented = verifier.extractStatusSectionCensus(indexText)
    let actual = verifier.statusSectionCensus(pageMetadata: [
      19: (title: "§19 Device access — Partial", docPath: "path/19", status: "Partial"),
      20: (title: "§20 Storage — Partial", docPath: "path/20", status: "Partial"),
    ])
    let summary = verifier.expectedStatusSummary(actual)

    XCTAssertEqual(documented, actual)
    XCTAssertTrue(
      summary?.contains("zero Mechanism sections,") == true
        && summary?.contains("zero Gap sections.") == true
        && summary?.contains("zero Mechanism sections (") == false
        && summary?.contains("zero Gap sections (") == false
        && verifier.failures.isEmpty,
      failureText(verifier)
    )
  }

  func testShardIndexCheckRejectsStatusCensusMismatch() throws {
    let temporaryRoot = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(atPath: temporaryRoot) }
    let indexText = #"""
        .docAttribute("audit-partial-sections", "20")
        DocLink(
            title: "§19 Device access — Partial. DocKit path `path/19`.",
            destination: "doc:path/19"
        )
    """#
    try indexText.write(
      toFile: (temporaryRoot as NSString).appendingPathComponent("SystemsSpecAuditIndex.swift"),
      atomically: true,
      encoding: .utf8
    )

    var verifier = SystemsSpecAuditVerifier()
    verifier.checkShardIndex(
      shardDirectory: temporaryRoot,
      pageMetadata: [
        19: (title: "§19 Device access — Partial", docPath: "path/19", status: "Partial"),
      ]
    )

    XCTAssertTrue(
      verifier.failures.contains { $0.check == "shard-index" && $0.message.contains("status section census") },
      failureText(verifier)
    )
  }

  func testVerificationCensusRejectsStalePayloadTotals() throws {
    let temporaryRoot = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(atPath: temporaryRoot) }
    let verificationText = """
      exactly 1 `audit-list-level` attributes at level `0`, 2 at level `1` and 3 at level `2`, exactly 7 `audit-node-index`/`audit-node-source-lines` pairs and exactly 5 `audit-continuation-level` attributes on the 5 parent continuation blocks.
      The verified systems conversion carries 1 top-level audit ledger entries and 5 nested audit list rows: 2 first-level rows and 3 second-level rows. Those bullets start 6 payload nodes; 5 parent continuation blocks that resume after nested lists are separate unlisted payload nodes, giving 6 payload nodes and 7 nonblank transformed payload lines across the seventeen section pages.
      §19 Device access and the kernel side of DeviceKit: 1 entries, 7 payload lines, 6 payload nodes.
      """
    try verificationText.write(
      toFile: (temporaryRoot as NSString).appendingPathComponent("SystemsSpecAuditConversionVerification.swift"),
      atomically: true,
      encoding: .utf8
    )

    var verifier = SystemsSpecAuditVerifier()
    verifier.checkVerificationCensus(
      shardDirectory: temporaryRoot,
      levelCensus: [0: 1, 1: 2, 2: 3],
      continuationCount: 5,
      totalNodes: 7,
      totalLines: 8,
      perSection: [19: (topLevelEntries: 1, lines: 7, nodes: 6)]
    )

    XCTAssertTrue(
      verifier.failures.contains {
        $0.check == "verification-census" && $0.message.contains("documented payload nodes")
      } && verifier.failures.contains {
        $0.check == "verification-census" && $0.message.contains("documented payload lines")
      },
      failureText(verifier)
    )
  }

  func testSectionCheckScalesAcrossDocumentationSizedLedger() throws {
    let temporaryRoot = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(atPath: temporaryRoot) }
    let shardDirectory = (temporaryRoot as NSString).appendingPathComponent("shard")
    try FileManager.default.createDirectory(atPath: shardDirectory, withIntermediateDirectories: true)

    let entryCount = 3_000
    let markdownLines = ["### §35 Diagnostics — Partial"] + (0..<entryCount).flatMap { index in
      [
        "- requirement \(index)",
        "  continued evidence \(index)",
        "  further evidence \(index)",
        "  final evidence \(index)",
      ]
    }
    try writeBenchmarkSection35Page(
      entryCount: entryCount,
      markdownLines: markdownLines,
      shardDirectory: shardDirectory
    )

    measure {
      var verifier = SystemsSpecAuditVerifier()
      let result = verifier.checkSection(
        35,
        markdownLines: markdownLines,
        span: (start: 1, end: markdownLines.count),
        shardDirectory: shardDirectory
      )
      XCTAssertEqual(result?.markdownNodes.count, entryCount)
      XCTAssertEqual(
        result?.markdownNodes.reduce(0) { $0 + $1.lines.count },
        entryCount * 4
      )
      XCTAssertTrue(verifier.failures.isEmpty, failureText(verifier))
    }
  }

  func testSectionCheckAcceptsExactSyntheticConversion() throws {
    let temporaryRoot = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(atPath: temporaryRoot) }
    let shardDirectory = (temporaryRoot as NSString).appendingPathComponent("shard")
    try FileManager.default.createDirectory(atPath: shardDirectory, withIntermediateDirectories: true)

    let markdownLines = syntheticMarkdownLines()
    try writeSyntheticSection35Page(markdownLines: markdownLines, shardDirectory: shardDirectory)

    var verifier = SystemsSpecAuditVerifier()
    let result = verifier.checkSection(
      35,
      markdownLines: markdownLines,
      span: (start: 1, end: 8),
      shardDirectory: shardDirectory
    )

    XCTAssertTrue(verifier.failures.isEmpty, failureText(verifier))
    XCTAssertEqual(result?.markdownNodes.count, 4)
    XCTAssertEqual(result?.title, "§35 Diagnostics — Partial")
    XCTAssertEqual(result?.docPath, "tarwin/spec-audit/systems/35-diagnostics")
    XCTAssertEqual(result?.status, "Partial")
  }

  func testSectionCheckRejectsOneChangedEvidenceCharacter() throws {
    let temporaryRoot = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(atPath: temporaryRoot) }
    let shardDirectory = (temporaryRoot as NSString).appendingPathComponent("shard")
    try FileManager.default.createDirectory(atPath: shardDirectory, withIntermediateDirectories: true)

    let markdownLines = syntheticMarkdownLines(firstRequirement: "First requiremenx")
    try writeSyntheticSection35Page(markdownLines: markdownLines, shardDirectory: shardDirectory)

    var verifier = SystemsSpecAuditVerifier()
    _ = verifier.checkSection(
      35,
      markdownLines: markdownLines,
      span: (start: 1, end: 8),
      shardDirectory: shardDirectory
    )

    XCTAssertTrue(
      verifier.failures.contains { $0.check == "ledger" },
      failureText(verifier)
    )
  }

  func testSectionCheckRejectsStaleSourceDigest() throws {
    let temporaryRoot = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(atPath: temporaryRoot) }
    let shardDirectory = (temporaryRoot as NSString).appendingPathComponent("shard")
    try FileManager.default.createDirectory(atPath: shardDirectory, withIntermediateDirectories: true)

    let markdownLines = syntheticMarkdownLines()
    try writeSyntheticSection35Page(
      markdownLines: markdownLines,
      shardDirectory: shardDirectory,
      transform: { page in
        let correctDigest = SystemsSpecAuditVerifier().sourceSpanDigest(
          markdownLines: markdownLines,
          start: 1,
          end: 8
        )
        return page.replacingOccurrences(
          of: correctDigest,
          with: String(repeating: "0", count: 64)
        )
      }
    )

    var verifier = SystemsSpecAuditVerifier()
    _ = verifier.checkSection(
      35,
      markdownLines: markdownLines,
      span: (start: 1, end: 8),
      shardDirectory: shardDirectory
    )

    XCTAssertTrue(
      verifier.failures.contains { $0.check == "source-digest" },
      failureText(verifier)
    )
  }

  func testSectionCheckRejectsIncorrectNodeSourceLines() throws {
    let temporaryRoot = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(atPath: temporaryRoot) }
    let shardDirectory = (temporaryRoot as NSString).appendingPathComponent("shard")
    try FileManager.default.createDirectory(atPath: shardDirectory, withIntermediateDirectories: true)

    let markdownLines = syntheticMarkdownLines()
    try writeSyntheticSection35Page(
      markdownLines: markdownLines,
      shardDirectory: shardDirectory,
      transform: { page in
        page.replacingOccurrences(
          of: #"docAttribute("audit-node-source-lines", "2-3")"#,
          with: #"docAttribute("audit-node-source-lines", "2-2")"#
        )
      }
    )

    var verifier = SystemsSpecAuditVerifier()
    _ = verifier.checkSection(
      35,
      markdownLines: markdownLines,
      span: (start: 1, end: 8),
      shardDirectory: shardDirectory
    )

    XCTAssertTrue(
      verifier.failures.contains { $0.check == "node-provenance" },
      failureText(verifier)
    )
  }

  func testSectionCheckRejectsMalformedNodeSourceLines() throws {
    let temporaryRoot = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(atPath: temporaryRoot) }
    let shardDirectory = (temporaryRoot as NSString).appendingPathComponent("shard")
    try FileManager.default.createDirectory(atPath: shardDirectory, withIntermediateDirectories: true)

    let markdownLines = syntheticMarkdownLines()
    try writeSyntheticSection35Page(
      markdownLines: markdownLines,
      shardDirectory: shardDirectory,
      transform: { page in
        page.replacingOccurrences(
          of: #"docAttribute("audit-node-source-lines", "2-3")"#,
          with: #"docAttribute("audit-node-source-lines", "2-3,6-8")"#
        )
      }
    )

    var verifier = SystemsSpecAuditVerifier()
    _ = verifier.checkSection(
      35,
      markdownLines: markdownLines,
      span: (start: 1, end: 8),
      shardDirectory: shardDirectory
    )

    XCTAssertTrue(
      verifier.failures.contains { $0.check == "node-provenance" },
      failureText(verifier)
    )
  }

  func testSectionCheckRejectsMalformedExtraTypedListMetadata() throws {
    let temporaryRoot = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(atPath: temporaryRoot) }
    let shardDirectory = (temporaryRoot as NSString).appendingPathComponent("shard")
    try FileManager.default.createDirectory(atPath: shardDirectory, withIntermediateDirectories: true)

    let markdownLines = syntheticMarkdownLines()
    try writeSyntheticSection35Page(
      markdownLines: markdownLines,
      shardDirectory: shardDirectory,
      transform: { page in
        page.replacingOccurrences(
          of: #".docListItem(level: 1)"#,
          with: ".docListItem(level: 1)\n                .docListItem(level: invalid)",
          options: [],
          range: page.range(of: #".docListItem(level: 1)"#)
        )
      }
    )

    var verifier = SystemsSpecAuditVerifier()
    _ = verifier.checkSection(
      35,
      markdownLines: markdownLines,
      span: (start: 1, end: 8),
      shardDirectory: shardDirectory
    )

    XCTAssertTrue(
      verifier.failures.contains { $0.check == "list-structure" && $0.message.contains("typed list items 2") },
      failureText(verifier)
    )
  }

  func testSectionCheckRejectsEmptyExtraListLevelMetadata() throws {
    let temporaryRoot = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(atPath: temporaryRoot) }
    let shardDirectory = (temporaryRoot as NSString).appendingPathComponent("shard")
    try FileManager.default.createDirectory(atPath: shardDirectory, withIntermediateDirectories: true)

    let markdownLines = syntheticMarkdownLines()
    try writeSyntheticSection35Page(
      markdownLines: markdownLines,
      shardDirectory: shardDirectory,
      transform: { page in
        page.replacingOccurrences(
          of: #"docAttribute("audit-list-level", "0")"#,
          with: "docAttribute(\"audit-list-level\", \"0\")\n                .docAttribute(\"audit-list-level\", \"\")",
          options: [],
          range: page.range(of: #"docAttribute("audit-list-level", "0")"#)
        )
      }
    )

    var verifier = SystemsSpecAuditVerifier()
    _ = verifier.checkSection(
      35,
      markdownLines: markdownLines,
      span: (start: 1, end: 8),
      shardDirectory: shardDirectory
    )

    XCTAssertTrue(
      verifier.failures.contains { $0.check == "list-structure" && $0.message.contains("audit-list-level attributes 2") },
      failureText(verifier)
    )
  }

  func testSectionCheckRejectsDuplicateNodeProvenanceMetadata() throws {
    let temporaryRoot = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(atPath: temporaryRoot) }
    let shardDirectory = (temporaryRoot as NSString).appendingPathComponent("shard")
    try FileManager.default.createDirectory(atPath: shardDirectory, withIntermediateDirectories: true)

    let markdownLines = syntheticMarkdownLines()
    try writeSyntheticSection35Page(
      markdownLines: markdownLines,
      shardDirectory: shardDirectory,
      transform: { page in
        page.replacingOccurrences(
          of: #"docAttribute("audit-node-index", "1")"#,
          with: "docAttribute(\"audit-node-index\", \"1\")\n                .docAttribute(\"audit-node-index\", \"1\")",
          options: [],
          range: page.range(of: #"docAttribute("audit-node-index", "1")"#)
        )
      }
    )

    var verifier = SystemsSpecAuditVerifier()
    _ = verifier.checkSection(
      35,
      markdownLines: markdownLines,
      span: (start: 1, end: 8),
      shardDirectory: shardDirectory
    )

    XCTAssertTrue(
      verifier.failures.contains { $0.check == "node-provenance" && $0.message.contains("audit-node-index attribute count 2") },
      failureText(verifier)
    )
  }

  func testSectionCheckRejectsNonCanonicalDocPath() throws {
    let temporaryRoot = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(atPath: temporaryRoot) }
    let shardDirectory = (temporaryRoot as NSString).appendingPathComponent("shard")
    try FileManager.default.createDirectory(atPath: shardDirectory, withIntermediateDirectories: true)

    let markdownLines = syntheticMarkdownLines()
    try writeSyntheticSection35Page(
      markdownLines: markdownLines,
      shardDirectory: shardDirectory,
      transform: { page in
        page.replacingOccurrences(of: "35-diagnostics", with: "35-diagnostic")
      }
    )

    var verifier = SystemsSpecAuditVerifier()
    _ = verifier.checkSection(
      35,
      markdownLines: markdownLines,
      span: (start: 1, end: 8),
      shardDirectory: shardDirectory
    )

    XCTAssertTrue(
      verifier.failures.contains { $0.check == "provenance" && $0.message.contains("canonical") },
      failureText(verifier)
    )
  }

  func testParseArgumentsCarriesExtractedBundlePath() {
    let repository = NSTemporaryDirectory()
    let parsed = SystemsSpecAuditVerifier().parseArguments([
      "verify-systems-spec-audit",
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
    var verifier = SystemsSpecAuditVerifier()

    let nodeCount = verifier.checkExtractedBundle(
      bundlePath: fixture.bundlePath,
      markdownLines: fixture.markdownLines,
      spans: fixture.spans,
      expectedFlatPages: SystemsSpecAuditVerifier.sectionFiles.count,
      expectedFlatNodes: fixture.flatNodeCount
    )

    XCTAssertEqual(nodeCount, fixture.payloadNodeCount)
    XCTAssertTrue(verifier.failures.isEmpty, failureText(verifier))
  }

  func testExtractedBundleCheckAcceptsWireReconstructedFromSystemsSwiftPages() throws {
    let repository = try XCTUnwrap(repositoryRoot())
    let markdownPath = (repository as NSString).appendingPathComponent("tessera-packages/tarwin/docs/spec-audit.md")
    let markdownLines = try String(contentsOfFile: markdownPath, encoding: .utf8).components(separatedBy: "\n")
    let shardDirectory = (repository as NSString).appendingPathComponent("tessera-packages/tarwin/documentation/spec-audit/systems")
    let extractionVerifier = SystemsSpecAuditVerifier()
    let spans = extractionVerifier.sectionSpans(markdownLines)
    var units: [[String: Any]] = []
    var payloadNodeCount = 0

    for number in SystemsSpecAuditVerifier.sectionFiles.keys.sorted() {
      let span = try XCTUnwrap(spans[number])
      let fileName = try XCTUnwrap(SystemsSpecAuditVerifier.sectionFiles[number])
      let heading = markdownLines[span.start - 1]
      let headingParts = try XCTUnwrap(extractionVerifier.sectionHeadingParts(heading))
      let path = extractionVerifier.canonicalDocPath(sectionNumber: number, titlePart: headingParts.titlePart)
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

    var verifier = SystemsSpecAuditVerifier()
    let nodeCount = verifier.checkExtractedBundle(
      bundlePath: bundlePath,
      markdownLines: markdownLines,
      spans: spans,
      expectedFlatPages: SystemsSpecAuditVerifier.sectionFiles.count
    )

    XCTAssertEqual(nodeCount, payloadNodeCount)
    XCTAssertTrue(verifier.failures.isEmpty, failureText(verifier))
  }

  func testExtractedBundleCheckRejectsFlatNodeCensusMismatch() throws {
    let fixture = try writeExtractedBundleFixture()
    defer { try? FileManager.default.removeItem(atPath: (fixture.bundlePath as NSString).deletingLastPathComponent) }
    var verifier = SystemsSpecAuditVerifier()

    _ = verifier.checkExtractedBundle(
      bundlePath: fixture.bundlePath,
      markdownLines: fixture.markdownLines,
      spans: fixture.spans,
      expectedFlatPages: SystemsSpecAuditVerifier.sectionFiles.count,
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
    var verifier = SystemsSpecAuditVerifier()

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
    var verifier = SystemsSpecAuditVerifier()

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
    var verifier = SystemsSpecAuditVerifier()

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
    var verifier = SystemsSpecAuditVerifier()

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

  func testExtractedBundleCheckScansSystemsScalePayload() throws {
    let repository = try XCTUnwrap(repositoryRoot())
    let markdownPath = (repository as NSString).appendingPathComponent("tessera-packages/tarwin/docs/spec-audit.md")
    let markdownLines = try String(contentsOfFile: markdownPath, encoding: .utf8).components(separatedBy: "\n")
    let fixture = try writeExtractedBundleFixture(markdownLines: markdownLines)
    defer { try? FileManager.default.removeItem(atPath: (fixture.bundlePath as NSString).deletingLastPathComponent) }

    measure {
      var verifier = SystemsSpecAuditVerifier()
      let nodeCount = verifier.checkExtractedBundle(
        bundlePath: fixture.bundlePath,
        markdownLines: fixture.markdownLines,
        spans: fixture.spans,
        expectedFlatPages: SystemsSpecAuditVerifier.sectionFiles.count,
        expectedFlatNodes: fixture.flatNodeCount
      )
      XCTAssertEqual(nodeCount, fixture.payloadNodeCount)
      XCTAssertTrue(verifier.failures.isEmpty, failureText(verifier))
    }
  }

  func testValidationMissingShardFailsClosedWithoutCompilerEquipment() throws {
    let driver = SystemsSpecAuditValidationDriver()
    let repository = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(atPath: repository) }

    let report = driver.validate(
      repositoryOverride: repository,
      scratchOverride: (repository as NSString).appendingPathComponent("scratch")
    )

    XCTAssertTrue(
      !report.succeeded
        && report.failures.contains { $0.step == "conversion-check" }
        && report.failures.contains { $0.step == "source-fidelity" }
        && report.failures.contains { $0.step == "page-inventory" }
        && !report.attemptedSteps.contains("swift-parse")
        && !report.attemptedSteps.contains("dokit-build")
    )
  }

  func testValidationTypecheckCopyRemovesOnlyStructuralAttribute() throws {
    let driver = SystemsSpecAuditValidationDriver()
    let source = [
      "import DocKit",
      "",
      "/// Page documentation.",
      "@DocPage(title: \"Fixture\", path: \"fixture\")",
      "enum FixturePage {",
      "    static let content: [DocNode] = DocContentBuilder.build {",
      "        DocText(\"payload\")",
      "    }",
      "}",
      "",
    ].joined(separator: "\n")

    let stripped = try driver.strippingStructuralPageAttribute(source, fileName: "Fixture.swift")

    XCTAssertEqual(
      stripped,
      [
        "import DocKit",
        "",
        "/// Page documentation.",
        "enum FixturePage {",
        "    static let content: [DocNode] = DocContentBuilder.build {",
        "        DocText(\"payload\")",
        "    }",
        "}",
        "",
      ].joined(separator: "\n")
    )
  }

  func testValidationTypecheckCopyRejectsPageWithoutStructuralAttribute() {
    let driver = SystemsSpecAuditValidationDriver()

    XCTAssertThrowsError(
      try driver.strippingStructuralPageAttribute("import DocKit\nenum FixturePage {}\n", fileName: "Fixture.swift")
    ) { error in
      XCTAssertTrue(error.localizedDescription.contains("expected exactly one structural @DocPage line"))
    }
  }

  func testValidationPageInventorySelectsOnlyRootSwiftPagesInOrder() throws {
    let driver = SystemsSpecAuditValidationDriver()
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(atPath: directory) }
    let nested = (directory as NSString).appendingPathComponent("verification")
    try FileManager.default.createDirectory(atPath: nested, withIntermediateDirectories: true)
    for path in [
      (directory as NSString).appendingPathComponent("ZPage.swift"),
      (directory as NSString).appendingPathComponent("APage.swift"),
      (directory as NSString).appendingPathComponent("Notes.txt"),
      (nested as NSString).appendingPathComponent("Tool.swift"),
    ] {
      XCTAssertTrue(FileManager.default.createFile(atPath: path, contents: Data("input".utf8)))
    }

    let pages = try driver.rootPageFiles(shardDirectory: directory)

    XCTAssertEqual(pages.map { ($0 as NSString).lastPathComponent }, ["APage.swift", "ZPage.swift"])
  }

  func testValidationTypecheckCopiesPreserveEveryPageBody() throws {
    let driver = SystemsSpecAuditValidationDriver()
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(atPath: directory) }
    let sourceDirectory = (directory as NSString).appendingPathComponent("pages")
    let destinationDirectory = (directory as NSString).appendingPathComponent("copies")
    try FileManager.default.createDirectory(atPath: sourceDirectory, withIntermediateDirectories: true)
    let source = "import DocKit\n@DocPage(title: \"Fixture\", path: \"fixture\")\nenum FixturePage {\n    static let content: [DocNode] = DocContentBuilder.build {}\n}\n"
    let sourcePath = (sourceDirectory as NSString).appendingPathComponent("Fixture.swift")
    try source.write(toFile: sourcePath, atomically: true, encoding: .utf8)

    let copies = try driver.writeTypecheckCopies(pageFiles: [sourcePath], destinationDirectory: destinationDirectory)

    XCTAssertEqual(
      try String(contentsOfFile: XCTUnwrap(copies.first), encoding: .utf8),
      "import DocKit\nenum FixturePage {\n    static let content: [DocNode] = DocContentBuilder.build {}\n}\n"
    )
  }

  func testValidationBuildProductDiscoveryDoesNotEncodeAToolchainTriple() throws {
    let driver = SystemsSpecAuditValidationDriver()
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(atPath: directory) }
    let debug = (directory as NSString).appendingPathComponent("fixture-toolchain-triple/debug")
    let modules = (debug as NSString).appendingPathComponent("Modules")
    try FileManager.default.createDirectory(atPath: modules, withIntermediateDirectories: true)
    let dockitPath = (debug as NSString).appendingPathComponent("dockit")
    XCTAssertTrue(FileManager.default.createFile(atPath: dockitPath, contents: Data()))
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dockitPath)
    XCTAssertTrue(FileManager.default.createFile(atPath: (modules as NSString).appendingPathComponent("DocKit.swiftmodule"), contents: Data()))

    let products = driver.discoverBuildProducts(scratchDirectory: directory)

    XCTAssertTrue(
      products?.dockitPath == (debug as NSString).appendingPathComponent("dockit")
        && products?.modulesPath == modules
    )
  }

  func testValidationBuildProductDiscoveryPrefersCurrentDebugLink() throws {
    let driver = SystemsSpecAuditValidationDriver()
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(atPath: directory) }
    let tripleDebug = (directory as NSString).appendingPathComponent("fixture-toolchain-triple/debug")
    let modules = (tripleDebug as NSString).appendingPathComponent("Modules")
    try FileManager.default.createDirectory(atPath: modules, withIntermediateDirectories: true)
    let dockitPath = (tripleDebug as NSString).appendingPathComponent("dockit")
    XCTAssertTrue(FileManager.default.createFile(atPath: dockitPath, contents: Data()))
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dockitPath)
    XCTAssertTrue(FileManager.default.createFile(atPath: (modules as NSString).appendingPathComponent("DocKit.swiftmodule"), contents: Data()))
    try FileManager.default.createSymbolicLink(
      atPath: (directory as NSString).appendingPathComponent("debug"),
      withDestinationPath: "fixture-toolchain-triple/debug"
    )

    let products = driver.discoverBuildProducts(scratchDirectory: directory)

    XCTAssertEqual(
      products?.dockitPath,
      (directory as NSString).appendingPathComponent("debug/dockit")
    )
  }

  func testValidationDockitInvocationRepeatsEveryPageInput() {
    let driver = SystemsSpecAuditValidationDriver()

    let arguments = driver.dockitArguments(
      pageFiles: ["first.swift", "second.swift"],
      outputDirectory: "output"
    )

    XCTAssertEqual(
      arguments,
      [
        "build",
        "--pages", "first.swift",
        "--pages", "second.swift",
        "--output", "output",
        "--strict",
      ]
    )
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
    (19...35).map { number in
      "### §\(number) Systems section \(number) — Partial\n- requirement \(number)\n"
    }.joined(separator: "\n")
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
    var transformer = SystemsSpecAuditVerifier()
    let spans = transformer.sectionSpans(markdownLines)
    var units: [[String: Any]] = []
    var payloadNodeCount = 0
    var flatNodeCount = 0

    for number in SystemsSpecAuditVerifier.sectionFiles.keys.sorted() {
      guard let span = spans[number] else { continue }
      let heading = markdownLines[span.start - 1]
      guard let headingParts = transformer.sectionHeadingParts(heading) else {
        continue
      }
      let path = transformer.canonicalDocPath(sectionNumber: number, titlePart: headingParts.titlePart)
      let body = Array(markdownLines[span.start..<span.end])
      let payloadNodes = transformer.transformBody(body, firstSourceLine: span.start + 1)
      payloadNodeCount += payloadNodes.count
      let wireNodes = payloadNodes.enumerated().map { offset, node in
        compactExtractedWireNode(
          node: node,
          index: offset + 1,
          corruptText: corruptFirstPayload && number == 19 && offset == 0,
          dropListLevel: dropFirstListLevel && number == 19 && offset == 0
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
    payload: SystemsSpecAuditVerifier.PayloadNode,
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
    node: SystemsSpecAuditVerifier.MarkdownNode,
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

  private func syntheticMarkdownLines(firstRequirement: String = "First requirement") -> [String] {
    [
      "### §35 Diagnostics — Partial",
      "- \(firstRequirement)",
      "  continued `evidence`",
      "",
      "  - nested citation",
      "  parent continuation",
      "",
      "- Second requirement **gap**",
    ]
  }

  private func writeSyntheticSection35Page(
    markdownLines: [String],
    shardDirectory: String,
    transform: (String) -> String = { $0 }
  ) throws {
    let digestVerifier = SystemsSpecAuditVerifier()
    let digest = digestVerifier.sourceSpanDigest(markdownLines: markdownLines, start: 1, end: 8)
    let page = transform(syntheticSection35Page(digest: digest))
    try page.write(
      toFile: (shardDirectory as NSString).appendingPathComponent("Section35DiagnosticsAudit.swift"),
      atomically: true,
      encoding: .utf8
    )
  }

  private func writeBenchmarkSection35Page(
    entryCount: Int,
    markdownLines: [String],
    shardDirectory: String
  ) throws {
    let sourceEnd = markdownLines.count
    let digest = SystemsSpecAuditVerifier().sourceSpanDigest(
      markdownLines: markdownLines,
      start: 1,
      end: sourceEnd
    )
    var page = """
    import DocKit

    /// Specification audit for §35, Diagnostics. Status: Partial.
    ///
    /// Converted at full fidelity from `tessera-packages/tarwin/docs/spec-audit.md` lines 1–\(sourceEnd).
    /// The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end.
    @DocPage(title: "§35 Diagnostics — Partial", path: "tarwin/spec-audit/systems/35-diagnostics")
    enum Section35DiagnosticsAudit {
        static let content: [DocNode] = DocContentBuilder.build {
            DocText("Status: Partial")
                .docAttribute("audit-status", "partial")

            DocText("This page preserves every requirement audit, evidence citation and unresolved gap from the markdown ledger. Source span: `tessera-packages/tarwin/docs/spec-audit.md` lines 1–\(sourceEnd).")
                .docAttribute("audit-source-path", "tessera-packages/tarwin/docs/spec-audit.md")
                .docAttribute("audit-source-lines", "1-\(sourceEnd)")
                .docAttribute("audit-source-sha256", "\(digest)")

            DocText("Requirement and evidence ledger").docHeading(1).tocID("requirement-and-evidence-ledger")

    """

    for index in 0..<entryCount {
      let sourceStart = index * 4 + 2
      let sourceLineEnd = sourceStart + 3
      page += [
        "        DocMarkdown(#\"\"\"",
        "        requirement \(index)",
        "          continued evidence \(index)",
        "          further evidence \(index)",
        "          final evidence \(index)",
        "        \"\"\"#)",
        "            .docListItem(level: 1)",
        "            .docAttribute(\"audit-list-level\", \"0\")",
        "            .docAttribute(\"audit-node-index\", \"\(index + 1)\")",
        "            .docAttribute(\"audit-node-source-lines\", \"\(sourceStart)-\(sourceLineEnd)\")",
        "",
        "",
      ].joined(separator: "\n")
    }
    page += """
        }
    }
    """

    try page.write(
      toFile: (shardDirectory as NSString).appendingPathComponent("Section35DiagnosticsAudit.swift"),
      atomically: true,
      encoding: .utf8
    )
  }

  private func writeScaledSystemsLedger(repository: String, entriesPerSection: Int) throws {
    let docsDirectory = (repository as NSString).appendingPathComponent("tessera-packages/tarwin/docs")
    try FileManager.default.createDirectory(atPath: docsDirectory, withIntermediateDirectories: true)

    var markdownLines = ["fixture preface"]
    for number in 19...35 {
      markdownLines.append("### §\(number) Systems section — Partial")
      for index in 0..<entriesPerSection {
        markdownLines.append("- requirement \(number).\(index)")
        markdownLines.append("  continued evidence \(index)")
        markdownLines.append("  further evidence \(index)")
        markdownLines.append("  final evidence \(index)")
      }
      markdownLines.append("")
    }
    try markdownLines.joined(separator: "\n").write(
      toFile: (docsDirectory as NSString).appendingPathComponent("spec-audit.md"),
      atomically: true,
      encoding: .utf8
    )
  }

  private func writeMinimalSystemsLedger(
    repository: String,
    sectionNineteenBody: String? = nil
  ) throws {
    let docsDirectory = (repository as NSString).appendingPathComponent("tessera-packages/tarwin/docs")
    try FileManager.default.createDirectory(atPath: docsDirectory, withIntermediateDirectories: true)

    var markdownLines = ["fixture preface"]
    for number in 19...35 {
      markdownLines.append("### §\(number) Systems section — Partial")
      if number == 19, let sectionNineteenBody {
        markdownLines.append(sectionNineteenBody)
      } else {
        markdownLines.append("- requirement \(number)")
      }
      markdownLines.append("")
    }
    try markdownLines.joined(separator: "\n").write(
      toFile: (docsDirectory as NSString).appendingPathComponent("spec-audit.md"),
      atomically: true,
      encoding: .utf8
    )
  }

  private func makeTemporaryDirectory() throws -> String {
    let path = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("systems-spec-audit-verifier-tests")
      .appendingPathComponent(UUID().uuidString)
      .path
    try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
    return path
  }

  private func failureText(_ verifier: SystemsSpecAuditVerifier) -> String {
    verifier.failures.map { "\($0.check): \($0.message)" }.joined(separator: "\n")
  }

  private func syntheticSection35Page(digest: String) -> String {
    ##"""
    import DocKit

    /// Specification audit for §35, Diagnostics. Status: Partial.
    ///
    /// Converted at full fidelity from `tessera-packages/tarwin/docs/spec-audit.md` lines 1–8.
    /// The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end.
    @DocPage(title: "§35 Diagnostics — Partial", path: "tarwin/spec-audit/systems/35-diagnostics")
    enum Section35DiagnosticsAudit {
        static let content: [DocNode] = DocContentBuilder.build {
            DocText("Status: Partial")
                .docAttribute("audit-status", "partial")

            DocText(#"""
            This page preserves every requirement audit, mechanism, partial-mechanism and gap assessment, evidence citation and unresolved gap from the markdown ledger. The original audit-entry order, hard-wrapped evidence lines and list nesting are preserved. Ledger prose is carried in DocKit markdown nodes, so inline code spans, emphasis and links remain exact markdown rather than being flattened or stripped. Markdown list markers are represented as typed DocKit list levels rather than substitute visible glyphs; parent continuation indentation is structural metadata rather than whitespace that extraction can normalise away. Every payload node carries one-based `audit-node-index` and exact `audit-node-source-lines` provenance metadata. Source span: `tessera-packages/tarwin/docs/spec-audit.md` lines 1–8. The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end; this conversion does not delete or rewrite it.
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
    """##.replacingOccurrences(of: "__DIGEST__", with: digest) + "\n"
  }
}
