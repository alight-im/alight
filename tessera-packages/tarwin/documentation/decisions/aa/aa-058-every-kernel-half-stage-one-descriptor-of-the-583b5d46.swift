import DocKit

/// DocKit conversion of `AA-058` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-058 — Every kernel-half stage-one descriptor of the EL2&0 regime is encoded in…", path: "tarwin/decisions/aa/aa-058-every-kernel-half-stage-one-descriptor-of-the-583b5d46")
enum DecisionAA058EveryKernelHalfStageOneDescriptor583B5D46 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Every kernel-half stage-one descriptor of the EL2&0 regime is encoded in `tarwin-arch-aarch64` (`StageOne.swift`): `armKernelPage` and `armKernelBlock32MiB` for the three kernel classes `ArmKernelLeafAccess` (`.code` read-execute and guarded, `.readOnly`, `.data` read-write), `armKernelDevicePage` for a page of device registers (Device-nGnRnE, never executable, read-only or read-write), `armTableDescriptor` and `armTableDescriptorTarget` for a next-level table. Each takes the permission layout, so the guarded layout's permission-indirection index comes from the same place. `ArmKernelTranslation`, `ArmTransitionTranslation` and the linked kernel's `ArchTables` (`tessera/build/tarwin-kernel/Sources/TarwinKernel/ArchAarch64.swift`) build their leaves from these instead of each spelling the bits; `ArmKernelTranslation.insertDevice(virtual:physical:write:)` adds the writable device page the read-only form lacked. A frame the encoding cannot hold returns zero, and frame zero is a frame.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 13.14 and 18: the architecture package is the one place the architecture's formats are stated. Before this the composition hand-encoded the kernel page, block and table descriptors, the package repeated the kernel text leaf in two types, and no encoder existed for a writable device page, which mapping an interrupt controller's registers (section 18.1) needs. The encodings are unchanged: the tests read the architecture's fields back from each descriptor, the existing table tests hold, and the linked kernel still reaches its memory stage.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2383, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
