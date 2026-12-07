import DocKit

/// DocKit conversion of `VM-042` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-042 — An x64 machine's vCPUs other than the first are started by the guest, not by tvmm…", path: "tarwin/decisions/vm/vm-042-an-x64-machine-s-vcpus-other-than-the-3d5685b2")
enum DecisionVM042AnX64MachineSVcpusOther3D5685B2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        An x64 machine's vCPUs other than the first are started by the guest, not by tvmm: `TvmmNativeMachine.makeCpu` marks an x64 boot-set vCPU of index above 0 as awaiting startup (`TvmmNativeCpu.awaitStartup`), so its thread enters `run` at once with no entry state written, and the kernel's local APIC holds it until the guest's INIT and startup messages (HV-024). The machine's ACPI MADT names every such CPU as enabled. The KVM-hosted Linux machine runs each vCPU on its own host thread, which creates it, and admits 1 to 254 vCPUs (each needs an xAPIC identifier); the guest topology is one socket of single-thread cores, independent of the host's CPU count.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §23.4 puts the local APIC, and with it INIT/startup, in the kernel, so the VMM has no exit at which to start a secondary x64 CPU as it does for PSCI on arm64; the only correct VMM behavior is to let the vCPU wait in the kernel. Proven by a four-processor Linux boot (`linuxGuestBootsToUserSpaceUsesItsDevicesAndPowersOff`).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1907, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
