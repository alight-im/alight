import DocKit

/// DocKit conversion of `OB-034` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-034 — The Perfetto exporter names a kernel event by class and phase (for example a system…", path: "tarwin/decisions/ob/ob-034-the-perfetto-exporter-names-a-kernel-event-by-7545e6cb")
enum DecisionOB034ThePerfettoExporterNamesAKernel7545E6CB {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The Perfetto exporter names a kernel event by class and phase (for example a system call's entry and exit, a block operation's request and completion, a network direction) and attaches its identifiers as named annotations in place of the raw subject and value words. A kernel record that is not a valid event stops the drain as invalid, like any other malformed slot.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A trace viewer filters and groups by event name, and raw packed words are not readable there. Entry and exit stay instants because a CPU track interleaves threads, so slices would not nest.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 424, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
