import DocKit

/// DocKit conversion of `BO-101` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-101 — Boot-handoff ownership coverage is an extent-covering proof, not a single-descriptor…", path: "tarwin/decisions/bo/bo-101-boot-handoff-ownership-coverage-is-an-extent-covering-ad75c880")
enum DecisionBO101BootHandoffOwnershipCoverageIsAnAD75C880 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Boot-handoff ownership coverage is an extent-covering proof, not a single-descriptor containment proof: the boot set, the boot-information block and memory-map byte extent, and the event log may each be covered piecewise by adjacent memory-map entries of their required kinds, just as BO-096 already allowed for the kernel reservation. Coverage is counted bytewise and saturates at the extent being proved, so a conforming map need not merge adjacent descriptors while overlapping or doubly counted memory remains impossible under the map ordering rules. The independently owned extents named by the block are pairwise disjoint across the whole set: block, map, boot set, kernel reservation, framebuffer aperture, event log, each nonzero firmware-table structural prefix of BO-099, and the whole panic-record map extent when offset 208 names one.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Appendix A.1 defines memory-map entry types but never permits the kernel to require one descriptor per object; a cross-train boot loader may split or merge adjacent ownership evidence for its own memory-layout reasons. Requiring single-descriptor containment would reject conforming handoffs without improving ownership. Conversely, backing ownership alone does not prevent two objects from sharing bytes inside one backing entry, especially a framebuffer in an MMIO hole or a copied event log and firmware table in one reserved range, so exact pairwise disjointness is the structural ownership rule. Tests: `ownershipCoverageMayBeSplitAtMemoryMapBoundaries` and `firmwareTablesEventLogAndFramebufferCannotOverlapEachOther` in `TarwinBootOptsTests`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3071, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
