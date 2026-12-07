import DocKit

/// DocKit conversion of `TS-080` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-080 — Scheduler scans that inherently inspect every runnable candidate enumerate the…", path: "tarwin/decisions/ts/ts-080-scheduler-scans-that-inherently-inspect-every-runnable-2dbf1ec3")
enum DecisionTS080SchedulerScansThatInherentlyInspectEvery2DBF1EC3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Scheduler scans that inherently inspect every runnable candidate enumerate the per-class runnable heaps; scans that inherently inspect every resident thread use the occupancy mask, and fixed-slot allocation finds the first zero occupancy bit directly. Migration candidate order is still computed with the same dispatcher comparator, because heap array order beyond each root is not dispatcher order.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 12.7 and 12.8 put competitor-event, thermal-renewal and idle-pull scans on timer and balancing paths, but do not specify their indexes. Scanning the fixed 64-slot array made cost depend on empty or non-runnable resident storage even when no competitor existed. Heap enumeration preserves the exact candidate set while scaling with runnable occupancy; it is not a substitute for dispatcher ordering because only heap roots are ordered.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1441, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
