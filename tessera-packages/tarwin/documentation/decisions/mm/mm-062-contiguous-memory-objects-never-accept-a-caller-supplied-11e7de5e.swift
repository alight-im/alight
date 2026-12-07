import DocKit

/// DocKit conversion of `MM-062` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-062 — Contiguous memory objects never accept a caller-supplied physical base.", path: "tarwin/decisions/mm/mm-062-contiguous-memory-objects-never-accept-a-caller-supplied-11e7de5e")
enum DecisionMM062ContiguousMemoryObjectsNeverAcceptA11E7DE5E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Contiguous memory objects never accept a caller-supplied physical base. Creation allocates one free run from the boot-frozen contiguous-reserve bitmap and records that run's first frame multiplied by the page size as the object physical base; in the memory-object physical model bitmap indexes are physical frame numbers. The syscall provider therefore creates contiguous objects directly after entitlement validation, and reserve exhaustion is OutOfMemory rather than Unsupported.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera Memory.create has no physical-base input, so requiring one at the mechanism boundary made correct composition impossible and allowed user code to choose device-memory layout. The reserve owns selection because only it can prove both contiguity and freedom; the bitmap already distinguishes reserve frames from ordinary and device memory.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 724, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
