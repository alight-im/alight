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
        DocMarkdown("Purpose").docHeading(1).tocID("purpose")

        DocMarkdown(#"""
        The coverage ledger is release-gating evidence, not ordinary prose. Its conversion therefore has to be auditable: a reader must be able to tell which DocKit page carries each part of `docs/coverage.md`, how markdown structure was represented in the flat DocKit surface and which facts must never be dropped or reclassified during later edits. This page records that conversion contract. It adds no implementation evidence and does not relax the release-blocked status recorded in the ledger itself.
        """#)

        DocMarkdown("Transformation contract").docHeading(1).tocID("transformation-contract")

        DocMarkdown(#"""
        Requirement table: the source table's columns are `Requirement`, `Available evidence` and `Required before marking implemented`. Each requirement cell becomes a heading in `tarwin/coverage`; the evidence and required-before-implemented cells become adjacent labelled text nodes in the same order. The three nodes of each row carry `tarwin.coverage.table=requirements`, the source row ordinal in `tarwin.coverage.row` and their column identity in `tarwin.coverage.column` (`requirement`, `available-evidence` or `required-before-implemented`), so the flattened matrix remains machine-reconstructable rather than merely visual prose. Every flattened cell also carries `tarwin.coverage.source-lines` naming its single source-table line, and the release-status paragraph carries `tarwin.coverage.item=release-status` with `tarwin.coverage.source-lines=3`. All seventeen rows are present. No row is marked implemented by the conversion.
        """#)

        DocMarkdown(#"""
        Sequence supplements: each `Landed evidence supplement` section becomes one page under `tarwin/coverage/sequences-*`. The pages and their contents keep the source's newest-first order. Introductory paragraphs come first, then every bullet in source order. Each bullet is a `.docListItem()` node whose text is the bullet's content exactly, without the markdown `- ` marker: the marker is list syntax rather than content, and the node carries the list structure instead. No bullet is reworded into a claim about the evidence. Every heading, introduction and bullet node carries `tarwin.coverage.sequence` in hyphenated path form (`19105-19160`, for example), `tarwin.coverage.item` (`heading`, `introduction` or `evidence-bullet-N`) and `tarwin.coverage.source-lines` with the exact hard-wrapped source span.
        """#)

        DocMarkdown(#"""
        Hosted QEMU matrix: the source table's columns are `Hosted QEMU (arm64, x64, rv64)`, `Demonstrated` and `Still unverified`. Each device cell becomes a heading in `tarwin/coverage/evidence-open-gates`; its demonstrated and still-unverified cells become adjacent labelled text nodes. Their nodes carry `tarwin.coverage.table=hosted-qemu`, the source row ordinal and the column identities `device`, `demonstrated` and `still-unverified` under the same namespaced attribute scheme, plus `tarwin.coverage.source-lines` naming the single source-table line. The unfolded matrix heading carries `tarwin.coverage.section=hosted-qemu-matrix`, `tarwin.coverage.item=table-heading` and `tarwin.coverage.source-lines=3047` because it is the structural form of the source table header. All three rows are present.
        """#)

        DocMarkdown(#"""
        Closing evidence sections: `I/O evidence and open gates`, `How to repeat host tests` and `Required composition inputs` are carried in `tarwin/coverage/evidence-open-gates` in source order. Their caveats, equipment boundaries, missing-evidence rules, open gates and repetition commands are preserved as evidence distinctions, not summarised into broader claims. Their headings and paragraphs carry `tarwin.coverage.section`, `tarwin.coverage.item` and `tarwin.coverage.source-lines`, so each direct source node can be checked against the granular key below without relying on visual order alone.
        """#)

        DocMarkdown(#"""
        Markdown lines that were hard-wrapped for the source file are joined with single spaces. Words, punctuation, ordering, caveats and evidence classes are otherwise unchanged. Markdown links intentionally remain in their inline `[label](target)` form, and converted content uses `DocMarkdown` so inline links, code and emphasis keep their source semantics instead of being demoted to plain prose. Most targets are repository file paths rather than DocKit pages; DocKit's file-link policy treats those bare inline-markdown targets as repository evidence references rather than unresolved symbol links. Relative target spellings remain source text and resolve against the source document's directory, `tessera-packages/tarwin/docs`, not against the DocKit page path. Every source-attributed node containing an inline link also carries `tarwin.coverage.link-base` with that directory as its value, so the resolution base is machine-readable rather than implicit page knowledge. Dropping a target, rewriting it into vague prose, resolving it against the wrong base or flattening inline code and emphasis away would lose part of the evidence reference, so the markdown source text stays exact.
        """#)

        DocMarkdown(#"""
        Evidence-class index: `tarwin/coverage/evidence-classes` is additive navigation rather than conversion. It quotes the terminal classification sentences of supplement bullets verbatim, each followed by its source supplement range as a visible documentation-link navigation marker and carrying `tarwin.coverage.evidence-sequence`, `tarwin.coverage.evidence-bullet` and `tarwin.coverage.evidence-bullet-lines` for the exact source bullet. They are grouped under a stable acceptance-boundary navigation lattice whose headings are navigation labels rather than reclassifications; the verbatim sentence governs the gates it names. The index carries no evidence of its own, indexes no requirement-table, paragraph or closing-section classification statements and defers to the canonical pages wherever the two could differ. Its sentence count is an audit fact counting one instance per source supplement, including repeated boilerplate, and is maintained in the same request as any supplement change.
        """#)

        DocMarkdown("Exactness invariants").docHeading(1).tocID("exactness-invariants")

        DocMarkdown(#"""
        At this conversion the tree contains seventeen requirement rows, thirty-five sequence-supplement pages carrying 211 evidence bullets, three hosted-QEMU device rows and the three closing evidence sections named above. Those counts are audit facts rather than caps: when the source adds or removes a row or supplement, the count and page set move with it in the same request. Across every edit, supplement bullets remain in source order inside their own sequence page. The release state remains blocked unless the source ledger itself changes that status. Hosted user-mode, emulator, compile-only, package-test, firmware-interop and physical or reference-ISA evidence classes must never be folded into one another.
        """#)

        DocMarkdown(#"""
        A future update to `docs/coverage.md` is incomplete until the corresponding DocKit page changes in the same request. New sequence supplements are inserted at the front of the newest-first map below, receive their own page and keep their evidence bullets exact. A correction inside an existing supplement or requirement updates the existing page rather than being compressed into a newer unrelated supplement.
        """#)

        DocMarkdown("Source-line map").docHeading(1).tocID("source-line-map")

        DocMarkdown(#"""
        These line ranges are audit coordinates for the source document as converted here. They are not stable deep links: refresh every affected range in the same request that edits `docs/coverage.md`.
        """#)

        DocMarkdown(#"""
        `docs/coverage.md` lines 1-23: release status and the seventeen-row requirement table, converted to `tarwin/coverage`.
        """#)

        DocMarkdown(#"""
        Lines 25-128: sequences 19105–19160, converted to `tarwin/coverage/sequences-19105-19160` with 10 evidence bullets.
        """#)

        DocMarkdown(#"""
        Lines 129-293: sequences 19053–19104, converted to `tarwin/coverage/sequences-19053-19104` with 12 evidence bullets.
        """#)

        DocMarkdown(#"""
        Lines 294-380: sequences 19035–19052, converted to `tarwin/coverage/sequences-19035-19052` with 7 evidence bullets.
        """#)

        DocMarkdown(#"""
        Lines 381-443: sequences 19022–19034, converted to `tarwin/coverage/sequences-19022-19034` with 4 evidence bullets.
        """#)

        DocMarkdown(#"""
        Lines 444-540: sequences 18996–19021, converted to `tarwin/coverage/sequences-18996-19021` with 6 evidence bullets.
        """#)

        DocMarkdown(#"""
        Lines 541-675: sequences 18947–18995, converted to `tarwin/coverage/sequences-18947-18995` with 7 evidence bullets.
        """#)

        DocMarkdown(#"""
        Lines 676-822: sequences 18863–18946, converted to `tarwin/coverage/sequences-18863-18946` with 9 evidence bullets.
        """#)

        DocMarkdown(#"""
        Lines 823-937: sequences 18820–18862, converted to `tarwin/coverage/sequences-18820-18862` with 11 evidence bullets.
        """#)

        DocMarkdown(#"""
        Lines 938-1051: sequences 18789–18819, converted to `tarwin/coverage/sequences-18789-18819` with 7 evidence bullets.
        """#)

        DocMarkdown(#"""
        Lines 1052-1166: sequences 18716–18788, converted to `tarwin/coverage/sequences-18716-18788` with 10 evidence bullets.
        """#)

        DocMarkdown(#"""
        Lines 1167-1271: sequences 18649–18715, converted to `tarwin/coverage/sequences-18649-18715` with 9 evidence bullets.
        """#)

        DocMarkdown(#"""
        Lines 1272-1394: sequences 18573–18648, converted to `tarwin/coverage/sequences-18573-18648` with 8 evidence bullets.
        """#)

        DocMarkdown(#"""
        Lines 1395-1489: sequences 18540–18572, converted to `tarwin/coverage/sequences-18540-18572` with 7 evidence bullets.
        """#)

        DocMarkdown(#"""
        Lines 1490-1589: sequences 18510–18539, converted to `tarwin/coverage/sequences-18510-18539` with 7 evidence bullets.
        """#)

        DocMarkdown(#"""
        Lines 1590-1678: sequences 18487–18509, converted to `tarwin/coverage/sequences-18487-18509` with 7 evidence bullets.
        """#)

        DocMarkdown(#"""
        Lines 1679-1726: sequences 18472–18486, converted to `tarwin/coverage/sequences-18472-18486` with 4 evidence bullets.
        """#)

        DocMarkdown(#"""
        Lines 1727-1812: sequences 18365–18471, converted to `tarwin/coverage/sequences-18365-18471` with 6 evidence bullets.
        """#)

        DocMarkdown(#"""
        Lines 1813-1936: sequences 18293–18364, converted to `tarwin/coverage/sequences-18293-18364` with 7 evidence bullets.
        """#)

        DocMarkdown(#"""
        Lines 1937-1993: sequences 18265–18292, converted to `tarwin/coverage/sequences-18265-18292` with 4 evidence bullets.
        """#)

        DocMarkdown(#"""
        Lines 1994-2096: sequences 18102–18264, converted to `tarwin/coverage/sequences-18102-18264` with 6 evidence bullets.
        """#)

        DocMarkdown(#"""
        Lines 2097-2214: sequences 18032–18101, converted to `tarwin/coverage/sequences-18032-18101` with 10 evidence bullets.
        """#)

        DocMarkdown(#"""
        Lines 2215-2286: sequences 18015–18031, converted to `tarwin/coverage/sequences-18015-18031` with 6 evidence bullets.
        """#)

        DocMarkdown(#"""
        Lines 2287-2335: sequences 17986–18014, converted to `tarwin/coverage/sequences-17986-18014` with 3 evidence bullets.
        """#)

        DocMarkdown(#"""
        Lines 2336-2406: sequences 17966–17985, converted to `tarwin/coverage/sequences-17966-17985` with 3 evidence bullets.
        """#)

        DocMarkdown(#"""
        Lines 2407-2471: sequences 17943–17965, converted to `tarwin/coverage/sequences-17943-17965` with 3 evidence bullets.
        """#)

        DocMarkdown(#"""
        Lines 2472-2532: sequences 17900–17942, converted to `tarwin/coverage/sequences-17900-17942` with 3 evidence bullets.
        """#)

        DocMarkdown(#"""
        Lines 2533-2586: sequences 17880–17899, converted to `tarwin/coverage/sequences-17880-17899` with 3 evidence bullets.
        """#)

        DocMarkdown(#"""
        Lines 2587-2626: sequences 17865–17879, converted to `tarwin/coverage/sequences-17865-17879` with 3 evidence bullets.
        """#)

        DocMarkdown(#"""
        Lines 2627-2676: sequences 17837–17864, converted to `tarwin/coverage/sequences-17837-17864` with 3 evidence bullets.
        """#)

        DocMarkdown(#"""
        Lines 2677-2722: sequences 17816–17836, converted to `tarwin/coverage/sequences-17816-17836` with 3 evidence bullets.
        """#)

        DocMarkdown(#"""
        Lines 2723-2784: sequences 17697–17815, converted to `tarwin/coverage/sequences-17697-17815` with 5 evidence bullets.
        """#)

        DocMarkdown(#"""
        Lines 2785-2835: sequences 17645–17696, converted to `tarwin/coverage/sequences-17645-17696` with 4 evidence bullets.
        """#)

        DocMarkdown(#"""
        Lines 2836-2892: sequences 17593–17644, converted to `tarwin/coverage/sequences-17593-17644` with 5 evidence bullets.
        """#)

        DocMarkdown(#"""
        Lines 2893-2937: sequences 17543–17592, converted to `tarwin/coverage/sequences-17543-17592` with 4 evidence bullets.
        """#)

        DocMarkdown(#"""
        Lines 2938-2986: sequences 17489–17542, converted to `tarwin/coverage/sequences-17489-17542` with 5 evidence bullets.
        """#)

        DocMarkdown(#"""
        Lines 2987-3085: I/O evidence and open gates, host-test repetition and required composition inputs, converted to `tarwin/coverage/evidence-open-gates`.
        """#)

        DocMarkdown("Granular source-line key").docHeading(1).tocID("granular-source-line-key")

        DocMarkdown(#"""
        The coordinates below are the mechanical key for replaying the conversion without rediscovering structure. They name the exact hard-wrapped source lines for every requirement row, supplement introduction, supplement bullet, hosted-QEMU row and closing paragraph. They are audit coordinates rather than evidence text: refresh every affected coordinate in the same request that edits the markdown source.
        """#)

        DocMarkdown("Requirement-row coordinates").docHeading(2).tocID("requirement-row-coordinates")

        DocMarkdown(#"""
        Line 7: requirement row 1, `§§1–4 scope, goals and trust boundaries`.
        """#).docListItem()

        DocMarkdown(#"""
        Line 8: requirement row 2, `§§5–8,13–14,17–18,29–30 / platform`.
        """#).docListItem()

        DocMarkdown(#"""
        Line 9: requirement row 3, `§§7,9–12,15–16,25,31 / execution`.
        """#).docListItem()

        DocMarkdown(#"""
        Line 10: requirement row 4, `§§19–22 / devices and storage`.
        """#).docListItem()

        DocMarkdown(#"""
        Line 11: requirement row 5, `§23 hypervisor`.
        """#).docListItem()

        DocMarkdown(#"""
        Line 12: requirement row 6, `§24 reference VMM`.
        """#).docListItem()

        DocMarkdown(#"""
        Line 13: requirement row 7, `§24.5 Android`.
        """#).docListItem()

        DocMarkdown(#"""
        Line 14: requirement row 8, `§26 / power and thermal`.
        """#).docListItem()

        DocMarkdown(#"""
        Line 15: requirement row 9, `§27 probes`.
        """#).docListItem()

        DocMarkdown(#"""
        Line 16: requirement row 10, `§28 diagnostics`.
        """#).docListItem()

        DocMarkdown(#"""
        Line 17: requirement row 11, `§32 limits`.
        """#).docListItem()

        DocMarkdown(#"""
        Line 18: requirement row 12, `§29 updates and soft reboot`.
        """#).docListItem()

        DocMarkdown(#"""
        Line 19: requirement row 13, `§33 versioning`.
        """#).docListItem()

        DocMarkdown(#"""
        Line 20: requirement row 14, `§34 suites and budgets`.
        """#).docListItem()

        DocMarkdown(#"""
        Line 21: requirement row 15, `§35 diagnostics`.
        """#).docListItem()

        DocMarkdown(#"""
        Line 22: requirement row 16, `§36 packaging / milestones`.
        """#).docListItem()

        DocMarkdown(#"""
        Line 23: requirement row 17, `§38 App. B`.
        """#).docListItem()

        DocMarkdown("Sequence-supplement coordinates").docHeading(2).tocID("sequence-supplement-coordinates")

        DocMarkdown(#"""
        Sequences 19105–19160: heading line 25; introductory paragraph lines 27-32; list items 1=34-44, 2=45-51, 3=52-63, 4=64-70, 5=71-80, 6=81-92, 7=93-104, 8=105-113, 9=114-120, 10=121-127.
        """#).docListItem()

        DocMarkdown(#"""
        Sequences 19053–19104: heading line 129; introductory paragraph lines 131-137; list items 1=139-147, 2=148-162, 3=163-174, 4=175-186, 5=187-207, 6=208-219, 7=220-234, 8=235-244, 9=245-253, 10=254-268, 11=269-286, 12=287-292.
        """#).docListItem()

        DocMarkdown(#"""
        Sequences 19035–19052: heading line 294; introductory paragraph lines 296-302; list items 1=304-310, 2=311-320, 3=321-332, 4=333-340, 5=341-354, 6=355-370, 7=371-379.
        """#).docListItem()

        DocMarkdown(#"""
        Sequences 19022–19034: heading line 381; introductory paragraph lines 383-389; list items 1=391-408, 2=409-421, 3=422-433, 4=434-442.
        """#).docListItem()

        DocMarkdown(#"""
        Sequences 18996–19021: heading line 444; introductory paragraph lines 446-452; list items 1=454-467, 2=468-484, 3=485-494, 4=495-504, 5=505-515, 6=516-539.
        """#).docListItem()

        DocMarkdown(#"""
        Sequences 18947–18995: heading line 541; introductory paragraph lines 543-548; list items 1=550-572, 2=573-595, 3=596-607, 4=608-615, 5=616-629, 6=630-658, 7=659-674.
        """#).docListItem()

        DocMarkdown(#"""
        Sequences 18863–18946: heading line 676; introductory paragraph lines 678-684; list items 1=686-705, 2=706-715, 3=716-738, 4=739-748, 5=749-759, 6=760-787, 7=788-795, 8=796-812, 9=813-821.
        """#).docListItem()

        DocMarkdown(#"""
        Sequences 18820–18862: heading line 823; introductory paragraph lines 825-832; list items 1=834-847, 2=848-856, 3=857-866, 4=867-873, 5=874-879, 6=880-888, 7=889-902, 8=903-914, 9=915-921, 10=922-929, 11=930-936.
        """#).docListItem()

        DocMarkdown(#"""
        Sequences 18789–18819: heading line 938; introductory paragraph lines 940-944; list items 1=946-962, 2=963-977, 3=978-989, 4=990-1008, 5=1009-1014, 6=1015-1023, 7=1024-1050.
        """#).docListItem()

        DocMarkdown(#"""
        Sequences 18716–18788: heading line 1052; introductory paragraph lines 1054-1058; list items 1=1060-1075, 2=1076-1089, 3=1090-1097, 4=1098-1107, 5=1108-1115, 6=1116-1123, 7=1124-1138, 8=1139-1143, 9=1144-1157, 10=1158-1165.
        """#).docListItem()

        DocMarkdown(#"""
        Sequences 18649–18715: heading line 1167; introductory paragraph lines 1169-1173; list items 1=1175-1188, 2=1189-1200, 3=1201-1214, 4=1215-1222, 5=1223-1238, 6=1239-1245, 7=1246-1252, 8=1253-1257, 9=1258-1270.
        """#).docListItem()

        DocMarkdown(#"""
        Sequences 18573–18648: heading line 1272; introductory paragraph lines 1274-1278; list items 1=1280-1295, 2=1296-1310, 3=1311-1332, 4=1333-1339, 5=1340-1354, 6=1355-1367, 7=1368-1382, 8=1383-1393.
        """#).docListItem()

        DocMarkdown(#"""
        Sequences 18540–18572: heading line 1395; introductory paragraph lines 1397-1401; list items 1=1403-1414, 2=1415-1424, 3=1425-1444, 4=1445-1453, 5=1454-1465, 6=1466-1481, 7=1482-1488.
        """#).docListItem()

        DocMarkdown(#"""
        Sequences 18510–18539: heading line 1490; introductory paragraph lines 1492-1496; list items 1=1498-1516, 2=1517-1535, 3=1536-1544, 4=1545-1560, 5=1561-1572, 6=1573-1579, 7=1580-1588.
        """#).docListItem()

        DocMarkdown(#"""
        Sequences 18487–18509: heading line 1590; introductory paragraph lines 1592-1595; list items 1=1597-1615, 2=1616-1621, 3=1622-1635, 4=1636-1642, 5=1643-1659, 6=1660-1667, 7=1668-1677.
        """#).docListItem()

        DocMarkdown(#"""
        Sequences 18472–18486: heading line 1679; introductory paragraph lines 1681-1684; list items 1=1686-1696, 2=1697-1702, 3=1703-1719, 4=1720-1725.
        """#).docListItem()

        DocMarkdown(#"""
        Sequences 18365–18471: heading line 1727; introductory paragraph lines 1729-1732; list items 1=1734-1755, 2=1756-1764, 3=1765-1773, 4=1774-1785, 5=1786-1800, 6=1801-1811.
        """#).docListItem()

        DocMarkdown(#"""
        Sequences 18293–18364: heading line 1813; introductory paragraph lines 1815-1818; list items 1=1820-1841, 2=1842-1858, 3=1859-1874, 4=1875-1897, 5=1898-1907, 6=1908-1919, 7=1920-1935.
        """#).docListItem()

        DocMarkdown(#"""
        Sequences 18265–18292: heading line 1937; introductory paragraph lines 1939-1941; list items 1=1943-1960, 2=1961-1969, 3=1970-1982, 4=1983-1992.
        """#).docListItem()

        DocMarkdown(#"""
        Sequences 18102–18264: heading line 1994; introductory paragraph lines 1996-1998; list items 1=2000-2018, 2=2019-2038, 3=2039-2053, 4=2054-2065, 5=2066-2079, 6=2080-2095.
        """#).docListItem()

        DocMarkdown(#"""
        Sequences 18032–18101: heading line 2097; introductory paragraph lines 2099-2101; list items 1=2103-2126, 2=2128-2132, 3=2134-2138, 4=2140-2153, 5=2155-2162, 6=2164-2168, 7=2170-2179, 8=2181-2195, 9=2197-2201, 10=2203-2213.
        """#).docListItem()

        DocMarkdown(#"""
        Sequences 18015–18031: heading line 2215; introductory paragraph lines 2217-2219; list items 1=2221-2228, 2=2230-2238, 3=2240-2252, 4=2254-2264, 5=2266-2274, 6=2276-2285.
        """#).docListItem()

        DocMarkdown(#"""
        Sequences 17986–18014: heading line 2287; introductory paragraph lines 2289-2291; list items 1=2293-2308, 2=2310-2326, 3=2328-2334.
        """#).docListItem()

        DocMarkdown(#"""
        Sequences 17966–17985: heading line 2336; introductory paragraph lines 2338-2340; list items 1=2342-2364, 2=2366-2380, 3=2382-2405.
        """#).docListItem()

        DocMarkdown(#"""
        Sequences 17943–17965: heading line 2407; introductory paragraph lines 2409-2411; list items 1=2413-2431, 2=2432-2451, 3=2452-2470.
        """#).docListItem()

        DocMarkdown(#"""
        Sequences 17900–17942: heading line 2472; introductory paragraph lines 2474-2476; list items 1=2478-2499, 2=2500-2515, 3=2516-2531.
        """#).docListItem()

        DocMarkdown(#"""
        Sequences 17880–17899: heading line 2533; introductory paragraph lines 2535-2537; list items 1=2539-2555, 2=2556-2575, 3=2576-2585.
        """#).docListItem()

        DocMarkdown(#"""
        Sequences 17865–17879: heading line 2587; introductory paragraph lines 2589-2591; list items 1=2593-2600, 2=2601-2613, 3=2614-2625.
        """#).docListItem()

        DocMarkdown(#"""
        Sequences 17837–17864: heading line 2627; introductory paragraph lines 2629-2631; list items 1=2633-2648, 2=2649-2664, 3=2665-2675.
        """#).docListItem()

        DocMarkdown(#"""
        Sequences 17816–17836: heading line 2677; introductory paragraph lines 2679-2681; list items 1=2683-2696, 2=2697-2711, 3=2712-2721.
        """#).docListItem()

        DocMarkdown(#"""
        Sequences 17697–17815: heading line 2723; introductory paragraph lines 2725-2727; list items 1=2729-2742, 2=2743-2755, 3=2756-2764, 4=2765-2772, 5=2773-2783.
        """#).docListItem()

        DocMarkdown(#"""
        Sequences 17645–17696: heading line 2785; introductory paragraph lines 2787-2789; list items 1=2791-2805, 2=2806-2815, 3=2816-2830, 4=2831-2834.
        """#).docListItem()

        DocMarkdown(#"""
        Sequences 17593–17644: heading line 2836; introductory paragraph lines 2838-2840; list items 1=2842-2853, 2=2854-2864, 3=2865-2874, 4=2875-2880, 5=2881-2891.
        """#).docListItem()

        DocMarkdown(#"""
        Sequences 17543–17592: heading line 2893; introductory paragraph lines 2895-2897; list items 1=2899-2907, 2=2908-2917, 3=2918-2925, 4=2926-2936.
        """#).docListItem()

        DocMarkdown(#"""
        Sequences 17489–17542: heading line 2938; introductory paragraph lines 2940-2942; list items 1=2944-2951, 2=2952-2963, 3=2964-2971, 4=2972-2978, 5=2979-2985.
        """#).docListItem()

        DocMarkdown("Hosted-QEMU and closing-evidence coordinates").docHeading(2).tocID("hosted-qemu-closing-evidence-coordinates")

        DocMarkdown(#"""
        Line 2987: closing section heading `I/O evidence and open gates`.
        """#).docListItem()

        DocMarkdown(#"""
        Lines 2989-2992: `I/O evidence and open gates` paragraph 1.
        """#).docListItem()

        DocMarkdown(#"""
        Lines 2994-3016: `I/O evidence and open gates` paragraph 2.
        """#).docListItem()

        DocMarkdown(#"""
        Lines 3018-3028: `I/O evidence and open gates` paragraph 3.
        """#).docListItem()

        DocMarkdown(#"""
        Lines 3030-3045: `I/O evidence and open gates` paragraph 4.
        """#).docListItem()

        DocMarkdown(#"""
        Line 3049: hosted-QEMU row `virtio-net`.
        """#).docListItem()

        DocMarkdown(#"""
        Line 3050: hosted-QEMU row `virtio-gpu`.
        """#).docListItem()

        DocMarkdown(#"""
        Line 3051: hosted-QEMU row `virtio-input`.
        """#).docListItem()

        DocMarkdown(#"""
        Line 3053: closing section heading `How to repeat host tests`.
        """#).docListItem()

        DocMarkdown(#"""
        Lines 3055-3068: `How to repeat host tests` paragraph 1.
        """#).docListItem()

        DocMarkdown(#"""
        Lines 3070-3073: `How to repeat host tests` paragraph 2.
        """#).docListItem()

        DocMarkdown(#"""
        Line 3075: `How to repeat host tests` paragraph 3.
        """#).docListItem()

        DocMarkdown(#"""
        Line 3077: `How to repeat host tests` paragraph 4.
        """#).docListItem()

        DocMarkdown(#"""
        Line 3079: `How to repeat host tests` paragraph 5.
        """#).docListItem()

        DocMarkdown(#"""
        Line 3081: closing section heading `Required composition inputs`.
        """#).docListItem()

        DocMarkdown(#"""
        Line 3083: `Required composition inputs` paragraph 1.
        """#).docListItem()

        DocMarkdown(#"""
        Line 3085: `Required composition inputs` paragraph 2.
        """#).docListItem()

        DocMarkdown("Conversion audit procedure").docHeading(1).tocID("conversion-audit-procedure")

        DocMarkdown(#"""
        A conversion review is mechanical rather than editorial. It must be able to replay these checks without judging whether the evidence itself is strong enough: the ledger already records that classification.
        """#)

        DocMarkdown(#"""
        Parse the requirement table and confirm that all seventeen rows are present in source order, each requirement cell is a heading, the available-evidence and required-before-implemented text beside it is byte-identical after the labels are added, and every flattened cell carries the correct table, row, column and source-line attributes.
        """#).docListItem()

        DocMarkdown(#"""
        Join hard-wrapped source lines with single spaces, then compare every supplement's introductory paragraph and every bullet in order with its sequence page. The bullet count in the source-line map, the number of markdown bullet markers and the number of list-item nodes in the page must agree. Every heading, introduction and bullet node must also carry the sequence, item ordinal or role, and exact source-line span named by the granular key.
        """#).docListItem()

        DocMarkdown(#"""
        Unfold the three hosted-QEMU rows and compare their demonstrated and still-unverified cells exactly, verify their table, row, column and source-line attributes, then compare the closing evidence paragraphs in source order. Closing headings and paragraphs must carry the section, item and exact source-line span named by the granular key. Repetition commands, equipment boundaries and negative results are evidence text and must not be paraphrased.
        """#).docListItem()

        DocMarkdown(#"""
        Check every evidence-class index entry verbatim against the supplement range named after it, count one entry per source-supplement instance including repeated boilerplate, keep the prose count equal to the number of indexed entries and verify that every additive range link resolves to the sequence-supplement page for the same provenance attributes.
        """#).docListItem()

        DocMarkdown(#"""
        Replay the granular source-line key as well as the section-level map: seventeen requirement rows, thirty-five introductory paragraphs, two hundred eleven supplement bullets, three hosted-QEMU rows and eleven closing paragraphs. Every keyed span must cover the source text used for the node it names, in source order, without a content gap or overlap inside its structure; blank markdown separator lines are not content. The `tarwin.coverage.source-lines` attributes are a machine-readable copy of this key, never a substitute for comparing the evidence text itself.
        """#).docListItem()

        DocMarkdown(#"""
        Audit inline-link semantics as well as prose: count the source's inline-link instances and unique destinations, preserve every target spelling exactly, verify that each source-attributed node containing an inline link carries `tarwin.coverage.link-base` and resolve repository-relative spellings against that attribute's `tessera-packages/tarwin/docs` base rather than the DocKit page path. Audit additive navigation separately: typed page links and evidence-class range links must use the validated `doc:` scheme rather than bare repository-path spellings, and every one must resolve to its intended coverage page. In the canonical catalog, accept only the compiler's resolved page identity or renderer URL for those links; the unresolved source spelling must remain in the Swift page, not leak through as an unvalidated destination. `tarwin/coverage/source-fidelity-audit` carries the audited source digest, replay dimensions and destination inventory for this check.
        """#).docListItem()

        DocMarkdown(#"""
        Confirm that the release state is still the source ledger's state, no requirement has been marked implemented by conversion, and no caveat has been weakened by folding hosted, emulator, compile-only, package-test, firmware-interop, physical-hardware or reference-ISA evidence classes together.
        """#).docListItem()

        DocMarkdown("Maintenance rule").docHeading(1).tocID("maintenance-rule")

        DocMarkdown(#"""
        The strict DocKit pipeline renders this tree end-to-end. The markdown source remains the input ledger for later evidence updates and must not be deleted by the conversion lane while markdown retirement remains a separate tree-wide migration. When the source moves, update the evidence page, this provenance map, the source-fidelity audit and any conversion note that describes the affected structure in the same request. Never resolve a divergence by silently dropping a caveat, weakening an evidence class, rewriting only the DocKit side of a link target or marking a requirement implemented outside the source ledger.
        """#)
    }
}
