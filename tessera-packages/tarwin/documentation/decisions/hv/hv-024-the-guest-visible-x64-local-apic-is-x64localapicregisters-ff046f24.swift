import DocKit

/// DocKit conversion of `HV-024` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HV-024 — The guest-visible x64 local APIC is X64LocalApicRegisters…", path: "tarwin/decisions/hv/hv-024-the-guest-visible-x64-local-apic-is-x64localapicregisters-ff046f24")
enum DecisionHV024TheGuestVisibleX64LocalApicFF046F24 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The guest-visible x64 local APIC is `X64LocalApicRegisters` (`tarwin-hv/Sources/TarwinHV/X64ApicRegisters.swift`), one per vCPU, routed by `X64ApicBus`. It presents xAPIC mode (the register page at 0xFEE0_0000, 32-bit accesses) and x2APIC mode (MSRs 0x800 to 0x8FF), selected through IA32_APIC_BASE by the architectural transitions only; the page does not relocate and the identifier is the machine's in both modes (a write to the xAPIC identifier register is ignored; a CPU whose identifier is 255 or more is addressable only in x2APIC mode). It presents seven local-vector entries, no extended features, no system-management interrupts (an SMI message is dropped) and no I/O APIC. A vCPU outside the boot set, and any vCPU that takes INIT, waits for startup: it accepts no NMI and runs nothing until a startup message, which starts it in real mode at `vector << 12`; a startup message to a running vCPU is ignored and the INIT level de-assert sends nothing. Lowest-priority delivery picks the addressed, software-enabled APIC with the lowest processor priority, the lowest index among equals.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §23.4 puts the local APIC in the kernel, and a guest kernel drives it through exactly these registers: without the command register and INIT/startup handling no x64 guest can use or start a second processor. A fixed page and identifier keep a directed message a lookup instead of a scan of the machine (`directedInterruptCostDoesNotGrowWithTheNumberOfProcessors`); no current operating system moves either. Wait-for-startup inside the controller is what makes secondary-CPU start a kernel matter, as on hardware, rather than a VMM hypercall as PSCI is on arm64.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1574, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
