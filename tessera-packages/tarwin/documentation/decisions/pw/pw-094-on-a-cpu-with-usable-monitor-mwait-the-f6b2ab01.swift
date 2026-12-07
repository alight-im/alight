import DocKit

/// DocKit conversion of `PW-094` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-094 — On a CPU with usable MONITOR/MWAIT the x64 port is X64IdlePort; its architectural wait…", path: "tarwin/decisions/pw/pw-094-on-a-cpu-with-usable-monitor-mwait-the-f6b2ab01")
enum DecisionPW094OnACpuWithUsableMonitorF6B2AB01 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        On a CPU with usable MONITOR/MWAIT the x64 port is `X64IdlePort`; its architectural wait is MWAIT C1, and a wake word that changed since the idle loop read it ends the pass (`woken`). A CPU without it gets `X64HaltIdlePort` (PW-095). Neither admits a `_CST` state entered by reading a processor-control I/O port unless the board allows port reads (PW-096).
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        MWAIT ends on a store to the wake word and can hold the interrupt pending, so where it exists a wake costs no interrupt and the idle loop sees its conditions before any handler runs. Most virtual CPUs and processors whose firmware turned the instructions off do not have it and still have to idle.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1878, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
