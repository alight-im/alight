import DocKit

/// DocKit conversion of `VM-061` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-061 — Section 24.2 gives every guest \"a virtual TPM\" and section 6.4 has the boot loader…", path: "tarwin/decisions/vm/vm-061-section-24-2-gives-every-guest-a-virtual-78a2f800")
enum DecisionVM061Section242GivesEveryGuest78A2F800 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Section 24.2 gives every guest "a virtual TPM" and section 6.4 has the boot loader measure the boot set into PCR 8 and the boot configuration into PCR 9; neither says where a machine's TPM is, who measures a direct boot, or what a snapshot holds of it. On the KVM-hosted x64 machine (`tvmm/Sources/TVMMLinux/HostMachine.swift`) every machine has one TPM 2.0 (`VirtualTPM` behind `VirtualTPMFIFO`, composed by `tvmm/Sources/TVMM/TpmWindow.swift`): its TIS window is the five 4 KiB localities at 0xFED4_0000, of which locality 0 is the TPM and the others read as absent; the ACPI tables name it with a `TPM2` table (start method 6, no control area, no event log) and a `MSFT0101` device whose `_CRS` is the window, with no interrupt (drivers poll); its random numbers are the host's, and it has no NV indexes. tvmm is the boot loader of a direct boot, so before the first vCPU runs it starts the TPM (Startup CLEAR) and extends, for a Tessera guest, SHA-256 of the whole boot set into PCR 8 and SHA-256 of the set's stored `boot.json` member into PCR 9 (nothing into PCR 9 when the set has none), exactly tarboot's two measurements; for a Linux guest SHA-256 of the kernel image and then of the initial RAM disk (when there is one) into PCR 8, and of the command line into PCR 9. A measurement the TPM refuses fails the machine's start. The TPM's stopped state (PCRs, saved PCRs, NV contents and attributes, startup and self-test state, and the transport's half-sent command or half-read response) is device 32 of a snapshot's device set, after the 32 PCI slots; a machine restored from a snapshot measures nothing. `VirtualTPMFIFO` now ends a response and a command in reception on every ready request and answers the interrupt and interface-capability registers.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The window address, the `TPM2` table and `MSFT0101` are what every PC firmware gives a TPM 2.0 with the TIS interface, so an unmodified guest driver (Linux `tpm_tis`) finds it with no tvmm-specific code. Section 6.6 makes the monitor of a direct boot stand where tarboot stands, so the PCR 8 and 9 values of a Tessera guest are the ones tarboot would have produced on hardware and an attestation verifier needs one policy. Linux has no boot set; what it loads and how it is configured map onto the same two PCRs. Snapshots that lack the TPM's record are refused rather than restored with reset PCRs, which would let a restored guest extend a different history. The ready-request change is required by drivers that hold the locality over many commands; the old model accepted a second command only after the locality was released. Not provided: a TCG event log, an endorsement or attestation key (the model has no asymmetric commands), persistence of TPM state across machine runs other than by snapshot, and a TPM on the VMX-monitor gate's machines beyond what `HostMachine` composes there.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1926, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
