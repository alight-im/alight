import DocKit

/// DocKit conversion of `HV-019` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HV-019 — The paravirtual interface reuses the formats existing guests already speak instead of…", path: "tarwin/decisions/hv/hv-019-the-paravirtual-interface-reuses-the-formats-existing-31a4899e")
enum DecisionHV019TheParavirtualInterfaceReusesTheFormats31A4899E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The paravirtual interface reuses the formats existing guests already speak instead of inventing one. x64: Tarwin's own CPUID signature (`TarwinTarwin`) at leaf 0x4000_0000 with the KVM-compatible feature leaves stacked at 0x4000_0100, the pvclock time record and 64-byte steal-time record registered through MSRs 0x4b564d01 and 0x4b564d03, and hypercalls 5 (kick) and 11 (yield). aarch64: SMCCC 1.1 with Arm DEN0057A PV_TIME_FEATURES/PV_TIME_ST for stolen time, the architectural virtual counter as the clock, a vendor UID call for detection, and Tarwin kick/yield at 0xC600_0010/0xC600_0011 in the vendor hypervisor range. rv64: the SBI STA extension for stolen time, `vstimecmp` and the time CSR as the clock, and Tarwin kick/yield as functions 0 and 1 of firmware-specific extension 0x0A54_5752. These calls and MSR writes are completed in the kernel; every other hypercall is still reported to the VMM. A kick sets a per-vCPU wake token consumed by the next halt, so a kick racing a halt is never lost. Stolen time counts only time a vCPU was runnable and not running, never guest idle time.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 23.4 and 23.7 name the paravirtual clock, steal time and spin and yield hints but define no guest ABI. Milestone W8 runs Linux guests, which already implement these formats, and Tarwin as a guest then needs one reader for Tarwin and foreign hosts alike
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1569, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
