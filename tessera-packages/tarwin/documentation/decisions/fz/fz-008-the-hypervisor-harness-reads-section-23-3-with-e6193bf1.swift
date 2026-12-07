import DocKit

/// DocKit conversion of `FZ-008` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "FZ-008 — The hypervisor harness reads section 23.3 with these rights: map, unmap, assignDevice…", path: "tarwin/decisions/fz/fz-008-the-hypervisor-harness-reads-section-23-3-with-e6193bf1")
enum DecisionFZ008TheHypervisorHarnessReadsSection23E6193BF1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The hypervisor harness reads section 23.3 with these rights: map, unmap, assignDevice, VirtualCpu.create and run need manage; injectInterrupt and requestExit need signal; dirtyLog needs read. It drives the calls through a recording object layer holding one VirtualMachine and one VirtualCpu handle and requires that an operation runs only on the object its handle names, with that right, after the arguments passed, and that caller memory changes only by the exact result of a successful call. For a data abort it compares the fault page only within the guest's address space.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 23.3 lists the calls without their rights; the harness needs a fixed reading to tell a refusal from a defect, and the object-identity check holds whatever the handle encoding is.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2353, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
