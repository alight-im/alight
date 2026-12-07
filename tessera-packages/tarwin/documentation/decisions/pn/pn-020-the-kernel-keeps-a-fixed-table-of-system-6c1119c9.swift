import DocKit

/// DocKit conversion of `PN-020` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-020 — The kernel keeps a fixed table of system-critical services registered by tessera.init.", path: "tarwin/decisions/pn/pn-020-the-kernel-keeps-a-fixed-table-of-system-6c1119c9")
enum DecisionPN020TheKernelKeepsAFixedTable6C1119C9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The kernel keeps a fixed table of system-critical services registered by `tessera.init`. Loss of `tessera.init` itself, or of a system-critical process nobody supervises, panics at once. Loss of a supervised service is reported to `tessera.init`, which must register the replacement within a deadline (train value 30 s). A missed deadline, `tessera.init` reporting that the restart failed, or the fifth loss of one service within 5 minutes panics with `TARWIN-P0005`. Only `tessera.init` may register services.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §30.2 item 3 and §30.1. "Cannot be restarted" needs a kernel-enforced meaning, or a hung or crash-looping service would leave the system without a critical service forever. The table is consulted only when a process flagged system-critical is lost, and the timer path reads one stored earliest deadline.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2784, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
