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
}
