import DocKit

/// DocKit conversion of `VM-028` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-028 — tvmm's aarch64 machine firmware is composed as one coherent DTSpec tree rather than by…", path: "tarwin/decisions/vm/vm-028-tvmm-s-aarch64-machine-firmware-is-composed-as-07e8a8cc")
enum DecisionVM028TvmmSAarch64MachineFirmwareIs07E8A8CC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        tvmm's aarch64 machine firmware is composed as one coherent DTSpec tree rather than by concatenating independent fragments. The composer admits one contiguous page-aligned RAM aperture, explicit disjoint ECAM/PCI-memory/GIC/ITS windows and a rectangular aarch64 CPU topology; the redistributor extent is exactly one architectural 128 KiB frame per possible vCPU and the ITS is mandatory because Tarwin's aarch64 interrupt controller is vGICv3-with-ITS. The tree publishes memory, every possible CPU with PSCI enable-method and MPIDR affinity bits without control bits, the vGIC/ITS, PSCI, the PCI host bridge with explicit architectural SPI base and identity MSI map, the architected-timer PPIs, optional boot arguments, and a root interrupt-parent reference to the vGIC. Boot CPU zero's DTSpec physical ID is zero because rectangular index zero is always affinity zero.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 24.2 requires Linux and other guests to boot on one virtio/PCI machine whose timers and interrupt controller are in the kernel, but does not assign where the machine's firmware pieces become one platform description. Composing them together is the root fix for mismatched phandles, overlapping apertures or CPU/affinity encodings that individual nodes cannot detect. Publishing every possible vCPU makes hot-plug capacity stable in an immutable device tree while leaving presence and power state to PSCI; omitting MPIDR control bits follows the architectural affinity-mask contract used by PSCI. Requiring disjoint explicit windows prevents firmware from turning machine composition mistakes into aliased RAM or MMIO.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1565, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
