import DocKit

/// DocKit conversion of `BO-044` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-044 — Boot-set device-tree overlays live in the fixed dtoverlays/ namespace.", path: "tarwin/decisions/bo/bo-044-boot-set-device-tree-overlays-live-in-the-543c389a")
enum DecisionBO044BootSetDeviceTreeOverlaysLive543C389A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Boot-set device-tree overlays live in the fixed `dtoverlays/` namespace. Every valid archive path below that namespace is an uncompressed, nonempty overlay member; their application order is the archive's bytewise-sorted path order, and at most sixteen are admitted by tarboot's bounded inventory. The namespace is disjoint from policy-named boot-device drivers, so one member can never be both an executable driver and data that rewrites platform description. Unknown members outside that namespace remain inert signed payload and are not inventory.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §6.3 requires platform device-tree overlays when present but does not name their archive spelling, ordering or bound. A fixed namespace lets the signer express order without adding unauthenticated policy input, while sorted archive order is deterministic because TIRA paths are already strictly sorted. The sixteen-position bound keeps the no-allocation inventory fixed-size; excess overlays fail the whole boot set rather than silently dropping platform description that could change hardware discovery.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 295, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
