import DocKit

/// DocKit conversion of `AH-010` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-010 — A HostedAddressSpace maps user pages onto caller-owned host memory below 2^47 and is…", path: "tarwin/decisions/ah/ah-010-a-hostedaddressspace-maps-user-pages-onto-caller-owned-c5ab0fec")
enum DecisionAH010AHostedaddressspaceMapsUserPagesOntoC5AB0FEC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A `HostedAddressSpace` maps user pages onto caller-owned host memory below 2^47 and is reached only through checked accessors that return failure instead of faulting. Each CPU caches translations tagged by a never-reused space identity, so switching spaces flushes nothing; `unmap` and `protect` return only after every online CPU dropped the affected translations through a waiting remote call. A word store or bulk copy-out writes nothing unless every byte is writable.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 18.3 (invalidation by IPI, address-space identifiers) and the user-copy rule that a bad user address is an error value; all-or-nothing stores are the safe choice where the spec is silent.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2018, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
