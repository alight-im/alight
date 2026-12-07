import DocKit

/// DocKit conversion of `FZ-014` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "FZ-014 — The boot harness holds a reader of the boot information block to Appendix A.1 on these…", path: "tarwin/decisions/fz/fz-014-the-boot-harness-holds-a-reader-of-the-53034d94")
enum DecisionFZ014TheBootHarnessHoldsAReader53034D94 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The boot harness holds a reader of the boot information block to Appendix A.1 on these points: magic, revision 1, total size 4,096, a nonzero year with month 1 to 12 and week 1 to 5, slot 0 to 2, a nonzero memory map and boot set whose extents do not wrap, and zero in every reserved byte. Where the appendix names a field but not its valid values (both firmware tables absent, security bits 5 to 7, a year over 99, an event log address without a size, the alignment and half of the kernel bases) a reader may refuse or accept, and only a block that passes all of them must be accepted. A handoff must additionally place the block and the boot set inside map regions typed boot information and boot set. For section 6.5 the harness requires that a slot with a counter over 3 or an active slot over 1 leads to recovery, that an unconfirmed slot is booted only with tries left and with the decrement persisted, and that with no confirmation the number of boots never exceeds the tries the two slots hold. Device trees are judged for memory safety and for a faithful walk of an undamaged tree, not for binding conformance.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Appendix A.1 gives the layout and section 6.5 the counters, but neither says what a reader does with out-of-range values; the points chosen are the ones whose violation lets a boot loader's mistake reach the memory manager or boot an abandoned slot.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2416, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
