import DocKit

/// DocKit conversion of `AA-047` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-047 — ArmGICRedistributorMMIO.assignPrivateToGroup1 and…", path: "tarwin/decisions/aa/aa-047-armgicredistributormmio-assignprivatetogroup1-and-920fde37")
enum DecisionAA047ArmgicredistributormmioAssignprivatetogroup1And920FDE37 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `ArmGICRedistributorMMIO.assignPrivateToGroup1` and `ArmGICDistributorMMIO.assignSPIToGroup1` set an interrupt's IGROUPR bit and clear its IGRPMODR bit, and report the group bit read back. They are read-modify-write of registers shared by 32 interrupts, so the caller serializes them: the owning CPU for its redistributor, the distributor's programming lock for SPIs.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 18.1 names GICv3 but not interrupt groups. Tarwin takes device and timer interrupts as non-secure Group 1 (AA-037); interrupts reset to Group 0, which arrives as FIQ and is never returned by ICC_IAR1, so without this step no wired interrupt reaches the dispatcher.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2372, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
