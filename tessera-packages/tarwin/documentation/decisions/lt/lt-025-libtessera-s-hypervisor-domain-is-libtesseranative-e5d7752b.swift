import DocKit

/// DocKit conversion of `LT-025` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-025 — LibTessera's hypervisor domain is LibTesseraNative/Hypervisor.swift: one typed method…", path: "tarwin/decisions/lt/lt-025-libtessera-s-hypervisor-domain-is-libtesseranative-e5d7752b")
enum DecisionLT025LibtesseraSHypervisorDomainIsLibtesseranativeE5D7752B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        LibTessera's hypervisor domain is `LibTesseraNative/Hypervisor.swift`: one typed method per operation of section 23.3 (`virtualMachineCreate`, `virtualMachineMap`, `virtualMachineUnmap`, `virtualMachineDirtyLog`, `virtualMachineInjectInterrupt`, `virtualMachineAssignDevice`, `virtualCpuCreate`, `virtualCpuRun`, `virtualCpuGetRegisters`, `virtualCpuSetRegisters`, `virtualCpuRequestExit`) over the train-private numbers and word layouts of HV-015, with the same `TesseraError` as every other domain. It adds no version of its own: it is part of the library and of its train. Requests the kernel would refuse without looking at an object (no permission, an empty range, an invalid device slot, an empty register buffer) are refused before entering it.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 33 rule 5 makes the hypervisor API a LibTessera domain that follows LibTessera's versioning; until now a monitor reached the calls by number. The domain offers exactly what the calls do: nothing for guest exceptions, a dirty ring or register sets the kernel has no call for (spec audit, open question 22).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2197, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
