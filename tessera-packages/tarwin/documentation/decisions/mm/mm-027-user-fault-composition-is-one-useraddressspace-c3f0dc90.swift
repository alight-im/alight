import DocKit

/// DocKit conversion of `MM-027` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-027 — User fault composition is one UserAddressSpace.resolveFault: the mapping lookup…", path: "tarwin/decisions/mm/mm-027-user-fault-composition-is-one-useraddressspace-c3f0dc90")
enum DecisionMM027UserFaultCompositionIsOneUseraddressspaceC3F0DC90 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        User fault composition is one `UserAddressSpace.resolveFault`: the mapping lookup validates protection and supplies the object handle, the object driver restores backing, and the published permission is exactly the composition result.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §13.5 fault handling must run end-to-end from faulting address to translation publication; splitting the lookup from the object driver would let integrators publish permissions the backing state never validated.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 618, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
