import DocKit

/// Conversion contract and source-line provenance for the Tarwin coverage
/// DocKit ledger.
///
/// This page is conversion metadata rather than implementation evidence. It
/// records how `tessera-packages/tarwin/docs/coverage.md` was unfolded into
/// the surrounding coverage pages so later evidence updates can preserve the
/// same invariants instead of accidentally weakening the ledger.
@DocPage(title: "Tarwin coverage conversion integrity", path: "tarwin/coverage/conversion-integrity")
enum CoverageConversionIntegrity {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Purpose").docHeading(1).tocID("purpose")

        DocText(#"""
        The coverage ledger is release-gating evidence, not ordinary prose. Its conversion therefore has to be auditable: a reader must be able to tell which DocKit page carries each part of `docs/coverage.md`, how markdown structure was represented in the flat DocKit surface and which facts must never be dropped or reclassified during later edits. This page records that conversion contract. It adds no implementation evidence and does not relax the release-blocked status recorded in the ledger itself.
        """#)

        DocText("Transformation contract").docHeading(1).tocID("transformation-contract")

        DocText(#"""
        Requirement table: the source table's columns are `Requirement`, `Available evidence` and `Required before marking implemented`. Each requirement cell becomes a heading in `tarwin/coverage`; the evidence and required-before-implemented cells become adjacent labelled text nodes in the same order. All seventeen rows are present. No row is marked implemented by the conversion.
        """#)

        DocText(#"""
        Sequence supplements: each `Landed evidence supplement` section becomes one page under `tarwin/coverage/sequences-*`. The pages and their contents keep the source's newest-first order. Introductory paragraphs come first, then every bullet in source order. Each bullet is a `.docListItem()` node whose text is the bullet's content exactly, without the markdown `- ` marker: the marker is list syntax rather than content, and the node carries the list structure instead. No bullet is reworded into a claim about the evidence.
        """#)

        DocText(#"""
        Hosted QEMU matrix: the source table's columns are `Hosted QEMU (arm64, x64, rv64)`, `Demonstrated` and `Still unverified`. Each device cell becomes a heading in `tarwin/coverage/evidence-open-gates`; its demonstrated and still-unverified cells become adjacent labelled text nodes. All three rows are present.
        """#)

        DocText(#"""
        Closing evidence sections: `I/O evidence and open gates`, `How to repeat host tests` and `Required composition inputs` are carried in `tarwin/coverage/evidence-open-gates` in source order. Their caveats, equipment boundaries, missing-evidence rules, open gates and repetition commands are preserved as evidence distinctions, not summarised into broader claims.
        """#)

        DocText(#"""
        Markdown lines that were hard-wrapped for the source file are joined with single spaces. Words, punctuation, ordering, caveats and evidence classes are otherwise unchanged. Markdown links intentionally remain in their inline `[label](target)` form and the text nodes stay plain `DocText` rather than `DocMarkdown`: most targets are repository file paths rather than DocKit pages, and declaring them as markdown links before the compile pipeline has a file-link policy would manufacture unresolvable-link diagnostics rather than evidence. Dropping a target or rewriting it into vague prose would lose part of the evidence reference, so the inline form stays exact until that policy exists. Inline code and emphasis markers likewise remain explicit.
        """#)

        DocText(#"""
        Evidence-class index: `tarwin/coverage/evidence-classes` is additive navigation rather than conversion. It quotes the terminal classification sentences of supplement bullets verbatim, each followed by its source supplement range, and groups them by the first open gate the sentence itself names. It carries no evidence of its own, indexes no requirement-table, paragraph or closing-section classification statements and defers to the canonical pages wherever the two could differ. Its sentence count is an audit fact counting one instance per source supplement, including repeated boilerplate, and is maintained in the same request as any supplement change.
        """#)

        DocText("Exactness invariants").docHeading(1).tocID("exactness-invariants")

        DocText(#"""
        At this conversion the tree contains seventeen requirement rows, thirty-five sequence-supplement pages carrying 211 evidence bullets, three hosted-QEMU device rows and the three closing evidence sections named above. Those counts are audit facts rather than caps: when the source adds or removes a row or supplement, the count and page set move with it in the same request. Across every edit, supplement bullets remain in source order inside their own sequence page. The release state remains blocked unless the source ledger itself changes that status. Hosted user-mode, emulator, compile-only, package-test, firmware-interop and physical or reference-ISA evidence classes must never be folded into one another.
        """#)

        DocText(#"""
        A future update to `docs/coverage.md` is incomplete until the corresponding DocKit page changes in the same request. New sequence supplements are inserted at the front of the newest-first map below, receive their own page and keep their evidence bullets exact. A correction inside an existing supplement or requirement updates the existing page rather than being compressed into a newer unrelated supplement.
        """#)

        DocText("Source-line map").docHeading(1).tocID("source-line-map")

        DocText(#"""
        These line ranges are audit coordinates for the source document as converted here. They are not stable deep links: refresh every affected range in the same request that edits `docs/coverage.md`.
        """#)

        DocText(#"""
        `docs/coverage.md` lines 1-23: release status and the seventeen-row requirement table, converted to `tarwin/coverage`.
        """#)

        DocText(#"""
        Lines 25-128: sequences 19105–19160, converted to `tarwin/coverage/sequences-19105-19160` with 10 evidence bullets.
        """#)

        DocText(#"""
        Lines 129-293: sequences 19053–19104, converted to `tarwin/coverage/sequences-19053-19104` with 12 evidence bullets.
        """#)

        DocText(#"""
        Lines 294-380: sequences 19035–19052, converted to `tarwin/coverage/sequences-19035-19052` with 7 evidence bullets.
        """#)

        DocText(#"""
        Lines 381-443: sequences 19022–19034, converted to `tarwin/coverage/sequences-19022-19034` with 4 evidence bullets.
        """#)

        DocText(#"""
        Lines 444-540: sequences 18996–19021, converted to `tarwin/coverage/sequences-18996-19021` with 6 evidence bullets.
        """#)

        DocText(#"""
        Lines 541-675: sequences 18947–18995, converted to `tarwin/coverage/sequences-18947-18995` with 7 evidence bullets.
        """#)

        DocText(#"""
        Lines 676-822: sequences 18863–18946, converted to `tarwin/coverage/sequences-18863-18946` with 9 evidence bullets.
        """#)

        DocText(#"""
        Lines 823-937: sequences 18820–18862, converted to `tarwin/coverage/sequences-18820-18862` with 11 evidence bullets.
        """#)

        DocText(#"""
        Lines 938-1051: sequences 18789–18819, converted to `tarwin/coverage/sequences-18789-18819` with 7 evidence bullets.
        """#)

        DocText(#"""
        Lines 1052-1166: sequences 18716–18788, converted to `tarwin/coverage/sequences-18716-18788` with 10 evidence bullets.
        """#)

        DocText(#"""
        Lines 1167-1271: sequences 18649–18715, converted to `tarwin/coverage/sequences-18649-18715` with 9 evidence bullets.
        """#)

        DocText(#"""
        Lines 1272-1394: sequences 18573–18648, converted to `tarwin/coverage/sequences-18573-18648` with 8 evidence bullets.
        """#)

        DocText(#"""
        Lines 1395-1489: sequences 18540–18572, converted to `tarwin/coverage/sequences-18540-18572` with 7 evidence bullets.
        """#)

        DocText(#"""
        Lines 1490-1589: sequences 18510–18539, converted to `tarwin/coverage/sequences-18510-18539` with 7 evidence bullets.
        """#)

        DocText(#"""
        Lines 1590-1678: sequences 18487–18509, converted to `tarwin/coverage/sequences-18487-18509` with 7 evidence bullets.
        """#)

        DocText(#"""
        Lines 1679-1726: sequences 18472–18486, converted to `tarwin/coverage/sequences-18472-18486` with 4 evidence bullets.
        """#)

        DocText(#"""
        Lines 1727-1812: sequences 18365–18471, converted to `tarwin/coverage/sequences-18365-18471` with 6 evidence bullets.
        """#)

        DocText(#"""
        Lines 1813-1936: sequences 18293–18364, converted to `tarwin/coverage/sequences-18293-18364` with 7 evidence bullets.
        """#)

        DocText(#"""
        Lines 1937-1993: sequences 18265–18292, converted to `tarwin/coverage/sequences-18265-18292` with 4 evidence bullets.
        """#)

        DocText(#"""
        Lines 1994-2096: sequences 18102–18264, converted to `tarwin/coverage/sequences-18102-18264` with 6 evidence bullets.
        """#)

        DocText(#"""
        Lines 2097-2214: sequences 18032–18101, converted to `tarwin/coverage/sequences-18032-18101` with 10 evidence bullets.
        """#)

        DocText(#"""
        Lines 2215-2286: sequences 18015–18031, converted to `tarwin/coverage/sequences-18015-18031` with 6 evidence bullets.
        """#)

        DocText(#"""
        Lines 2287-2335: sequences 17986–18014, converted to `tarwin/coverage/sequences-17986-18014` with 3 evidence bullets.
        """#)

        DocText(#"""
        Lines 2336-2406: sequences 17966–17985, converted to `tarwin/coverage/sequences-17966-17985` with 3 evidence bullets.
        """#)

        DocText(#"""
        Lines 2407-2471: sequences 17943–17965, converted to `tarwin/coverage/sequences-17943-17965` with 3 evidence bullets.
        """#)

        DocText(#"""
        Lines 2472-2532: sequences 17900–17942, converted to `tarwin/coverage/sequences-17900-17942` with 3 evidence bullets.
        """#)

        DocText(#"""
        Lines 2533-2586: sequences 17880–17899, converted to `tarwin/coverage/sequences-17880-17899` with 3 evidence bullets.
        """#)

        DocText(#"""
        Lines 2587-2626: sequences 17865–17879, converted to `tarwin/coverage/sequences-17865-17879` with 3 evidence bullets.
        """#)

        DocText(#"""
        Lines 2627-2676: sequences 17837–17864, converted to `tarwin/coverage/sequences-17837-17864` with 3 evidence bullets.
        """#)

        DocText(#"""
        Lines 2677-2722: sequences 17816–17836, converted to `tarwin/coverage/sequences-17816-17836` with 3 evidence bullets.
        """#)

        DocText(#"""
        Lines 2723-2784: sequences 17697–17815, converted to `tarwin/coverage/sequences-17697-17815` with 5 evidence bullets.
        """#)

        DocText(#"""
        Lines 2785-2835: sequences 17645–17696, converted to `tarwin/coverage/sequences-17645-17696` with 4 evidence bullets.
        """#)

        DocText(#"""
        Lines 2836-2892: sequences 17593–17644, converted to `tarwin/coverage/sequences-17593-17644` with 5 evidence bullets.
        """#)

        DocText(#"""
        Lines 2893-2937: sequences 17543–17592, converted to `tarwin/coverage/sequences-17543-17592` with 4 evidence bullets.
        """#)

        DocText(#"""
        Lines 2938-2986: sequences 17489–17542, converted to `tarwin/coverage/sequences-17489-17542` with 5 evidence bullets.
        """#)

        DocText(#"""
        Lines 2987-3085: I/O evidence and open gates, host-test repetition and required composition inputs, converted to `tarwin/coverage/evidence-open-gates`.
        """#)

        DocText("Conversion audit procedure").docHeading(1).tocID("conversion-audit-procedure")

        DocText(#"""
        A conversion review is mechanical rather than editorial. It must be able to replay these checks without judging whether the evidence itself is strong enough: the ledger already records that classification.
        """#)

        DocText(#"""
        Parse the requirement table and confirm that all seventeen rows are present in source order, each requirement cell is a heading, and the available-evidence and required-before-implemented text beside it is byte-identical after the labels are added.
        """#).docListItem()

        DocText(#"""
        Join hard-wrapped source lines with single spaces, then compare every supplement's introductory paragraph and every bullet in order with its sequence page. The bullet count in the source-line map, the number of markdown bullet markers and the number of list-item nodes in the page must agree.
        """#).docListItem()

        DocText(#"""
        Unfold the three hosted-QEMU rows and compare their demonstrated and still-unverified cells exactly, then compare the closing evidence paragraphs in source order. Repetition commands, equipment boundaries and negative results are evidence text and must not be paraphrased.
        """#).docListItem()

        DocText(#"""
        Check every evidence-class index entry verbatim against the supplement range named after it, count one entry per source-supplement instance including repeated boilerplate, and keep the prose count equal to the number of indexed entries.
        """#).docListItem()

        DocText(#"""
        Confirm that the release state is still the source ledger's state, no requirement has been marked implemented by conversion, and no caveat has been weakened by folding hosted, emulator, compile-only, package-test, firmware-interop, physical-hardware or reference-ISA evidence classes together.
        """#).docListItem()

        DocText("Maintenance rule").docHeading(1).tocID("maintenance-rule")

        DocText(#"""
        The markdown source remains canonical until the DocKit pipeline renders this tree end-to-end and must not be deleted by the conversion lane. When the source moves, update the evidence page, this provenance map and any conversion note that describes the affected structure in the same request. Never resolve a divergence by silently dropping a caveat, weakening an evidence class or marking a requirement implemented outside the source ledger.
        """#)
    }
}
