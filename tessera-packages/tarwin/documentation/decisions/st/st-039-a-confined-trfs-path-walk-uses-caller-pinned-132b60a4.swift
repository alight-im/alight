import DocKit

/// DocKit conversion of `ST-039` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-039 — A confined TRFS path walk uses caller-pinned exact scratch: eight-byte object slots for…", path: "tarwin/decisions/st/st-039-a-confined-trfs-path-walk-uses-caller-pinned-132b60a4")
enum DecisionST039AConfinedTrfsPathWalkUses132B60A4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A confined TRFS path walk uses caller-pinned exact scratch: eight-byte object slots for the root plus at most 2,047 interior directory components, one 4 KiB current-path buffer and one 4 KiB symlink-target buffer, 24,576 bytes in total. Terminal directories return without occupying a parent slot. The resolver copies the public path once, copies each authenticated symlink target out of volume metadata scratch before further record reads, validates the target grammar itself and expands target-plus-remainder in place with direction-aware overlapping-copy order so expansion cannot corrupt the unconsumed suffix.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TRFS requires confined symlink resolution and fixed scratch walking but does not represent the parent stack or target expansion. The 2,047-interior-component bound is exact for the format's 4,096-byte path limit rather than an arbitrary depth cap. Separate pinned target storage is necessary because every directory or inode authentication reuses the volume metadata page; concatenating through a growable array violates the kernel no-implicit-allocation rule, while recursion or kernel-stack storage cannot safely hold this worst case.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1546, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
