import DocKit

/// DocKit conversion of `EX-194` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-194 — Boot Resource objects are made by KernelResourceSpace (tarwin-syscall/providers): one…", path: "tarwin/decisions/ex/ex-194-boot-resource-objects-are-made-by-kernelresourcespace-6be5cfd9")
enum DecisionEX194BootResourceObjectsAreMadeBy6BE5CFD9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Boot Resource objects are made by `KernelResourceSpace` (`tarwin-syscall/providers`): one fixed pinned header in the slot of each of the ten kinds, registered with the object-layer directory before the boot phase seals it. Creation returns the creator's one kernel reference, which the boot composition installs in `tessera.init` and then drops; `KernelObjectSpace.bind(resources:)` routes final destruction back to the space, which unregisters the singleton. A resource header slot is never reused, even when boot fails to install the object. The space does not write the protected-rights record of section 25.2: the composition records the created object's koid and rights there as its separate protected-data step.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 9.4 makes the kernel the creator of the resources but the object layer has only a registry, not object storage or a destruction route. Fixed slots keep creation constant-cost and allocation-free; reusing one after destruction would make a second object carry authority a first object lost, while a boot that cannot install a resource is already unusable. Protected-memory rights remain the security package's independent hardening boundary, so object creation does not hide that store inside a layer that cannot know its memory port.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 984, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
