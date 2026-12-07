import DocKit

/// DocKit conversion of `OB-022` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-022 — Boot-time panic collection is a commit-last archival transaction driven by the…", path: "tarwin/decisions/ob/ob-022-boot-time-panic-collection-is-a-commit-last-019cb79b")
enum DecisionOB022BootTimePanicCollectionIsA019CB79B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Boot-time panic collection is a commit-last archival transaction driven by the collector itself: begin receives the exact validated size, the collector copies each validated byte in order, finish publishes the archive, and only then is the RAM record cleared. A begin, byte or finish failure leaves the record committed.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.4 requires the logger service to collect the preserved record at the next boot but does not define the handoff. A size-only callback forces the archiver to capture an unrelated memory accessor and can accidentally copy bytes outside the validated evidence, while a closure-valued bounded reader is not representable in Tarwin's no-allocation Embedded Swift kernel profile. Collector-driven copy makes the evidence extent exact and preserves clear-after-archive failure ordering without allocation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 412, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
