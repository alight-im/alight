import DocKit

/// DocKit conversion of `IM-030` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IM-030 — A staged boot (tarwin-image-stage --device-tree, used by boot-check.sh on aarch64 and…", path: "tarwin/decisions/im/im-030-a-staged-boot-tarwin-image-stage-device-tree-37606dc9")
enum DecisionIM030AStagedBootTarwinImageStage37606DC9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A staged boot (`tarwin-image-stage --device-tree`, used by `boot-check.sh` on aarch64 and rv64) hands the kernel the emulator's own device tree, taken with QEMU's `dumpdtb`, as a boot-information page range; the tool keeps the tree's stated size, not the file's.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The scheduler stage reads the counter rate and interrupt controller from firmware's description (§6.4); a staged boot has no firmware to supply it, and a tree written by hand would describe a machine that may not be the one running.
        """#)

        DocText("Rejected alternatives").docHeading(1).tocID("rejected-alternatives-1")

        DocMarkdown(#"""
        A fixed tree in the tool (rejected: constants standing in for the machine).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2273, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
