import DocKit

/// DocKit conversion of `DV-004` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-004 — Represent the device diagnostics of Tarwin §35 inside tarwin-device as typed numeric…", path: "tarwin/decisions/dv/dv-004-represent-the-device-diagnostics-of-tarwin-35-inside-f932ba62")
enum DecisionDV004RepresentTheDeviceDiagnosticsOfTarwinF932BA62 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Represent the device diagnostics of Tarwin §35 inside `tarwin-device` as typed numeric events (`D0001` coverage refusal, `D0002` driver restart, `D0003` DMA fault) carrying the IOMMU group, slot epoch and failure cause; the trace composition owns their binary/log encoding. A DMA fault is a distinct driver-restart cause and is diagnosed once when the coordinator fences the old epoch, not after a replacement begins.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The specification assigns meanings and codes but not the kernel-internal event representation or the exact cause boundary. Typed numeric events avoid allocation and a device-to-trace dependency in the restart path; reporting at fencing time preserves the failing epoch and prevents a retried or duplicate restart request from emitting multiple diagnostics for one failure.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1070, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
