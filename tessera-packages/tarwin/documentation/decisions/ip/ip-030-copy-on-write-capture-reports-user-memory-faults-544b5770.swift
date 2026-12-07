import DocKit

/// DocKit conversion of `IP-030` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-030 — Copy-on-write capture reports user-memory faults separately from internal snapshot failures.", path: "tarwin/decisions/ip/ip-030-copy-on-write-capture-reports-user-memory-faults-544b5770")
enum DecisionIP030CopyOnWriteCaptureReportsUser544B5770 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Copy-on-write capture reports user-memory faults separately from internal snapshot failures. `ChannelCaptureResult.invalidUser` completes as `InvalidArgument`; a malformed capture token or snapshot-invariant failure remains the internal fault path.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §10.3 requires a fault in the kernel user-copy path to return `InvalidArgument`, while LibTessera channel semantics still consume transferable handles once the write is attempted. A single nil capture result could not distinguish an invalid user range from memory-manager corruption without either misreporting the user error or treating corruption as a benign argument fault.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1407, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
