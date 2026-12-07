import DocKit

/// DocKit conversion of `FZ-016` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "FZ-016 — The Intel run-path harness (vmx-guest) judges VMXGuestCpu with a processor model of its…", path: "tarwin/decisions/fz/fz-016-the-intel-run-path-harness-vmx-guest-judges-aca69a91")
enum DecisionFZ016TheIntelRunPathHarnessVmxACA69A91 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The Intel run-path harness (`vmx-guest`) judges `VMXGuestCpu` with a processor model of its own rather than with the package's reading of VMX. At every entry the model applies the checks a processor makes on guest state the kernel is responsible for (Intel SDM volume 3, "Checks on the guest state area" and "VM-entry controls for event injection"): CR0 and CR4 against the fixed and allowed bits, EFER against the entry controls and paging, the task register's type, RIP outside 64-bit code, the interruptibility state against RFLAGS, and an injected event against what the guest can take (an external interrupt needs RFLAGS.IF and no STI or MOV SS blocking, an NMI needs no NMI blocking, an exception carries an error code exactly when the vector has one and CR0.PE is set). Between entries the guest changes only what a guest can change without leaving (flags, the interrupt shadow, the end of an NMI handler, its code segment, CR0 bits outside the kernel's mask, CR3, its instruction pointer), and a delivery that faults leaves NMI blocking set, as the processor does. A startup message is given only to a CPU that INIT left waiting, the one state `start(vector:)` is defined for. The model refuses a guest record that is not on a four-byte boundary and reports it, because the kernel's in-place access would otherwise end the harness process instead of producing a counterexample. Entries cost a fixed 100 ticks, so a slice is a number of entries and a seed states exactly the steps each run takes.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The package's own tests replay scripted exits and check the answers; nothing checked that what the kernel loads is state a processor accepts, which on hardware is a failed entry and a dead vCPU. An oracle that shared the package's field layout or its idea of the entry rules would agree with its mistakes.
        """#)

        DocText("Evidence references").docHeading(1).tocID("evidence-references-1")

        DocMarkdown(#"""
        `conformance/fuzz/Sources/HypervisorFuzz/VMXGuestModel.swift`, `VMXGuestFuzz.swift`
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2418, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
