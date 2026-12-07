import DocKit

/// DocKit conversion of `MM-129` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-129 — File-lease reverse pin ownership is a per-backing-page count of pins held through…", path: "tarwin/decisions/mm/mm-129-file-lease-reverse-pin-ownership-is-a-per-3db88997")
enum DecisionMM129FileLeaseReversePinOwnershipIs3DB88997 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        File-lease reverse pin ownership is a per-backing-page count of pins held through shared-slice aliases, updated in the same serialized pin or unpin as the owning view's count. Lease lifetime checks read that count plus the backing object's own count instead of scanning unrelated objects. This supersedes the boolean scan in MM-094.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Shared slices are flattened to their backing entries, so the backing entry is the authoritative place for reverse ownership. Tarwin's performance rule forbids lease operations whose cost grows with unrelated objects and pages, while pin overflow must still fail closed; a fixed-width counter validated before increment preserves exact lifetime ownership without the scan.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1060, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
