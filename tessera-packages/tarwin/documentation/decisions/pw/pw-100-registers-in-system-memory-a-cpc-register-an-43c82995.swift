import DocKit

/// DocKit conversion of `PW-100` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-100 — Registers in system memory (a _CPC register, an SCMI fast-channel level word) are…", path: "tarwin/decisions/pw/pw-100-registers-in-system-memory-a-cpc-register-an-43c82995")
enum DecisionPW100RegistersInSystemMemoryACpc43C82995 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Registers in system memory (a `_CPC` register, an SCMI fast-channel level word) are written by `MappedPerformancePort` with one access of the register's stated width, or of the smallest power-of-two width that covers the field; a field narrower than its unit is read, merged and written, and a register that is unaligned or not covered by its access size is not mapped. Collaborative performance levels come from the two points firmware states (lowest and nominal performance and frequency, or nominal alone taken proportionally), and a frequency between two levels takes the lower one; a frequency below the lowest or above the highest level has no control point.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Firmware and device registers act on the access, so a wider or narrower access than stated can touch a neighbour or be ignored. The aarch64 targets have no performance register of their own: firmware describes one in memory, so the port is plain Swift in the core package and needs no architecture code. Rounding down keeps a requested frequency a ceiling: the CPU never runs faster than the point the scheduler chose for a thermal cap, and inventing levels outside firmware's range would request something the hardware does not have.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1884, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
