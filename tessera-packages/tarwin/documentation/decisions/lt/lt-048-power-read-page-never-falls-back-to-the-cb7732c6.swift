import DocKit

/// DocKit conversion of `LT-048` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-048 — Power.read(page:) never falls back to the kernel: it returns the page's consistent…", path: "tarwin/decisions/lt/lt-048-power-read-page-never-falls-back-to-the-cb7732c6")
enum DecisionLT048PowerReadPageNeverFallsBackCB7732C6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `Power.read(page:)` never falls back to the kernel: it returns the page's consistent valid record, answers `ShouldWait` when the page has never been published (sequence zero) or the publisher keeps it under update through the reader's bounded attempts, and answers `BadState` when a consistent record has a field outside the ranges LibTessera section 18.1 defines. The raw kernel call remains the kernel mechanism behind the power implementation; the user-facing shared-page form has no fallback.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera sections 18.1 and 18.2 say the record is read from a system-maintained shared page with no trap, so a page that cannot be read is not a reason to enter the kernel. The specification gives no error for a publisher that never finishes or publishes impossible bytes, since a correct publisher does neither; `ShouldWait` is the existing retryable transient state and `BadState` the existing object-state error, and neither manufactures data the caller cannot trust. Sequence zero is the kernel writer's initial state, not a published zero record (`tarwin-power/Sources/TarwinPower/PowerPage.swift`).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2220, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
