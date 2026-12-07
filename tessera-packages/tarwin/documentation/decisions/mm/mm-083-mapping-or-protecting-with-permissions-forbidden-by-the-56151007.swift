import DocKit

/// DocKit conversion of `MM-083` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-083 — Mapping or protecting with permissions forbidden by the mapped object's seal or code…", path: "tarwin/decisions/mm/mm-083-mapping-or-protecting-with-permissions-forbidden-by-the-56151007")
enum DecisionMM083MappingOrProtectingWithPermissionsForbidden56151007 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Mapping or protecting with permissions forbidden by the mapped object's seal or code state returns AccessDenied. `Memory.protect` reports NotFound for uncovered pages and OutOfMemory when a fully covered range cannot be split; failed checks leave protection unchanged. Private mappings check the actual private clone, not its sealed source.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera §6.3 requires the same authority checks for map and protect, and Tarwin §13.4 restricts executable and writable mappings. An object-state denial is not an address collision, missing range or allocation failure; private writes modify a distinct copy rather than the sealed source.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 803, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
