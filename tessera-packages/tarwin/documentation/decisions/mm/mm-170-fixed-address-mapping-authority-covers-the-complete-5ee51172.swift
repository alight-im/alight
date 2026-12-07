import DocKit

/// DocKit conversion of `MM-170` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-170 — Fixed-address mapping authority covers the complete occupied extent, including…", path: "tarwin/decisions/mm/mm-170-fixed-address-mapping-authority-covers-the-complete-5ee51172")
enum DecisionMM170FixedAddressMappingAuthorityCoversThe5EE51172 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Fixed-address mapping authority covers the complete occupied extent, including requested guard pages: the fixed base, payload and both guards must all lie inside one existing reservation before collision validation or publication.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §13.4.3 restricts fixed-address mapping to ranges the process reserved, while §13.4.2 makes guards part of the mapping rather than accessible object bytes. Treating guards as outside the fixed extent would let an edge reservation exclude unreserved neighboring addresses, so the narrower complete-extent reading is the fail-closed boundary.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1259, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
