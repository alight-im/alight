import DocKit

/// DocKit conversion of `HV-025` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HV-025 — The Intel vCPU run path is VMXGuestCpu (tarwin-hv/Sources/TarwinHV/VMXGuestCpu.swift)…", path: "tarwin/decisions/hv/hv-025-the-intel-vcpu-run-path-is-vmxguestcpu-tarwin-8ec20250")
enum DecisionHV025TheIntelVcpuRunPathIs8EC20250 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The Intel vCPU run path is `VMXGuestCpu` (`tarwin-hv/Sources/TarwinHV/VMXGuestCpu.swift`), written against `VMXProcessor`, the boundary to the processor (VMCS access, the entry routine of `tarwin-arch-x64`, guest memory, stage-two fault resolution). It requires EPT with the unrestricted guest, virtual NMIs, the preemption timer, MSR bitmaps and VMCS-switched PAT and EFER, and refuses a processor without them (`VMXGuestControls`); VPID and APICv are not used yet. CR0.PG, CD, NW and NE and every CR4 bit outside the machine's allowed set are host-owned, so the kernel keeps EFER.LMA and the IA-32e entry control itself and a CR4 write the machine does not offer takes #GP. The guest's CPUID is a policy over the host's (`X64GuestCpuid`): the hypervisor leaves of HV-019, x2APIC and the TSC deadline always shown; VMX, SMX, MTRR, machine check, performance monitoring, thermal, speculation-control MSRs, TSC adjust, SGX, MPX, AVX-512 state beyond what XCR0 offers and XSAVES hidden. An MSR outside the handled set takes #GP in both directions. The APIC of HV-024 is answered in the kernel: x2APIC MSRs by exit, the xAPIC page by decoding the faulting instruction, fetched through a walk of the guest's own page tables (`x64GuestTranslate`). The APIC timer counts the host TSC, one bus cycle per 16 ticks, and is delivered by bounding each entry with the preemption timer. HLT with nothing deliverable returns the `wait` exit; a paravirtual kick ends the next halt. A failed VM entry ends the vCPU for good. The KVM-compatible wall-clock MSR 0x4B564D00 is answered beside the system-time MSR.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §23.3 `run` needs one composed path from VM exit to exit record, and §23.4 puts the APIC and timers inside it. The unrestricted guest is what lets a guest start in real mode as on hardware (HV-024 startup) without an instruction emulator in the kernel; every Intel processor since Westmere has it. Hiding a feature whose MSRs are not virtualized is the only correct answer short of virtualizing it, since a guest that sees the bit uses the register. The processor boundary keeps the path testable on any host by replaying exits (`VMXGuestCpuTests.swift`) and identical when it runs on VMX.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1575, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
