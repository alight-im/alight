import DocKit

/// DocKit conversion of `DV-015` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-015 — DeviceSlot.interrupts uses the same user UInt64 array encoding as mmioRanges: capacity…", path: "tarwin/decisions/dv/dv-015-deviceslot-interrupts-uses-the-same-user-uint64-array-c1319658")
enum DecisionDV015DeviceslotInterruptsUsesTheSameUserC1319658 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `DeviceSlot.interrupts` uses the same user `UInt64` array encoding as `mmioRanges`: capacity zero with output zero is the count query, `first` is the trusted enumeration total and `second` the number of handles written. Interrupt handles carry only Manage and Signal, are neither duplicable nor transferable, and the inventory count is re-checked against live enumeration on every call. `DeviceSlot.allocateVectors(slot, count, output, capacity)` allocates exactly `count` MSI/MSI-X vectors (1...2048, the architectural MSI-X maximum), requiring capacity at least `count`; success reports the allocated count in `first` and handles written in `second`. Platform allocation must be atomic for publication, routed toward the driver process's CPUs and interrupt-remapped before return, and is released without publication if validation, handle installation or the user copy fails.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §19.2 names wired-interrupt handles and vector allocation, while §18.2 requires per-slot routing and mandatory interrupt remapping, but neither the private wire encoding, object rights, batching rollback nor malformed-platform-answer handling is fixed. Explicit totals and exact-count atomic publication prevent partial vector ownership; exact-epoch registry validation keeps stale slots and replacement handles from arming old vectors.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1123, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
