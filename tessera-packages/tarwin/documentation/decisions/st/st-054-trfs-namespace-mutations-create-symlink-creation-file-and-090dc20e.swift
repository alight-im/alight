import DocKit

/// DocKit conversion of `ST-054` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-054 — TRFS namespace mutations (create, symlink creation, file and directory move, unlink)…", path: "tarwin/decisions/st/st-054-trfs-namespace-mutations-create-symlink-creation-file-and-090dc20e")
enum DecisionST054TrfsNamespaceMutationsCreateSymlinkCreation090DC20E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        TRFS namespace mutations (create, symlink creation, file and directory move, unlink) take names and link targets as borrowed bytes in `TrfsVolume` and `TrfsNamespace`; the `[UInt8]` forms forward to them. The bytes are borrowed for the call and must be disjoint from the volume scratch page.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §8.2 forbids implicit kernel allocation, and the array-only signatures could not be called without building an array. Lookup and resolution already had borrowed-byte forms; the mutations now match them. `trfs/tests/CpuAesGuest/Volume.swift` calls them with `-no-allocations` on all three targets and runs them on aarch64 and rv64.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1661, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
