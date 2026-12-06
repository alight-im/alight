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
            .docAttribute("audit-continuation-level", "0")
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
    XCTAssertEqual(payload[1].continuationLevel, 0)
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

    XCTAssertEqual(FoundationSpecAuditVerifier().countFlatBuilderItems(source), 3)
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
