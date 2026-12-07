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
    XCTAssertNil(payload[1].level)
    XCTAssertNil(payload[1].typedListLevel)
    XCTAssertEqual(payload[1].continuationLevel, 0)
    XCTAssertEqual(payload[1].nodeIndex, 8)
    XCTAssertEqual(payload[1].sourceStart, 24)
    XCTAssertEqual(payload[1].sourceEnd, 24)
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

  func testSHA256MatchesStandardWorkedExample() {
    XCTAssertEqual(
      SHA256.hexDigest(bytes: Array("abc".utf8)),
      "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
    )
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
