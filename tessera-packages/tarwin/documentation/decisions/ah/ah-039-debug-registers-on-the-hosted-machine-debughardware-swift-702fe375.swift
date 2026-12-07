import DocKit

/// DocKit conversion of `AH-039` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-039 — Debug registers on the hosted machine (DebugHardware.swift).", path: "tarwin/decisions/ah/ah-039-debug-registers-on-the-hosted-machine-debughardware-swift-702fe375")
enum DecisionAH039DebugRegistersOnTheHostedMachine702FE375 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Debug registers on the hosted machine (`DebugHardware.swift`). Each CPU has six instruction breakpoints and four data watchpoints plus single-step, each scoped to user code, kernel code or both; a watchpoint covers 1, 2, 4 or 8 bytes at an address aligned to its size and stops reads, writes or both. A CPU comes online with nothing set, and the registers are one value the kernel saves and loads with a thread, a step still owed included. A breakpoint or watchpoint stops before the instruction or access happens and keeps stopping until it is taken off; single-step lets one instruction of its scope run and stops before the next, and stays pending until it is armed again or turned off; a pending step is reported ahead of a breakpoint on the same instruction. A user event is the breakpoint exception of section 18.4, delivered as a debug fault per section 11.4. A kernel event enters the kernel debugger installed with `setDebugHandler`, on the CPU that stopped and with ordinary interrupts masked; stopping the other CPUs is the debugger's, with the machine's existing means. With no debugger installed a kernel event is a kernel fault, the panic any other is.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.5 requires a kernel debugger in debug images and none in release images and section 11.4 lists breakpoints among user faults, without saying what debug hardware a port offers; the registers follow what the three hardware architectures have in common, and reporting before the instruction or access matches the stricter of them so a debugger written against the hosted machine does not rely on the access having happened.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2047, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
