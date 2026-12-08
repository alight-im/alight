import XCTest
@testable import TarwinDocumentationIndexVerificationCore

final class TarwinDocumentationIndexVerifierTests: XCTestCase {
  func testMarkdownEventsKeepFenceCommentsAsContent() {
    let shape = TarwinDocumentationIndexVerifier.parseMarkdownEvents("""
    # Operator guide

    ## Trusted setup ##

    Follow the exact command block.

    ```sh
    # This is a shell comment, not a markdown heading.
    probe --enroll
    ```
    """)

    XCTAssertEqual(shape.firstHeadingLevel, 1)
    XCTAssertEqual(shape.firstHeadingText, "Operator guide")
    XCTAssertEqual(
      shape.events,
      [
        .heading(level: 1, text: "Trusted setup"),
        .content("Follow the exact command block."),
        .content("```sh"),
        .content("# This is a shell comment, not a markdown heading."),
        .content("probe --enroll"),
        .content("```"),
      ]
    )
  }

  func testMarkdownEventsTreatCRLFAsLineEndingsRatherThanContent() {
    let shape = TarwinDocumentationIndexVerifier.parseMarkdownEvents("# Guide\r\n\r\nIntro.\r\n## Use\r\nRun it.\r\n")

    XCTAssertEqual(
      shape.events,
      [
        .content("Intro."),
        .heading(level: 1, text: "Use"),
        .content("Run it."),
      ]
    )
  }

  func testSourcePairMapAcceptsMarkdownAndCaseInsensitiveExtensions() {
    let pairs = TarwinDocumentationIndexVerifier.parsePairs(in: """
    `docs/UPPER.MD` — 1 carried line, page `tarwin/upper`, `Upper.swift`.
    `docs/long.markdown` — 2 carried lines, page `tarwin/long`, `Long.swift`.
    """)

    XCTAssertEqual(pairs.map(\.sourcePath), ["docs/UPPER.MD", "docs/long.markdown"])
  }

  func testMarkdownEventsRequireCompleteSourceSequence() {
    let shape = TarwinDocumentationIndexVerifier.parseMarkdownEvents("""
    # Title

    first
    ### Deep heading
    second
    """)

    XCTAssertEqual(
      shape.events,
      [
        .content("first"),
        .heading(level: 2, text: "Deep heading"),
        .content("second"),
      ]
    )
  }

