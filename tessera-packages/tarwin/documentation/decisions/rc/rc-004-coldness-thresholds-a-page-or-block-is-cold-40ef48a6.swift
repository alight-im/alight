import DocKit

/// DocKit conversion of `RC-004` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "RC-004 — Coldness thresholds: a page or block is cold (a compression candidate) at age 15 or…", path: "tarwin/decisions/rc/rc-004-coldness-thresholds-a-page-or-block-is-cold-40ef48a6")
enum DecisionRC004ColdnessThresholdsAPageOrBlock40EF48A6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Coldness thresholds: a page or block is cold (a compression candidate) at age 15 or below — no access evidence for about four halving epochs — and coldest (zstd recompression and swap candidacy) at age 3 or below, about six epochs (`machineColdnessThresholds`). Frozen processes are first in line for reclamation (section 11.1), so a frozen mark admits a resident page to compression one epoch-class earlier, at double the cold threshold, while a just-accessed hot page is never compressed; frozenness never accelerates recompression or swap, because a compressed page is already out of RAM's way and churning it repays nothing.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 13.6 says cold pages are compressed and long-unused ones recompressed without quantifying either. Ages are bytes halved per epoch from 255, so 15 is about four epochs of silence and 3 about six; four at the fastest cadence is still tens of seconds, and both thresholds sit far below the byte's saturation so a never-touched page reaches them while an occasionally touched one never does.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2942, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
