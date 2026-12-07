import DocKit

/// DocKit conversion of `HK-008` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HK-008 — Hosted thread execution metadata charges each live registered ThreadExecution…", path: "tarwin/decisions/hk/hk-008-hosted-thread-execution-metadata-charges-each-live-c2fa066d")
enum DecisionHK008HostedThreadExecutionMetadataChargesEachC2FA066D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Hosted thread execution metadata charges each live registered `ThreadExecution` allocation to the process executing that thread, not to the family of movable thread handles. Handles may move across processes or outlive termination for inspection, but they neither move machine execution nor keep that execution state owned by another process; when the executing process leaves the live process table the charge becomes external rather than transferring to observers.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §13.13 requires kernel memory charged to processes but does not divide object payloads from handle metadata. Thread execution state is unlike memory objects or channel endpoints: its useful lifetime is controlled by the executing process even when observer handles cross process boundaries. Direct executing-process ownership is therefore the narrowest rule that charges memory whose death is actually tied to that process, while HK-006 handle reachability remains correct for the object header itself.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 991, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
