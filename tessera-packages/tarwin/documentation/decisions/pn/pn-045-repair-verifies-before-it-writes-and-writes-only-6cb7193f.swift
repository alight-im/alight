import DocKit

/// DocKit conversion of `PN-045` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-045 — Repair verifies before it writes, and writes only protected slot state.", path: "tarwin/decisions/pn/pn-045-repair-verifies-before-it-writes-and-writes-only-6cb7193f")
enum DecisionPN045RepairVerifiesBeforeItWritesAnd6CB7193F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Repair verifies before it writes, and writes only protected slot state. The slot's boot set is read back from the slot and authenticated by the device's boot-set verifier; a boot set that is absent or does not verify is refused as an invalid signature, one below the anti-rollback floor as below it, one that verifies but names the other slot as a damaged slot. Then the whole system image is read under the root the boot set signs: every directory entry, every page of every file and every link target. A slot that fails, or whose scrub ran out of work memory, is refused as damaged and has to be reinstalled.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §30.3 "repair"; §6.5 makes the boot set the signed statement of what a slot holds. A measured mount checks the root only; a slot that then fails on first read of a damaged file would spend its tries and return to recovery, so repair reads everything first. Not knowing (work memory exhausted) is not grounds to boot a slot.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2809, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
