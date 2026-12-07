import DocKit

/// DocKit conversion of `UP-020` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-020 — Soft reboot uses one contiguous, page-aligned physical range of usable memory set aside…", path: "tarwin/decisions/up/up-020-soft-reboot-uses-one-contiguous-page-aligned-physical-302367ac")
enum DecisionUP020SoftRebootUsesOneContiguousPage302367AC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Soft reboot uses one contiguous, page-aligned physical range of usable memory set aside for it, laid out in fixed order (`SoftRebootLayout`): one trampoline page; the next kernel's boot information block (4096 bytes) with its memory map directly after it and, on x64, the identity translation tables; the boot set; then the space the next kernel is placed in with its alignment and a slide taken from the new entropy. The next kernel's memory map is the running kernel's map with the block-and-map marked boot information (8), the boot set marked boot set (7) and the next kernel's image marked reserved (1), while the running kernel's own block, map, boot set and image and the trampoline page become usable (0); adjacent usable entries merge. An edit that would leave usable memory, or a map that does not fit the room laid out for it, fails before the jump.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §29.3 step 2 loads the boot set "into reserved memory" and step 3 writes a block "equivalent to `tarboot`'s" but neither says where. One range with a fixed order needs no allocator while the system is stopping, and deriving the map from the running one in a single ordered pass keeps firmware regions exactly as firmware reported them. Handing the old image back means repeated soft reboots do not lose memory.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2106, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
