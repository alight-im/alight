import DocKit

/// DocKit conversion of `BO-061` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-061 — A boot set is packed by tarboot-set <archive> <member path>=<file>...", path: "tarwin/decisions/bo/bo-061-a-boot-set-is-packed-by-tarboot-set-03675487")
enum DecisionBO061ABootSetIsPackedBy03675487 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A boot set is packed by `tarboot-set <archive> <member path>=<file>...` (`TarbootSet.packBootSetArchive`): members sorted bytewise by path, bodies stored uncompressed, each with its BLAKE3-256, in exactly the archive form `scanBootArchive` reads; the packer refuses what the reader would (empty members, duplicate or non-canonical paths) and reads its own output back before returning it. `tarboot/soc/qemu/boot.sh` uses it to boot a complete section 6.3 set: it links and signs a kernel-profile test image (`soc/qemu/kernel`, which reports the section 6.6 entry state, the block, its placement and the held CPUs on the console and is not Tarwin) and stand-in early images, signs the set under a disposable QEMU-only identity, and requires the kernel's own verdict from two boots at different placements.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 6.3 lists the members but no tool in the tree produced an archive holding all of them, so the production payload had never run past the inventory on a machine. The stage-0 fixtures build two-member sets for another consumer; the packer here is tied to tarboot's reader by test. The early images are stand-ins because their real producers belong to other packages; tarboot only inspects and measures them.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1748, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
