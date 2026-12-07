import DocKit

/// DocKit conversion of `AC-014` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AC-014 — The hypervisor bare-metal CPU-bound comparator is the same nonvirtualized Linux…", path: "tarwin/decisions/ac/ac-014-the-hypervisor-bare-metal-cpu-bound-comparator-is-d54fc429")
enum DecisionAC014TheHypervisorBareMetalCpuBoundD54FC429 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The hypervisor `bare-metal` CPU-bound comparator is the same nonvirtualized Linux workload running directly on the reference machine and therefore carries the inventory's Linux build identifier. Only rows whose system is `tarwin` carry the Tarwin build identifier; Linux, io_uring, ext4, btrfs, KVM and bare-metal comparator rows all carry the Linux build identifier.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 23.8 compares guest CPU-bound performance with bare metal but does not specify the bare-metal software environment. Using the same Linux workload inside the guest and directly on metal isolates virtualization overhead rather than confusing the gate with a different userland or kernel ABI; binding its rows to the immutable Linux build keeps that comparison auditable.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 493, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