  func makeExistingConversionPage(title: String = "Stale title") -> String {
    ##"""
    import DocKit

    /// Fixture documentation retained by conversion emission.
    @DocPage(title: "\##(title)", path: "tarwin/test")
    enum TestPage {
        static let content: [DocNode] = DocContentBuilder.build {
            DocMarkdown(#"""
            stale content that must be replaced
            """#)
        }
    }
    """##
  }

  func testConversionEmissionPreservesTheMarkdownEventSequence() throws {
    let markdown = """
    # Operator guide

    Introduce the exact command block.

    ## Trusted setup

    Run it.

    ```sh
    # This is a shell comment, not a markdown heading.
    probe --enroll
    ```

    ### Deep detail

    Keep    indentation.
    """
    let rewritten = try TarwinDocumentationIndexVerifier.rewrittenDocKitPage(
      markdown: markdown,
      existingPage: makeExistingConversionPage()
    )

    XCTAssertEqual(
      TarwinDocumentationIndexVerifier.parsePageEvents(rewritten)?.events,
      TarwinDocumentationIndexVerifier.parseMarkdownEvents(markdown).events
    )
  }

  func testConversionEmissionGivesTypedHeadingsDeterministicDocKitAnchors() throws {
    let rewritten = try TarwinDocumentationIndexVerifier.rewrittenDocKitPage(
      markdown: "# Operator guide\n\nBody.\n\n## Trusted setup\n\nRun it.\n\n### Deep detail\n\nKeep it.\n",
      existingPage: makeExistingConversionPage()
    )

    XCTAssertEqual(
      TarwinDocumentationIndexVerifier.parsePageEvents(rewritten)?.headingAnchors.map(\.anchor),
      ["trusted-setup", "deep-detail"]
    )
  }

  func testConversionEmissionPreservesAdditiveIntegrationAfterTheSourceEndMarker() throws {
    let markedPage = makeExistingConversionPage().replacingOccurrences(
      of: "    }\n}",
      with: """
              // tarwin-operator-conversion-source-end

              DocLink(title: "Integration navigation (`tarwin/integration`) — `Integration.swift`.", destination: "doc:tarwin/integration")
          }
      }

      """
    )

    let rewritten = try TarwinDocumentationIndexVerifier.rewrittenDocKitPage(
      markdown: "# Operator guide\n\nedited source line\n",
      existingPage: markedPage
    )

    guard let sourceRange = rewritten.range(of: "edited source line"),
          let additiveRange = rewritten.range(of: "Integration navigation") else {
      XCTFail("the rewrite dropped either converted source content or additive integration navigation")
      return
    }
    XCTAssertLessThan(sourceRange.lowerBound, additiveRange.lowerBound)
  }

  func testConversionEmissionIsIdempotentAfterTheSourceEndMarker() throws {
    let markedPage = makeExistingConversionPage().replacingOccurrences(
      of: "    }\n}",
      with: """
              // tarwin-operator-conversion-source-end

              DocLink(title: "Integration navigation (`tarwin/integration`) — `Integration.swift`.", destination: "doc:tarwin/integration")
          }
      }

      """
    )
    let markdown = "# Operator guide\n\nedited source line\n"
    let once = try TarwinDocumentationIndexVerifier.rewrittenDocKitPage(
      markdown: markdown,
      existingPage: markedPage
    )

    let twice = try TarwinDocumentationIndexVerifier.rewrittenDocKitPage(
      markdown: markdown,
      existingPage: once
    )

    XCTAssertEqual(twice, once)
  }

  func testConversionEmissionRejectsUnmarkedAdditiveIntegrationRatherThanDiscardingIt() {
    let unmarkedPage = makeExistingConversionPage().replacingOccurrences(
      of: "    }\n}",
      with: """
              DocLink(title: "Integration navigation (`tarwin/integration`) — `Integration.swift`.", destination: "doc:tarwin/integration")
          }
      }

      """
    )

    XCTAssertThrowsError(
      try TarwinDocumentationIndexVerifier.rewrittenDocKitPage(
        markdown: "# Operator guide\n\nedited source line\n",
        existingPage: unmarkedPage
      )
    ) { error in
      XCTAssertEqual(
        error as? TarwinDocumentationIndexVerifier.ConversionEmissionError,
        .additiveContentWithoutSourceEndMarker
      )
    }
  }

  func testConversionEmissionRenewsThePageTitleFromTheFirstHeading() throws {
    let rewritten = try TarwinDocumentationIndexVerifier.rewrittenDocKitPage(
      markdown: "# Operator guide\n\nBody.\n",
      existingPage: makeExistingConversionPage()
    )

    XCTAssertEqual(TarwinDocumentationIndexVerifier.parsePageEvents(rewritten)?.title, "Operator guide")
  }

  func testConversionEmissionRejectsContentBeforeTheFirstHeading() {
    XCTAssertThrowsError(
      try TarwinDocumentationIndexVerifier.rewrittenDocKitPage(
        markdown: "Unowned introduction.\n\n# Operator guide\n",
        existingPage: makeExistingConversionPage()
      )
    ) { error in
      XCTAssertEqual(
        error as? TarwinDocumentationIndexVerifier.ConversionEmissionError,
        .contentBeforeFirstHeading
      )
    }
  }

  func testConversionEmissionRejectsAMissingFirstHeading() {
    XCTAssertThrowsError(
      try TarwinDocumentationIndexVerifier.rewrittenDocKitPage(
        markdown: "",
        existingPage: makeExistingConversionPage()
      )
    ) { error in
      XCTAssertEqual(
        error as? TarwinDocumentationIndexVerifier.ConversionEmissionError,
        .missingFirstHeading
      )
    }
  }

  func testConversionEmissionRejectsAMissingPageAnnotation() {
    XCTAssertThrowsError(
      try TarwinDocumentationIndexVerifier.rewrittenDocKitPage(
        markdown: "# Operator guide\n\nBody.\n",
        existingPage: "enum TestPage {}\n"
      )
    ) { error in
      XCTAssertEqual(
        error as? TarwinDocumentationIndexVerifier.ConversionEmissionError,
        .missingPageAnnotation
      )
    }
  }

  func testConversionEmissionRejectsAMissingContentBuilder() {
    XCTAssertThrowsError(
      try TarwinDocumentationIndexVerifier.rewrittenDocKitPage(
        markdown: "# Operator guide\n\nBody.\n",
        existingPage: "@DocPage(title: \"Stale\", path: \"tarwin/test\")\nenum TestPage {}\n"
      )
    ) { error in
      XCTAssertEqual(
        error as? TarwinDocumentationIndexVerifier.ConversionEmissionError,
        .missingContentBuilder
      )
    }
  }

  func testConversionEmissionRejectsARepeatedTopLevelHeading() {
    XCTAssertThrowsError(
      try TarwinDocumentationIndexVerifier.rewrittenDocKitPage(
        markdown: "# Operator guide\n\nBody.\n\n# Another top-level heading\n",
        existingPage: makeExistingConversionPage()
      )
    ) { error in
      XCTAssertEqual(
        error as? TarwinDocumentationIndexVerifier.ConversionEmissionError,
        .repeatedTopLevelHeading("Another top-level heading")
      )
    }
  }

  func testConversionEmissionRejectsTheRawDelimiterShape() {
    XCTAssertThrowsError(
      try TarwinDocumentationIndexVerifier.rewrittenDocKitPage(
        markdown: "# Operator guide\n\nBody.\n\n\"\"\"#)\n",
        existingPage: makeExistingConversionPage()
      )
    ) { error in
      XCTAssertEqual(
        error as? TarwinDocumentationIndexVerifier.ConversionEmissionError,
        .rawDelimiterConflict
      )
    }
  }

  func testConversionEmissionRejectsUnmarkedAdditiveMarkdownBehindATypedHeading() {
    let unmarkedPage = makeExistingConversionPage().replacingOccurrences(
      of: "    }\n}",
      with: """
              DocText("Additive integration").docHeading(1).tocID("additive-integration")

              DocMarkdown(#\"\"\"
              Integration context that must not be discarded.
              \"\"\"#)
          }
      }

      """
    )

    XCTAssertThrowsError(
      try TarwinDocumentationIndexVerifier.rewrittenDocKitPage(
        markdown: "# Operator guide\n\nedited source line\n",
        existingPage: unmarkedPage
      )
    ) { error in
      XCTAssertEqual(
        error as? TarwinDocumentationIndexVerifier.ConversionEmissionError,
        .additiveContentWithoutSourceEndMarker
      )
    }
  }

  func testConversionEmissionRejectsTheSourceEndMarkerShape() {
    XCTAssertThrowsError(
      try TarwinDocumentationIndexVerifier.rewrittenDocKitPage(
        markdown: "# Operator guide\n\nBody.\n\n// tarwin-operator-conversion-source-end\n",
        existingPage: makeExistingConversionPage()
      )
    ) { error in
      XCTAssertEqual(
        error as? TarwinDocumentationIndexVerifier.ConversionEmissionError,
        .sourceEndMarkerConflict
      )
    }
  }

  func testPageEventsPreservePayloadIndentationAndNodeOrder() {
    let page = ##"""
import DocKit

  @DocPage(title: "Operator guide", path: "tarwin/test")
enum TestPage {
  static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        carried
          indented

        """#)
        DocText("Trusted setup").docHeading(1).tocID("trusted-setup")
        DocMarkdown(#"""
        after
        """#)
  }
}
"""##

    let shape = TarwinDocumentationIndexVerifier.parsePageEvents(page)

    XCTAssertEqual(shape?.title, "Operator guide")
    XCTAssertEqual(shape?.path, "tarwin/test")
    XCTAssertEqual(
      shape?.events,
      [
        .content("carried"),
        .content("  indented"),
        .heading(level: 1, text: "Trusted setup"),
        .content("after"),
      ]
    )
  }

  func writeFixture(_ text: String, to url: URL) throws {
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    // Files in the real tree are normalized text ending in exactly one
    // trailing newline; the fixtures mirror that so byte-level emitter
    // comparisons exercise the same shape the audit sees in production.
    let normalized = text.hasSuffix("\n") || text.isEmpty ? text : text + "\n"
    try normalized.write(to: url, atomically: true, encoding: .utf8)
  }

  func makeTarwinFixture() throws -> URL {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("tarwin-documentation-verifier-\(UUID().uuidString)")

    try writeFixture(
      """
      # Guide

      Intro.

      ## Use
      Run it.
      """,
      to: root.appendingPathComponent("docs/guide.md")
    )

    try writeFixture(
      ##"""
      import DocKit

      @DocPage(title: "Guide", path: "tarwin")
      enum TarwinDocumentationIndex {
          static let content: [DocNode] = DocContentBuilder.build {
              DocMarkdown(#"""
              Intro.
              """#)

              DocText("Use").docHeading(1).tocID("use")

              DocMarkdown(#"""
              Run it.
              """#)

              // tarwin-operator-conversion-source-end

              DocText(#"""
              Catalogue completeness at this ledger revision: all 2 other non-decision DocKit page files under `tessera-packages/tarwin/documentation` are named below, as are the 0 root decision-ledger pages and the 0 additive decision shard gateway pages. The additive decision inventory matches the tree exactly at those 0 prefix shards carrying 0 row pages.
              """#)

              DocLink(title: "Guide extras (`tarwin/guide-extras`) — `validation/GuideExtras.swift`.", destination: "doc:tarwin/guide-extras")

              DocLink(title: "Conversion integrity (`tarwin/validation/conversion-integrity`) — `validation/ConversionIntegrity.swift`.", destination: "doc:tarwin/validation/conversion-integrity")

              DocText("Conversion coverage").docHeading(1).tocID("conversion-coverage")

              DocText(#"""
              This ledger tracks every markdown source. The conversion map carries 1 source/page pairs, 2 ordered nonheading content lines, 1 exact first-heading page titles and 1 typed lower-level headings. The strict pipeline run behind this revision processed 3 page units with zero diagnostics.
              """#)

              DocText(#"""
              Markdown inventory state counts at this ledger revision: 1 sources, 1 converted, 0 in progress, 0 pending.
              """#)

              DocText(#"""
              `docs/guide.md` — converted into this index page, `tarwin`, in `TarwinDocumentationIndex.swift`.
              """#)
          }
      }
      """##,
      to: root.appendingPathComponent("documentation/TarwinDocumentationIndex.swift")
    )

    try writeFixture(
      ##"""
      import DocKit

      @DocPage(title: "Conversion integrity", path: "tarwin/validation/conversion-integrity")
      enum ConversionIntegrity {
          static let content: [DocNode] = DocContentBuilder.build {
              DocMarkdown(#"""
              `docs/guide.md` — 2 carried lines, 1 typed heading, page `tarwin`, `TarwinDocumentationIndex.swift`.
              At this ledger revision the operator conversion set contains 1 source/page pairs carrying 2 ordered nonheading content lines, 1 exact first-heading page titles and 1 typed lower-level headings.
              At this ledger revision the strict pipeline has processed the complete tree end-to-end: 3 page units with zero diagnostics.
              """#)
          }
      }
      """##,
      to: root.appendingPathComponent("documentation/validation/ConversionIntegrity.swift")
    )

    try writeFixture(
      ##"""
      import DocKit

      @DocPage(title: "Guide extras", path: "tarwin/guide-extras")
      enum GuideExtras {
          static let content: [DocNode] = DocContentBuilder.build {
              DocMarkdown(#"""
              Additive navigation.
              """#)
          }
      }
      """##,
      to: root.appendingPathComponent("documentation/validation/GuideExtras.swift")
    )

    // Host audit tooling lives under a `verification` directory. It is not a
    // documentation page even when its source text spells the attribute at a
    // line start inside a string literal, and it must neither be catalogued
    // nor rejected as an unannotated swift file.
    try writeFixture(
      "// swift-tools-version: 6.0\nimport PackageDescription\nlet package = Package(name: \"FixtureAuditTool\")\n",
      to: root.appendingPathComponent("documentation/validation/verification/Package.swift")
    )
    try writeFixture(
      "enum FixtureAuditTool {\n  static let attributeSpelling = \"\"\"\n@DocPage(title: \"Not a page\", path: \"tarwin/not-a-page\")\n\"\"\"\n}\n",
      to: root.appendingPathComponent("documentation/validation/verification/Sources/FixtureAuditTool.swift")
    )

    return root
  }

  func testVerifierAcceptsACompleteMinimalConversion() throws {
    let root = try makeTarwinFixture()
    defer { try? FileManager.default.removeItem(at: root) }
    var verifier = TarwinDocumentationIndexVerifier()
    verifier.printsFailures = false

    verifier.verify(tarwinRoot: root.path)

    XCTAssertTrue(verifier.failures.isEmpty, verifier.failures.map { "\($0.check): \($0.message)" }.joined(separator: "\n"))
  }

  func testVerifierRejectsAdditiveStructuralNodesWithoutTheSourceEndMarker() throws {
    let root = try makeTarwinFixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let indexURL = root.appendingPathComponent("documentation/TarwinDocumentationIndex.swift")
    let index = try String(contentsOf: indexURL, encoding: .utf8)
    try index.replacingOccurrences(of: "        // tarwin-operator-conversion-source-end\n\n", with: "")
      .write(to: indexURL, atomically: true, encoding: .utf8)
    var verifier = TarwinDocumentationIndexVerifier()
    verifier.printsFailures = false

    verifier.verify(tarwinRoot: root.path)

    XCTAssertTrue(
      verifier.failures.contains { failure in
        failure.check == "pair:docs/guide.md" && failure.message.contains("additive material after the complete source sequence without the // tarwin-operator-conversion-source-end boundary")
      },
      verifier.failures.map { "\($0.check): \($0.message)" }.joined(separator: "\n")
    )
  }

  func testVerifierRecordsAuditScaleStatistics() throws {
    let root = try makeTarwinFixture()
    defer { try? FileManager.default.removeItem(at: root) }
    var verifier = TarwinDocumentationIndexVerifier()
    verifier.printsFailures = false

    verifier.verify(tarwinRoot: root.path)

    XCTAssertEqual(
      verifier.statistics,
      TarwinDocumentationIndexVerifier.AuditStatistics(
        markdownSources: 1,
        strictSourcePagePairs: 1,
        carriedContentLines: 2,
        typedHeadings: 1,
        documentationPageUnits: 3
      )
    )
  }

  func testBenchmarkReportCarriesTheAuditScaleDimensions() {
    XCTAssertEqual(
      TarwinDocumentationIndexVerifier.benchmarkReport(
        elapsedMilliseconds: 17,
        statistics: TarwinDocumentationIndexVerifier.AuditStatistics(
          markdownSources: 2,
          strictSourcePagePairs: 1,
          carriedContentLines: 20,
          typedHeadings: 3,
          documentationPageUnits: 4
        )
      ),
      "BENCHMARK tarwin-documentation-index-audit elapsed_ms=17 page_units=4 markdown_sources=2 strict_pairs=1 carried_lines=20"
    )
  }

  func testBenchmarkModePerformsTheSameSuccessfulAudit() throws {
    let root = try makeTarwinFixture()
    defer { try? FileManager.default.removeItem(at: root) }
    var verifier = TarwinDocumentationIndexVerifier()
    verifier.printsFailures = false

    let exitCode = verifier.run(arguments: [
      "verify-tarwin-documentation-index",
      "--tarwin-root", root.path,
      "--benchmark",
    ])

    XCTAssertEqual(exitCode, 0)
  }

  func testVerifierRejectsUnheadedAdditiveMarkdownAfterCompleteSource() throws {
    let root = try makeTarwinFixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let indexURL = root.appendingPathComponent("documentation/TarwinDocumentationIndex.swift")
    let index = try String(contentsOf: indexURL, encoding: .utf8)
    let insertionPoint = "        Run it.\n        \"\"\"#)"
    let replacement = insertionPoint + "\n\n        DocMarkdown(#\"\"\"\n        Stale decision row.\n        \"\"\"#)"
    try index.replacingOccurrences(of: insertionPoint, with: replacement).write(to: indexURL, atomically: true, encoding: .utf8)
    var verifier = TarwinDocumentationIndexVerifier()
    verifier.printsFailures = false

    verifier.verify(tarwinRoot: root.path)

    XCTAssertTrue(
      verifier.failures.contains { failure in
        failure.check == "pair:docs/guide.md" && failure.message.contains("unheaded additive markdown")
      },
      verifier.failures.map { "\($0.check): \($0.message)" }.joined(separator: "\n")
    )
  }

  func testVerifierAcceptsAdditiveMarkdownBehindATypedHeading() throws {
    let root = try makeTarwinFixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let indexURL = root.appendingPathComponent("documentation/TarwinDocumentationIndex.swift")
    let index = try String(contentsOf: indexURL, encoding: .utf8)
    let insertionPoint = "        Run it.\n        \"\"\"#)"
    let replacement = insertionPoint + "\n\n        DocText(\"Additive conversion note\").docHeading(1).tocID(\"additive-conversion-note\")\n\n        DocMarkdown(#\"\"\"\n        Additional operator context.\n        \"\"\"#)"
    try index.replacingOccurrences(of: insertionPoint, with: replacement).write(to: indexURL, atomically: true, encoding: .utf8)
    var verifier = TarwinDocumentationIndexVerifier()
    verifier.printsFailures = false

    verifier.verify(tarwinRoot: root.path)

    XCTAssertTrue(verifier.failures.isEmpty, verifier.failures.map { "\($0.check): \($0.message)" }.joined(separator: "\n"))
  }

  func testVerifierAcceptsTheUnicodeDocKitSlugForAConvertedHeading() throws {
    let root = try makeTarwinFixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let sourceURL = root.appendingPathComponent("docs/guide.md")
    let source = try String(contentsOf: sourceURL, encoding: .utf8)
    try source.replacingOccurrences(
      of: "## Use",
      with: "## §21.2 Café endpoints — zero copy"
    ).write(to: sourceURL, atomically: true, encoding: .utf8)
    let indexURL = root.appendingPathComponent("documentation/TarwinDocumentationIndex.swift")
    let index = try String(contentsOf: indexURL, encoding: .utf8)
    try index.replacingOccurrences(
      of: "DocText(\"Use\").docHeading(1).tocID(\"use\")",
      with: "DocText(\"§21.2 Café endpoints — zero copy\").docHeading(1).tocID(\"21-2-café-endpoints-zero-copy\")"
    ).write(to: indexURL, atomically: true, encoding: .utf8)
    var verifier = TarwinDocumentationIndexVerifier()
    verifier.printsFailures = false

    verifier.verify(tarwinRoot: root.path)

    XCTAssertTrue(verifier.failures.isEmpty, verifier.failures.map { "\($0.check): \($0.message)" }.joined(separator: "\n"))
  }

  func testVerifierRejectsAConvertedHeadingWithoutAStableAnchor() throws {
    let root = try makeTarwinFixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let indexURL = root.appendingPathComponent("documentation/TarwinDocumentationIndex.swift")
    let index = try String(contentsOf: indexURL, encoding: .utf8)
    try index.replacingOccurrences(
      of: "DocText(\"Use\").docHeading(1).tocID(\"use\")",
      with: "DocText(\"Use\").docHeading(1)"
    ).write(to: indexURL, atomically: true, encoding: .utf8)
    var verifier = TarwinDocumentationIndexVerifier()
    verifier.printsFailures = false

    verifier.verify(tarwinRoot: root.path)

    XCTAssertTrue(
      verifier.failures.contains { failure in
        failure.check == "pair:docs/guide.md" && failure.message.contains("has no stable table-of-contents anchor")
      },
      verifier.failures.map { "\($0.check): \($0.message)" }.joined(separator: "\n")
    )
  }

  func testVerifierRejectsAConvertedHeadingAnchorThatDriftsFromTheDocKitSlug() throws {
    let root = try makeTarwinFixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let indexURL = root.appendingPathComponent("documentation/TarwinDocumentationIndex.swift")
    let index = try String(contentsOf: indexURL, encoding: .utf8)
    try index.replacingOccurrences(
      of: "DocText(\"Use\").docHeading(1).tocID(\"use\")",
      with: "DocText(\"Use\").docHeading(1).tocID(\"operator-use\")"
    ).write(to: indexURL, atomically: true, encoding: .utf8)
    var verifier = TarwinDocumentationIndexVerifier()
    verifier.printsFailures = false

    verifier.verify(tarwinRoot: root.path)

    XCTAssertTrue(
      verifier.failures.contains { failure in
        failure.check == "pair:docs/guide.md" && failure.message.contains("does not equal the deterministic DocKit slug")
      },
      verifier.failures.map { "\($0.check): \($0.message)" }.joined(separator: "\n")
    )
  }

  func testVerifierRejectsAdditiveProseInterleavedWithTheSourceSequence() throws {
    let root = try makeTarwinFixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let indexURL = root.appendingPathComponent("documentation/TarwinDocumentationIndex.swift")
    let index = try String(contentsOf: indexURL, encoding: .utf8)
    let insertionPoint = "        Intro.\n        \"\"\"#)"
    let replacement = insertionPoint + "\n\n        DocText(#\"\"\"\n        This integration note splits the converted source.\n        \"\"\"#)"
    try index.replacingOccurrences(of: insertionPoint, with: replacement).write(to: indexURL, atomically: true, encoding: .utf8)
    var verifier = TarwinDocumentationIndexVerifier()
    verifier.printsFailures = false

    verifier.verify(tarwinRoot: root.path)

    XCTAssertTrue(
      verifier.failures.contains { failure in
        failure.check == "pair:docs/guide.md" && failure.message.contains("additive prose is interleaved")
      },
      verifier.failures.map { "\($0.check): \($0.message)" }.joined(separator: "\n")
    )
  }

  func testVerifierRejectsADroppedConvertedSourceLine() throws {
    let root = try makeTarwinFixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let indexURL = root.appendingPathComponent("documentation/TarwinDocumentationIndex.swift")
    let index = try String(contentsOf: indexURL, encoding: .utf8)
    try index.replacingOccurrences(of: "Run it.\n", with: "").write(to: indexURL, atomically: true, encoding: .utf8)
    var verifier = TarwinDocumentationIndexVerifier()
    verifier.printsFailures = false

    verifier.verify(tarwinRoot: root.path)

    XCTAssertTrue(
      verifier.failures.contains { failure in
        failure.check == "pair:docs/guide.md" && failure.message.contains("event stream diverges")
      },
      verifier.failures.map { "\($0.check): \($0.message)" }.joined(separator: "\n")
    )
  }

  func testVerifierInventoriesMarkdownExtensionsCaseInsensitively() throws {
    let root = try makeTarwinFixture()
    defer { try? FileManager.default.removeItem(at: root) }
    try writeFixture("# Uppercase extension\n", to: root.appendingPathComponent("docs/UPPER.MD"))
    var verifier = TarwinDocumentationIndexVerifier()
    verifier.printsFailures = false

    verifier.verify(tarwinRoot: root.path)

    XCTAssertTrue(
      verifier.failures.contains { failure in
        failure.check == "markdown-inventory" && failure.message.contains("docs/UPPER.MD")
      },
      verifier.failures.map { "\($0.check): \($0.message)" }.joined(separator: "\n")
    )
  }

  func testVerifierRejectsAStrictPairThatIsNotMarkedConverted() throws {
    let root = try makeTarwinFixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let indexURL = root.appendingPathComponent("documentation/TarwinDocumentationIndex.swift")
    let index = try String(contentsOf: indexURL, encoding: .utf8)
    let mutated = index
      .replacingOccurrences(of: "1 sources, 1 converted, 0 in progress, 0 pending", with: "1 sources, 0 converted, 0 in progress, 1 pending")
      .replacingOccurrences(of: "`docs/guide.md` — converted into this index page", with: "`docs/guide.md` — pending conversion into this index page")
    try mutated.write(to: indexURL, atomically: true, encoding: .utf8)
    var verifier = TarwinDocumentationIndexVerifier()
    verifier.printsFailures = false

    verifier.verify(tarwinRoot: root.path)

    XCTAssertTrue(
      verifier.failures.contains { failure in
        failure.check == "conversion-states" && failure.message.contains("not marked converted")
      },
      verifier.failures.map { "\($0.check): \($0.message)" }.joined(separator: "\n")
    )
  }

  func testVerifierRejectsCatalogueTitleDrift() throws {
    let root = try makeTarwinFixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let indexURL = root.appendingPathComponent("documentation/TarwinDocumentationIndex.swift")
    let index = try String(contentsOf: indexURL, encoding: .utf8)
    try index.replacingOccurrences(
      of: "Guide extras (`tarwin/guide-extras`)",
      with: "Wrong extras (`tarwin/guide-extras`)"
    ).write(to: indexURL, atomically: true, encoding: .utf8)
    var verifier = TarwinDocumentationIndexVerifier()
    verifier.printsFailures = false

    verifier.verify(tarwinRoot: root.path)

    XCTAssertTrue(
      verifier.failures.contains { failure in
        failure.check == "catalogue-details" && failure.message.contains("differs from the page title")
      },
      verifier.failures.map { "\($0.check): \($0.message)" }.joined(separator: "\n")
    )
  }

  func testVerifierRejectsDecisionRootCountDrift() throws {
    let root = try makeTarwinFixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let indexURL = root.appendingPathComponent("documentation/TarwinDocumentationIndex.swift")
    let index = try String(contentsOf: indexURL, encoding: .utf8)
    try index.replacingOccurrences(
      of: "as are the 0 root decision-ledger pages",
      with: "as are the 1 root decision-ledger pages"
    ).write(to: indexURL, atomically: true, encoding: .utf8)
    var verifier = TarwinDocumentationIndexVerifier()
    verifier.printsFailures = false

    verifier.verify(tarwinRoot: root.path)

    XCTAssertTrue(
      verifier.failures.contains { failure in
        failure.check == "catalogue-counts" && failure.message.contains("decision-root")
      },
      verifier.failures.map { "\($0.check): \($0.message)" }.joined(separator: "\n")
    )
  }

  func testVerifierRejectsAPlainTextCatalogueRow() throws {
    let root = try makeTarwinFixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let indexURL = root.appendingPathComponent("documentation/TarwinDocumentationIndex.swift")
    let index = try String(contentsOf: indexURL, encoding: .utf8)
    try index.replacingOccurrences(
      of: "DocLink(title: \"Guide extras (`tarwin/guide-extras`) — `validation/GuideExtras.swift`.\", destination: \"doc:tarwin/guide-extras\")",
      with: "Guide extras (`tarwin/guide-extras`) — `validation/GuideExtras.swift`."
    ).write(to: indexURL, atomically: true, encoding: .utf8)
    var verifier = TarwinDocumentationIndexVerifier()
    verifier.printsFailures = false

    verifier.verify(tarwinRoot: root.path)

    XCTAssertTrue(
      verifier.failures.contains { failure in
        failure.check == "catalogue-details" && failure.message.contains("plain text rather than typed DocLink navigation")
      },
      verifier.failures.map { "\($0.check): \($0.message)" }.joined(separator: "\n")
    )
  }

  func testVerifierRejectsCatalogueDestinationDriftBehindAnAccurateVisibleRow() throws {
    let root = try makeTarwinFixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let indexURL = root.appendingPathComponent("documentation/TarwinDocumentationIndex.swift")
    let index = try String(contentsOf: indexURL, encoding: .utf8)
    try index.replacingOccurrences(
      of: "destination: \"doc:tarwin/guide-extras\"",
      with: "destination: \"doc:tarwin/wrong-guide-extras\""
    ).write(to: indexURL, atomically: true, encoding: .utf8)
    var verifier = TarwinDocumentationIndexVerifier()
    verifier.printsFailures = false

    verifier.verify(tarwinRoot: root.path)

    XCTAssertTrue(
      verifier.failures.contains { failure in
        failure.check == "catalogue-details" && failure.message.contains("differs from its visible path")
      },
      verifier.failures.map { "\($0.check): \($0.message)" }.joined(separator: "\n")
    )
  }

  func testVerifierRejectsMalformedRootPageAnnotation() throws {
    let root = try makeTarwinFixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let indexURL = root.appendingPathComponent("documentation/TarwinDocumentationIndex.swift")
    let index = try String(contentsOf: indexURL, encoding: .utf8)
    try index.replacingOccurrences(
      of: "@DocPage(title: \"Guide\", path: \"tarwin\")",
      with: "@DocPage(title: \"Guide\")"
    ).write(to: indexURL, atomically: true, encoding: .utf8)
    var verifier = TarwinDocumentationIndexVerifier()
    verifier.printsFailures = false

    verifier.verify(tarwinRoot: root.path)

    XCTAssertTrue(
      verifier.failures.contains { failure in
        failure.check == "catalogue-annotations" && failure.message.contains("TarwinDocumentationIndex.swift")
      },
      verifier.failures.map { "\($0.check): \($0.message)" }.joined(separator: "\n")
    )
  }

  func testVerifierRejectsMalformedPageAnnotation() throws {
    let root = try makeTarwinFixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let pageURL = root.appendingPathComponent("documentation/validation/GuideExtras.swift")
    let page = try String(contentsOf: pageURL, encoding: .utf8)
    try page.replacingOccurrences(
      of: "@DocPage(title: \"Guide extras\", path: \"tarwin/guide-extras\")",
      with: "@DocPage(title: \"Guide extras\")"
    ).write(to: pageURL, atomically: true, encoding: .utf8)
    var verifier = TarwinDocumentationIndexVerifier()
    verifier.printsFailures = false

    verifier.verify(tarwinRoot: root.path)

    XCTAssertTrue(
      verifier.failures.contains { failure in
        failure.check == "catalogue-details" && failure.message.contains("could not parse the DocKit page annotation")
      },
      verifier.failures.map { "\($0.check): \($0.message)" }.joined(separator: "\n")
    )
  }

  func testVerifierRejectsAConvertedMultiPageSourceWithoutAnIntegrityOwner() throws {
    let root = try makeTarwinFixture()
    defer { try? FileManager.default.removeItem(at: root) }
    try writeFixture("# Multi\n", to: root.appendingPathComponent("docs/multi.md"))
    let indexURL = root.appendingPathComponent("documentation/TarwinDocumentationIndex.swift")
    let index = try String(contentsOf: indexURL, encoding: .utf8)
    let counted = index.replacingOccurrences(
      of: "1 sources, 1 converted",
      with: "2 sources, 2 converted"
    )
    let entry = "`docs/guide.md` — converted into this index page, `tarwin`, in `TarwinDocumentationIndex.swift`."
    let mutated = counted.replacingOccurrences(
      of: entry,
      with: entry + "\n`docs/multi.md` — converted into a multi-page shard."
    )
    try mutated.write(to: indexURL, atomically: true, encoding: .utf8)
    var verifier = TarwinDocumentationIndexVerifier()
    verifier.printsFailures = false

    verifier.verify(tarwinRoot: root.path)

    XCTAssertTrue(
      verifier.failures.contains { failure in
        failure.check == "conversion-states" && failure.message.contains("no conversion-integrity page names that source")
      },
      verifier.failures.map { "\($0.check): \($0.message)" }.joined(separator: "\n")
    )
  }

  func testVerifierRejectsUnannotatedSwiftFileOutsideVerificationTooling() throws {
    let root = try makeTarwinFixture()
    defer { try? FileManager.default.removeItem(at: root) }
    try writeFixture(
      "enum StrayHelper {}",
      to: root.appendingPathComponent("documentation/validation/StrayHelper.swift")
    )
    var verifier = TarwinDocumentationIndexVerifier()
    verifier.printsFailures = false

    verifier.verify(tarwinRoot: root.path)

    XCTAssertTrue(
      verifier.failures.contains { failure in
        failure.check == "catalogue-swift-files" && failure.message.contains("validation/StrayHelper.swift")
      },
      verifier.failures.map { "\($0.check): \($0.message)" }.joined(separator: "\n")
    )
  }

  func testVerifierRejectsAVerificationDirectoryWithoutAPackageManifest() throws {
    let root = try makeTarwinFixture()
    defer { try? FileManager.default.removeItem(at: root) }
    try writeFixture(
      "enum HiddenSource {}",
      to: root.appendingPathComponent("documentation/validation/rogue/verification/Sources/HiddenSource.swift")
    )
    var verifier = TarwinDocumentationIndexVerifier()
    verifier.printsFailures = false

    verifier.verify(tarwinRoot: root.path)

    XCTAssertTrue(
      verifier.failures.contains { failure in
        failure.check == "catalogue-verification-tooling" && failure.message.contains("validation/rogue/verification")
      },
      verifier.failures.map { "\($0.check): \($0.message)" }.joined(separator: "\n")
    )
  }

  func testVerifierRejectsUnexpectedDecisionPageDepth() throws {
    let root = try makeTarwinFixture()
    defer { try? FileManager.default.removeItem(at: root) }
    try writeFixture(
      ##"""
      import DocKit

      @DocPage(title: "Nested row", path: "tarwin/decisions/aa/nested-row")
      enum NestedRow {
          static let content: [DocNode] = DocContentBuilder.build {
          }
      }
      """##,
      to: root.appendingPathComponent("documentation/decisions/aa/nested/NestedRow.swift")
    )
    var verifier = TarwinDocumentationIndexVerifier()
    verifier.printsFailures = false

    verifier.verify(tarwinRoot: root.path)

    XCTAssertTrue(
      verifier.failures.contains { failure in
        failure.check == "catalogue-decisions" && failure.message.contains("neither shard root pages nor additive row pages")
      },
      verifier.failures.map { "\($0.check): \($0.message)" }.joined(separator: "\n")
    )
  }

  func testCatalogueIntegrationIsEmptyWhenTheCatalogueIsComplete() throws {
    let root = try makeTarwinFixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let indexText = try String(
      contentsOf: root.appendingPathComponent("documentation/TarwinDocumentationIndex.swift"),
      encoding: .utf8
    )

    let integration = TarwinDocumentationIndexVerifier.catalogueIntegration(
      indexText: indexText,
      documentationRoot: root.appendingPathComponent("documentation").path
    )

    XCTAssertTrue(integration.missingRows.isEmpty, integration.missingRows.joined(separator: "\n"))
  }

  func testCatalogueIntegrationEmitsTheExactAuditedRowForAnUncataloguedPage() throws {
    let root = try makeTarwinFixture()
    defer { try? FileManager.default.removeItem(at: root) }
    try writeFixture(
      ##"""
      import DocKit

      @DocPage(title: "Uncatalogued probe", path: "tarwin/validation/uncatalogued-probe")
      enum UncataloguedProbe {
          static let content: [DocNode] = DocContentBuilder.build {
              DocMarkdown(#"""
              Newly landed navigation.
              """#)
          }
      }
      """##,
      to: root.appendingPathComponent("documentation/validation/UncataloguedProbe.swift")
    )
    let indexText = try String(
      contentsOf: root.appendingPathComponent("documentation/TarwinDocumentationIndex.swift"),
      encoding: .utf8
    )

    let integration = TarwinDocumentationIndexVerifier.catalogueIntegration(
      indexText: indexText,
      documentationRoot: root.appendingPathComponent("documentation").path
    )

    XCTAssertEqual(
      integration.missingRows,
      [#"        DocLink(title: "Uncatalogued probe (`tarwin/validation/uncatalogued-probe`) — `validation/UncataloguedProbe.swift`.", destination: "doc:tarwin/validation/uncatalogued-probe")"#]
    )
  }

  func testCatalogueIntegrationEscapesTheEmittedRowStringLiteral() throws {
    let root = try makeTarwinFixture()
    defer { try? FileManager.default.removeItem(at: root) }
    try writeFixture(
      ##"""
      import DocKit

      @DocPage(title: "Quoted \"probe\" title", path: "tarwin/validation/quoted-probe")
      enum QuotedProbe {
          static let content: [DocNode] = DocContentBuilder.build {
          }
      }
      """##,
      to: root.appendingPathComponent("documentation/validation/QuotedProbe.swift")
    )
    let indexText = try String(
      contentsOf: root.appendingPathComponent("documentation/TarwinDocumentationIndex.swift"),
      encoding: .utf8
    )

    let integration = TarwinDocumentationIndexVerifier.catalogueIntegration(
      indexText: indexText,
      documentationRoot: root.appendingPathComponent("documentation").path
    )

    XCTAssertEqual(
      integration.missingRows,
      [#"        DocLink(title: "Quoted \"probe\" title (`tarwin/validation/quoted-probe`) — `validation/QuotedProbe.swift`.", destination: "doc:tarwin/validation/quoted-probe")"#]
    )
  }

  func testCatalogueIntegrationNamesAStaleCataloguedFile() throws {
    let root = try makeTarwinFixture()
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.removeItem(
      at: root.appendingPathComponent("documentation/validation/GuideExtras.swift")
    )
    let indexText = try String(
      contentsOf: root.appendingPathComponent("documentation/TarwinDocumentationIndex.swift"),
      encoding: .utf8
    )

    let integration = TarwinDocumentationIndexVerifier.catalogueIntegration(
      indexText: indexText,
      documentationRoot: root.appendingPathComponent("documentation").path
    )

    XCTAssertEqual(integration.staleCataloguedFiles, ["validation/GuideExtras.swift"])
  }

  func testCatalogueIntegrationCountsMatchTheFixtureTree() throws {
    let root = try makeTarwinFixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let indexText = try String(
      contentsOf: root.appendingPathComponent("documentation/TarwinDocumentationIndex.swift"),
      encoding: .utf8
    )

    let integration = TarwinDocumentationIndexVerifier.catalogueIntegration(
      indexText: indexText,
      documentationRoot: root.appendingPathComponent("documentation").path
    )

    XCTAssertEqual(
      [integration.nonDecisionPageCount, integration.pageUnitCount],
      [2, 3]
    )
  }

  func testEmitIntegrationModePerformsTheSameSuccessfulAudit() throws {
    let root = try makeTarwinFixture()
    defer { try? FileManager.default.removeItem(at: root) }
    var verifier = TarwinDocumentationIndexVerifier()
    verifier.printsFailures = false

    let exitCode = verifier.run(arguments: [
      "verify-tarwin-documentation-index",
      "--tarwin-root", root.path,
      "--emit-integration",
    ])

    XCTAssertEqual(exitCode, 0)
  }

  func testRepairReemitsADriftedPageAndMovesTheCounts() throws {
    let root = try makeTarwinFixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let sourceURL = root.appendingPathComponent("docs/guide.md")
    let source = try String(contentsOf: sourceURL, encoding: .utf8)
    try source.replacingOccurrences(of: "Run it.", with: "Run it.\nExactly once.")
      .write(to: sourceURL, atomically: true, encoding: .utf8)

    let report = TarwinDocumentationIndexVerifier.repairOperatorConversions(tarwinRoot: root.path)

    XCTAssertEqual(report.rewrittenPages, ["TarwinDocumentationIndex.swift"])
    var verifier = TarwinDocumentationIndexVerifier()
    verifier.printsFailures = false
    verifier.verify(tarwinRoot: root.path)
    XCTAssertTrue(verifier.failures.isEmpty, verifier.failures.map { "\($0.check): \($0.message)" }.joined(separator: "\n"))
    let page = try String(
      contentsOf: root.appendingPathComponent("documentation/TarwinDocumentationIndex.swift"),
      encoding: .utf8
    )
    XCTAssertTrue(page.contains("Exactly once."))
    XCTAssertTrue(page.contains("3 ordered nonheading content lines"))
  }

  func testRepairIsIdempotentWhenNothingDrifted() throws {
    let root = try makeTarwinFixture()
    defer { try? FileManager.default.removeItem(at: root) }

    let report = TarwinDocumentationIndexVerifier.repairOperatorConversions(tarwinRoot: root.path)

    XCTAssertTrue(report.rewrittenPages.isEmpty && report.recountedPairs.isEmpty && report.failures.isEmpty)
  }

  func testRepairLeavesARefusedPairUntouchedAndReportsIt() throws {
    let root = try makeTarwinFixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let sourceURL = root.appendingPathComponent("docs/guide.md")
    let source = try String(contentsOf: sourceURL, encoding: .utf8)
    try (source + "\n# Repeated top level\n")
      .write(to: sourceURL, atomically: true, encoding: .utf8)
    let pageURL = root.appendingPathComponent("documentation/TarwinDocumentationIndex.swift")

    let report = TarwinDocumentationIndexVerifier.repairOperatorConversions(tarwinRoot: root.path)

    XCTAssertEqual(report.failures.count, 1)
    XCTAssertTrue(report.rewrittenPages.isEmpty)
    let pageAfter = try String(contentsOf: pageURL, encoding: .utf8)
    XCTAssertFalse(pageAfter.contains("Repeated top level"), pageAfter)
    XCTAssertTrue(pageAfter.contains("Run it."), pageAfter)
  }

  func testVerifierAcceptsAMultilineDocPageAnnotation() throws {
    let root = try makeTarwinFixture()
    defer { try? FileManager.default.removeItem(at: root) }
    try writeFixture(
      ##"""
      import DocKit

      @DocPage(
        title: "Multiline annotation",
        path: "tarwin/validation/multiline-annotation")
      enum MultilineAnnotation {
          static let content: [DocNode] = DocContentBuilder.build {
              DocMarkdown(#"""
              Valid multi-line attribute layout.
              """#)
          }
      }
      """##,
      to: root.appendingPathComponent("documentation/validation/MultilineAnnotation.swift")
    )
    let indexText = try String(
      contentsOf: root.appendingPathComponent("documentation/TarwinDocumentationIndex.swift"),
      encoding: .utf8
    )

    let integration = TarwinDocumentationIndexVerifier.catalogueIntegration(
      indexText: indexText,
      documentationRoot: root.appendingPathComponent("documentation").path
    )

    XCTAssertEqual(integration.missingRows.count, 1)
    XCTAssertTrue(
      integration.missingRows.first?.contains("tarwin/validation/multiline-annotation") == true,
      integration.missingRows.joined(separator: "\n")
    )
  }

  func testRepairRecountsAboveOneThousandLinesInPlainDigits() throws {
    let root = try makeTarwinFixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let sourceURL = root.appendingPathComponent("docs/guide.md")
    let source = try String(contentsOf: sourceURL, encoding: .utf8)
    let bulk = (1...1050).map { "Bulk line \($0)." }.joined(separator: "\n")
    try source.replacingOccurrences(of: "Run it.", with: "Run it.\n" + bulk)
      .write(to: sourceURL, atomically: true, encoding: .utf8)

    let report = TarwinDocumentationIndexVerifier.repairOperatorConversions(tarwinRoot: root.path)

    XCTAssertTrue(report.failures.isEmpty, report.failures.joined(separator: "\n"))
    let integrity = try String(
      contentsOf: root.appendingPathComponent("documentation/validation/ConversionIntegrity.swift"),
      encoding: .utf8
    )
    XCTAssertTrue(
      integrity.contains("`docs/guide.md` — 1052 carried lines, 1 typed heading"),
      "per-pair entries carry plain digits rather than comma-grouped counts"
    )
    var verifier = TarwinDocumentationIndexVerifier()
    verifier.printsFailures = false
    verifier.verify(tarwinRoot: root.path)
    XCTAssertTrue(verifier.failures.isEmpty, verifier.failures.map { "\($0.check): \($0.message)" }.joined(separator: "\n"))
  }

  func testTypedCatalogueRequiresARealArticleInABook() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer {
      do { try FileManager.default.removeItem(at: root) }
      catch { XCTFail("Unable to remove fixture: \(error)") }
    }
    let catalogue = "DocLink(to: Page.self)"
    try writeFixture("enum Page: DocArticle {}", to: root.appendingPathComponent("Page.swift"))
    XCTAssertFalse(try TarwinDocumentationIndexVerifier.migratedCatalogueProblems(indexText: catalogue, sourceRoot: root).isEmpty)
    try writeFixture("enum Guide: DocBook { static var contents: [Chapter] { Chapter(\"Guide\") { Page.self } } }", to: root.appendingPathComponent("Guide.swift"))
    XCTAssertTrue(try TarwinDocumentationIndexVerifier.migratedCatalogueProblems(indexText: catalogue, sourceRoot: root).isEmpty)
    try writeFixture("enum OtherPage: DocArticle {}", to: root.appendingPathComponent("Page.swift"))
    XCTAssertFalse(try TarwinDocumentationIndexVerifier.migratedCatalogueProblems(indexText: catalogue, sourceRoot: root).isEmpty)
  }

  func testVerifierChecksMigratedLinksWithoutDiscardingLegacyChecks() throws {
    let fixture = try makeTarwinFixture()
    let container = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let tarwin = container.appendingPathComponent("tessera-packages/tarwin")
    try FileManager.default.createDirectory(at: tarwin.deletingLastPathComponent(), withIntermediateDirectories: true)
    try FileManager.default.moveItem(at: fixture, to: tarwin)
    defer {
      do { try FileManager.default.removeItem(at: container) }
      catch { XCTFail("Unable to remove fixture: \(error)") }
    }
    let sources = container.appendingPathComponent("docs/tessera-packages/Sources/TesseraPackagesDocumentation")
    try writeFixture("enum Page: DocArticle {}", to: sources.appendingPathComponent("Page.swift"))
    try writeFixture("enum Guide: DocBook { static var contents: [Chapter] { Chapter(\"Guide\") { Page.self } } }", to: sources.appendingPathComponent("TarwinDesignDecisions.swift"))
    let sibling = sources.deletingLastPathComponent().appendingPathComponent("AnotherSubsystem")
    try writeFixture("enum Unrelated: DocArticle {}", to: sibling.appendingPathComponent("Unrelated.swift"))
    try writeFixture("enum OtherGuide: DocBook { static var contents: [Chapter] { Chapter(\"Other\") { Unrelated.self } } }", to: sibling.appendingPathComponent("OtherGuide.swift"))
    let index = tarwin.appendingPathComponent("documentation/TarwinDocumentationIndex.swift")
    let original = try String(contentsOf: index, encoding: .utf8)
    let linked = original.replacingOccurrences(of: "DocText(\"Conversion coverage\")", with: "DocLink(to: Page.self)\nDocLink(to: Unrelated.self)\nDocText(\"Conversion coverage\")")
    try linked.write(to: index, atomically: true, encoding: .utf8)
    var verifier = TarwinDocumentationIndexVerifier()
    verifier.printsFailures = false
    verifier.verify(tarwinRoot: tarwin.path)
    XCTAssertTrue(verifier.failures.isEmpty, verifier.failures.map { "\($0.check): \($0.message)" }.joined(separator: "\n"))
    try writeFixture("enum Guide: DocBook {}", to: sources.appendingPathComponent("TarwinDesignDecisions.swift"))
    verifier = TarwinDocumentationIndexVerifier()
    verifier.printsFailures = false
    verifier.verify(tarwinRoot: tarwin.path)
    XCTAssertTrue(verifier.failures.contains { $0.check == "catalogue-typed-links" })
    try writeFixture("enum Guide: DocBook { static var contents: [Chapter] { Chapter(\"Guide\") { Page.self } } }", to: sources.appendingPathComponent("TarwinDesignDecisions.swift"))
    try writeFixture("# Guide\n\nChanged source.", to: tarwin.appendingPathComponent("docs/guide.md"))
    verifier = TarwinDocumentationIndexVerifier()
    verifier.printsFailures = false
    verifier.verify(tarwinRoot: tarwin.path)
    XCTAssertTrue(verifier.failures.contains { $0.check == "pair:docs/guide.md" })
  }

  func testTypedCatalogueVerificationAtScale() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer {
      do { try FileManager.default.removeItem(at: root) }
      catch { XCTFail("Unable to remove fixture: \(error)") }
    }
    var links = ""
    var placements = ""
    for index in 0..<1_000 {
      let name = "Page\(index)"
      try writeFixture("enum \(name): DocArticle {}", to: root.appendingPathComponent("\(name).swift"))
      links += "DocLink(to: \(name).self)\n"
      placements += "\(name).self\n"
    }
    try writeFixture("enum Guide: DocBook { \(placements) }", to: root.appendingPathComponent("Guide.swift"))
    measure {
      do {
        let problems = try TarwinDocumentationIndexVerifier.migratedCatalogueProblems(indexText: links, sourceRoot: root)
        XCTAssertTrue(problems.isEmpty)
      }
      catch { XCTFail("Typed catalogue verification failed: \(error)") }
    }
  }
}
