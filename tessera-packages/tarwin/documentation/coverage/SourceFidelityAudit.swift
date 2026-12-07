import DocKit

/// Source-snapshot fidelity audit for the Tarwin coverage conversion.
///
/// This page is conversion metadata rather than implementation evidence. It
/// records the exact source snapshot, replay dimensions, line-coverage
/// reconciliation, per-page shape and relative-link resolution contract used
/// to audit the surrounding coverage pages.
@DocPage(title: "Tarwin coverage source fidelity audit", path: "tarwin/coverage/source-fidelity-audit")
enum CoverageSourceFidelityAudit {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown("Purpose and audit boundary").docHeading(1).tocID("purpose-and-audit-boundary")

        DocMarkdown(#"""
        This audit page makes the coverage conversion checkable as conversion rather than as new implementation evidence. It adds no evidence, changes no requirement status and does not weaken the release-blocked state. Within the DocKit tree the evidence of record resides in `tarwin/coverage`, the thirty-five sequence-supplement pages and `tarwin/coverage/evidence-open-gates`; `tarwin/coverage/conversion-integrity` remains the transformation contract and source-line map. The strict DocKit pipeline renders this tree end-to-end; the markdown source remains the input ledger for later evidence updates pending the separate tree-wide markdown-retirement migration.
        """#)

        DocMarkdown(#"""
        The audited source snapshot is `tessera-packages/tarwin/docs/coverage.md` at 3,085 lines and 292,289 bytes, with SHA-256 `a59d61e4d3ef4512e8d20bb6685c9d0b22e15deb55415b87c7366c8ddbbf767e`. The digest covers the exact markdown bytes, including hard wrapping. It is an audit coordinate rather than a cap: any source edit must either reproduce this digest or update this page, the affected evidence pages and the provenance map in the same request.
        """#)

        DocMarkdown("Replay result at the audited snapshot").docHeading(1).tocID("replay-result")

        DocMarkdown(#"""
        At this conversion revision's audited snapshot the mechanical replay found zero text mismatches and zero source-line-attribute mismatches. The comparison used only the documented structural transformation: markdown hard wrapping inside paragraphs and bullets was joined with single spaces, table cells were flattened beside their requirement or device headings, list markers became list-node structure and column names became the visible labels `Available evidence:`, `Required before marking implemented:`, `Demonstrated:` and `Still unverified:`. No words, punctuation, ordering, caveats, evidence classes or open gates were rewritten.
        """#)

        DocMarkdown(#"""
        The replay dimensions are 357 source-line-attributed nodes: one release-status paragraph, seventeen requirement headings and thirty-four requirement evidence cells, thirty-five supplement headings, thirty-five supplement introductions, two hundred eleven supplement bullets, three closing-section headings, one hosted-QEMU table heading, three hosted-QEMU device headings, six hosted-QEMU evidence cells and eleven closing paragraphs. Eighteen of those source-attributed nodes contain inline markdown links and carry `tarwin.coverage.link-base`. The dimensions agree with the source's seventeen requirement rows, thirty-five sequence supplements, three hosted-QEMU rows and three closing evidence sections.
        """#)

        DocMarkdown(#"""
        Additive navigation and explanatory nodes are not counted as source evidence and deliberately do not carry `tarwin.coverage.source-lines`. That separation is part of the audit: a source-attributed node must replay to the markdown span named by its attribute, while an unattributed node must never be mistaken for a new evidence claim.
        """#)

        DocMarkdown("Line-coverage reconciliation").docHeading(1).tocID("line-coverage-reconciliation")

        DocMarkdown(#"""
        The 3,085-line source reconciles exactly at the audited snapshot: 140 lines are blank separators, four lines are structural rather than source-attributed content and 2,941 unique lines are covered by `tarwin.coverage.source-lines`. The four structural lines are line 1 (the document title, carried by the `@DocPage` title), lines 5 and 6 (the requirement table header and separator, whose first-column identity survives in column attributes and whose two evidence-column names survive as visible cell labels) and line 3048 (the hosted-QEMU table separator). Line 3047 is attributed because its first-column header becomes the matrix heading; its other two column names survive as the `Demonstrated:` and `Still unverified:` labels. No blank line or table separator carries a source-line attribute.
        """#)

        DocMarkdown(#"""
        The twenty table-row lines (seventeen requirement rows and three hosted-QEMU rows) fan out to sixty source-attributed nodes, exactly three column nodes per line. The other 297 source-attributed nodes cover the remaining 2,921 unique lines. Thus 60 + 297 reconstructs the 357-node replay dimension while 20 + 2,921 reconstructs the 2,941 unique content lines. Outside those intentional table-row fan-outs, no two source-attributed nodes overlap a source line and no non-empty non-structural line is unattributed.
        """#)

        DocMarkdown(#"""
        Link attribution reconciles the same way: ten source-attributed nodes in `tarwin/coverage` and eight in `tarwin/coverage/evidence-open-gates` contain inline markdown links, while no source-attributed node in any sequence supplement does. Those eighteen nodes are exactly the nodes carrying `tarwin.coverage.link-base`; there is no missing or extra link-base attribute at the audited snapshot.
        """#)

        DocMarkdown("Per-page replay shape").docHeading(1).tocID("per-page-replay-shape")

        DocMarkdown(#"""
        The inventory below records the shape an independent replay must reproduce page by page. Attributed-node counts include only nodes carrying `tarwin.coverage.source-lines`, not additive navigation or explanatory nodes. Sequence pages have one heading, one introduction and the stated number of evidence bullets; at this snapshot none of their source-attributed nodes contains an inline markdown link. The sequence order remains the source's newest-first order.
        """#)

        DocMarkdown(#"""
        Lines 1-23 / `tarwin/coverage`: 52 attributed nodes, one release-status paragraph plus seventeen requirement rows with three column nodes each; ten link-bearing nodes.
        """#).docListItem()

        DocMarkdown(#"""
        Lines 25-128 / `tarwin/coverage/sequences-19105-19160`: 12 attributed nodes, comprising the heading, introduction and 10 evidence bullets.
        """#).docListItem()

        DocMarkdown(#"""
        Lines 129-293 / `tarwin/coverage/sequences-19053-19104`: 14 attributed nodes, comprising the heading, introduction and 12 evidence bullets.
        """#).docListItem()

        DocMarkdown(#"""
        Lines 294-380 / `tarwin/coverage/sequences-19035-19052`: 9 attributed nodes, comprising the heading, introduction and 7 evidence bullets.
        """#).docListItem()

        DocMarkdown(#"""
        Lines 381-443 / `tarwin/coverage/sequences-19022-19034`: 6 attributed nodes, comprising the heading, introduction and 4 evidence bullets.
        """#).docListItem()

        DocMarkdown(#"""
        Lines 444-540 / `tarwin/coverage/sequences-18996-19021`: 8 attributed nodes, comprising the heading, introduction and 6 evidence bullets.
        """#).docListItem()

        DocMarkdown(#"""
        Lines 541-675 / `tarwin/coverage/sequences-18947-18995`: 9 attributed nodes, comprising the heading, introduction and 7 evidence bullets.
        """#).docListItem()

        DocMarkdown(#"""
        Lines 676-822 / `tarwin/coverage/sequences-18863-18946`: 11 attributed nodes, comprising the heading, introduction and 9 evidence bullets.
        """#).docListItem()

        DocMarkdown(#"""
        Lines 823-937 / `tarwin/coverage/sequences-18820-18862`: 13 attributed nodes, comprising the heading, introduction and 11 evidence bullets.
        """#).docListItem()

        DocMarkdown(#"""
        Lines 938-1051 / `tarwin/coverage/sequences-18789-18819`: 9 attributed nodes, comprising the heading, introduction and 7 evidence bullets.
        """#).docListItem()

        DocMarkdown(#"""
        Lines 1052-1166 / `tarwin/coverage/sequences-18716-18788`: 12 attributed nodes, comprising the heading, introduction and 10 evidence bullets.
        """#).docListItem()

        DocMarkdown(#"""
        Lines 1167-1271 / `tarwin/coverage/sequences-18649-18715`: 11 attributed nodes, comprising the heading, introduction and 9 evidence bullets.
        """#).docListItem()

        DocMarkdown(#"""
        Lines 1272-1394 / `tarwin/coverage/sequences-18573-18648`: 10 attributed nodes, comprising the heading, introduction and 8 evidence bullets.
        """#).docListItem()

        DocMarkdown(#"""
        Lines 1395-1489 / `tarwin/coverage/sequences-18540-18572`: 9 attributed nodes, comprising the heading, introduction and 7 evidence bullets.
        """#).docListItem()

        DocMarkdown(#"""
        Lines 1490-1589 / `tarwin/coverage/sequences-18510-18539`: 9 attributed nodes, comprising the heading, introduction and 7 evidence bullets.
        """#).docListItem()

        DocMarkdown(#"""
        Lines 1590-1678 / `tarwin/coverage/sequences-18487-18509`: 9 attributed nodes, comprising the heading, introduction and 7 evidence bullets.
        """#).docListItem()

        DocMarkdown(#"""
        Lines 1679-1726 / `tarwin/coverage/sequences-18472-18486`: 6 attributed nodes, comprising the heading, introduction and 4 evidence bullets.
        """#).docListItem()

        DocMarkdown(#"""
        Lines 1727-1812 / `tarwin/coverage/sequences-18365-18471`: 8 attributed nodes, comprising the heading, introduction and 6 evidence bullets.
        """#).docListItem()

        DocMarkdown(#"""
        Lines 1813-1936 / `tarwin/coverage/sequences-18293-18364`: 9 attributed nodes, comprising the heading, introduction and 7 evidence bullets.
        """#).docListItem()

        DocMarkdown(#"""
        Lines 1937-1993 / `tarwin/coverage/sequences-18265-18292`: 6 attributed nodes, comprising the heading, introduction and 4 evidence bullets.
        """#).docListItem()

        DocMarkdown(#"""
        Lines 1994-2096 / `tarwin/coverage/sequences-18102-18264`: 8 attributed nodes, comprising the heading, introduction and 6 evidence bullets.
        """#).docListItem()

        DocMarkdown(#"""
        Lines 2097-2214 / `tarwin/coverage/sequences-18032-18101`: 12 attributed nodes, comprising the heading, introduction and 10 evidence bullets.
        """#).docListItem()

        DocMarkdown(#"""
        Lines 2215-2286 / `tarwin/coverage/sequences-18015-18031`: 8 attributed nodes, comprising the heading, introduction and 6 evidence bullets.
        """#).docListItem()

        DocMarkdown(#"""
        Lines 2287-2335 / `tarwin/coverage/sequences-17986-18014`: 5 attributed nodes, comprising the heading, introduction and 3 evidence bullets.
        """#).docListItem()

        DocMarkdown(#"""
        Lines 2336-2406 / `tarwin/coverage/sequences-17966-17985`: 5 attributed nodes, comprising the heading, introduction and 3 evidence bullets.
        """#).docListItem()

        DocMarkdown(#"""
        Lines 2407-2471 / `tarwin/coverage/sequences-17943-17965`: 5 attributed nodes, comprising the heading, introduction and 3 evidence bullets.
        """#).docListItem()

        DocMarkdown(#"""
        Lines 2472-2532 / `tarwin/coverage/sequences-17900-17942`: 5 attributed nodes, comprising the heading, introduction and 3 evidence bullets.
        """#).docListItem()

        DocMarkdown(#"""
        Lines 2533-2586 / `tarwin/coverage/sequences-17880-17899`: 5 attributed nodes, comprising the heading, introduction and 3 evidence bullets.
        """#).docListItem()

        DocMarkdown(#"""
        Lines 2587-2626 / `tarwin/coverage/sequences-17865-17879`: 5 attributed nodes, comprising the heading, introduction and 3 evidence bullets.
        """#).docListItem()

        DocMarkdown(#"""
        Lines 2627-2676 / `tarwin/coverage/sequences-17837-17864`: 5 attributed nodes, comprising the heading, introduction and 3 evidence bullets.
        """#).docListItem()

        DocMarkdown(#"""
        Lines 2677-2722 / `tarwin/coverage/sequences-17816-17836`: 5 attributed nodes, comprising the heading, introduction and 3 evidence bullets.
        """#).docListItem()

        DocMarkdown(#"""
        Lines 2723-2784 / `tarwin/coverage/sequences-17697-17815`: 7 attributed nodes, comprising the heading, introduction and 5 evidence bullets.
        """#).docListItem()

        DocMarkdown(#"""
        Lines 2785-2835 / `tarwin/coverage/sequences-17645-17696`: 6 attributed nodes, comprising the heading, introduction and 4 evidence bullets.
        """#).docListItem()

        DocMarkdown(#"""
        Lines 2836-2892 / `tarwin/coverage/sequences-17593-17644`: 7 attributed nodes, comprising the heading, introduction and 5 evidence bullets.
        """#).docListItem()

        DocMarkdown(#"""
        Lines 2893-2937 / `tarwin/coverage/sequences-17543-17592`: 6 attributed nodes, comprising the heading, introduction and 4 evidence bullets.
        """#).docListItem()

        DocMarkdown(#"""
        Lines 2938-2986 / `tarwin/coverage/sequences-17489-17542`: 7 attributed nodes, comprising the heading, introduction and 5 evidence bullets.
        """#).docListItem()

        DocMarkdown(#"""
        Lines 2987-3085 / `tarwin/coverage/evidence-open-gates`: 24 attributed nodes, comprising three section headings, one hosted-QEMU matrix heading, three device headings, six matrix evidence cells and eleven closing paragraphs; eight link-bearing nodes.
        """#).docListItem()

        DocMarkdown(#"""
        The page shapes sum to the replay dimensions without hidden nodes: 52 + 281 + 24 = 357 source-attributed nodes, where 281 is the total across the thirty-five sequence pages. Link-bearing nodes sum as 10 + 0 + 8 = 18. Those totals close independently against the role census above and the line-coverage reconciliation, so a lost page, duplicated supplement, dropped bullet or misattributed link cannot cancel out invisibly across the tree.
        """#)

        DocMarkdown("Whitespace and inline-markdown exactness").docHeading(1).tocID("whitespace-inline-markdown-exactness")

        DocMarkdown(#"""
        Joining hard-wrapped markdown lines with single spaces is whitespace normalisation inside the same markdown paragraph or list item, not editorial compression. Blank markdown separator lines and table separator rows are structure rather than evidence content. Everything else remains source text: inline code, emphasis, links, section signs, decision identifiers, negative results, missing-equipment statements, commands and open-gate names are preserved in `DocMarkdown` nodes rather than being flattened into plain text.
        """#)

        DocMarkdown(#"""
        A flattened table cell is exact after its generated column label is removed. For example, the source cell text following the first `|` separator in a requirement row is the text after `Available evidence:` in the corresponding DocKit node, byte for byte after markdown whitespace normalisation. The generated label is structure that replaces the lost table column; it is not evidence text added to the ledger.
        """#)

        DocMarkdown("Relative-link resolution contract").docHeading(1).tocID("relative-link-resolution-contract")

        DocMarkdown(#"""
        The coverage pages preserve inline markdown link target spellings exactly because those spellings are part of the source ledger. Their resolution base is nevertheless the source document's directory, `tessera-packages/tarwin/docs`, never the DocKit page path `tarwin/coverage` or a sequence page path. Every source-attributed node containing an inline link carries that directory in `tarwin.coverage.link-base`, so the base is machine-readable rather than implicit page knowledge. Interpreting `decisions.md` relative to the DocKit page would lose the original evidence reference; interpreting it relative to the markdown source preserves it. A renderer or resolver for this tree must apply that source base before turning the reference into a repository or documentation link.
        """#)

        DocMarkdown(#"""
        At the audited snapshot the source contains twenty-seven inline-link instances: twenty-five repository-relative instances across nineteen unique destinations and two external HTTPS Cairn changeset references. All nineteen repository-relative destinations resolve to a repository file or directory when normalised against `tessera-packages/tarwin/docs`. Resolution is a repository-inventory fact, not a local-workspace materialisation fact: fleet workspaces are deliberately partial, so a target such as `../../tessera/roadmap/Tarwin.md` may be absent locally while still resolving in the repository; audit it through repository listing or a targeted fetch rather than treating local absence as a broken source link. The inventory below is part of the conversion audit and must move in the same request as any source link edit or repository target move.
        """#)

        DocMarkdown("Repository-relative link inventory").docHeading(2).tocID("repository-link-inventory")

        DocMarkdown(#"""
        `decisions.md` (2 instances) resolves to `tessera-packages/tarwin/docs/decisions.md`.
        """#).docListItem()

        DocMarkdown(#"""
        `../kcore/PLATFORM.md` (1 instance) resolves to `tessera-packages/tarwin/kcore/PLATFORM.md`.
        """#).docListItem()

        DocMarkdown(#"""
        `../tarwin-device/README.md` (2 instances) resolves to `tessera-packages/tarwin/tarwin-device/README.md`.
        """#).docListItem()

        DocMarkdown(#"""
        `../trfs/TRFS.md` (2 instances) resolves to `tessera-packages/tarwin/trfs/TRFS.md`.
        """#).docListItem()

        DocMarkdown(#"""
        `../tarwin-hv/tests/StageTwoHarness/README.md` (1 instance) resolves to `tessera-packages/tarwin/tarwin-hv/tests/StageTwoHarness/README.md`.
        """#).docListItem()

        DocMarkdown(#"""
        `../tarwin-hv/tests/VMXMachine/README.md` (1 instance) resolves to `tessera-packages/tarwin/tarwin-hv/tests/VMXMachine/README.md`.
        """#).docListItem()

        DocMarkdown(#"""
        `../tarwin-power/README.md` (1 instance) resolves to `tessera-packages/tarwin/tarwin-power/README.md`.
        """#).docListItem()

        DocMarkdown(#"""
        `../conformance/guest/README.md` (1 instance) resolves to `tessera-packages/tarwin/conformance/guest/README.md`.
        """#).docListItem()

        DocMarkdown(#"""
        `../tarwin-update/README.md` (2 instances) resolves to `tessera-packages/tarwin/tarwin-update/README.md`.
        """#).docListItem()

        DocMarkdown(#"""
        `../TARWIN-CHANGES.md` (1 instance) resolves to `tessera-packages/tarwin/TARWIN-CHANGES.md`.
        """#).docListItem()

        DocMarkdown(#"""
        `../conformance/README.md` (1 instance) resolves to `tessera-packages/tarwin/conformance/README.md`.
        """#).docListItem()

        DocMarkdown(#"""
        `../../tessera/roadmap/Tarwin.md` (1 instance) resolves to `tessera-packages/tessera/roadmap/Tarwin.md`.
        """#).docListItem()

        DocMarkdown(#"""
        `../tarboot/tests/FirmwareProbe/README.md` (1 instance) resolves to `tessera-packages/tarwin/tarboot/tests/FirmwareProbe/README.md`.
        """#).docListItem()

        DocMarkdown(#"""
        `../conformance/check-storage-guest.sh` (1 instance) resolves to `tessera-packages/tarwin/conformance/check-storage-guest.sh`.
        """#).docListItem()

        DocMarkdown(#"""
        `../drivers/nvme/README.md` (1 instance) resolves to `tessera-packages/tarwin/drivers/nvme/README.md`.
        """#).docListItem()

        DocMarkdown(#"""
        `../tarwin-gpu/README.md` (1 instance) resolves to `tessera-packages/tarwin/tarwin-gpu/README.md`.
        """#).docListItem()

        DocMarkdown(#"""
        `../drivers/virtio/README.md` (3 instances) resolves to `tessera-packages/tarwin/drivers/virtio/README.md`.
        """#).docListItem()

        DocMarkdown(#"""
        `../tarwin-net/README.md` (1 instance) resolves to `tessera-packages/tarwin/tarwin-net/README.md`.
        """#).docListItem()

        DocMarkdown(#"""
        `../conformance/metal-integration` (1 instance) resolves to the directory `tessera-packages/tarwin/conformance/metal-integration`.
        """#).docListItem()

        DocMarkdown("External link inventory").docHeading(2).tocID("external-link-inventory")

        DocMarkdown(#"""
        `https://cairn.sunday-cloud.com/tessera/changesets/4096` (1 instance) is the fixed, single-CPU, non-restorable Arm debug-run reference. Its scheme and authority make it external rather than repository-relative.
        """#).docListItem()

        DocMarkdown(#"""
        `https://cairn.sunday-cloud.com/tessera/changesets/4160` (1 instance) is the sector-encryption-check reference. Its scheme and authority make it external rather than repository-relative.
        """#).docListItem()

        DocMarkdown(#"""
        No inline target may be repaired only in DocKit. If a target is wrong or moves, the correction belongs in `docs/coverage.md` or in the repository move itself; the conversion then preserves the corrected source spelling and updates this inventory in the same request. Temporary rewrites would make the DocKit page disagree with the canonical ledger and hide the divergence.
        """#)

        DocMarkdown("Evidence-class index audit").docHeading(1).tocID("evidence-class-index-audit")

        DocMarkdown(#"""
        `tarwin/coverage/evidence-classes` is additive navigation, not another evidence ledger. At the audited snapshot it carries 131 verbatim classification-sentence instances from the thirty-five sequence supplements. Each indexed sentence occurs verbatim in the supplement range named after it, and its node carries `tarwin.coverage.evidence-sequence`, `tarwin.coverage.evidence-bullet` and `tarwin.coverage.evidence-bullet-lines` identifying the exact source bullet. The visible range after each quotation is an additive `doc:` link to that supplement page; because the node is unattributed additive navigation, that link is outside the twenty-seven-source-link inventory and never rewrites a source target. The 131 additive links span thirty-three unique supplement pages: sequences 18015–18031 and 17986–18014 have no terminal classification sentence under the extraction rule, so their bullets remain canonical without index entries. Those provenance attributes are deliberately distinct from `tarwin.coverage.source-lines` because the quotation is the bullet's terminal sentence rather than the whole bullet. Repeated boilerplate is counted once per supplement instance rather than deduplicated, because the count audits how many supplement bullets close with that classification.
        """#)

        DocMarkdown(#"""
        The index intentionally does not harvest classification statements from the requirement table, closing paragraphs or non-terminal supplement sentences. Those statements remain canonical in their own source-derived nodes. This boundary prevents an additive index from broadening a caveat or turning a host, emulator, compile-only, package-test or firmware-interop result into physical or reference-ISA acceptance.
        """#)

        DocMarkdown(#"""
        The audited replay dimension for that index is 211 supplement bullets examined and 131 indexed terminal-classification instances. Those 131 instances contain 122 distinct sentences; the repetitions are the intentional per-supplement instances of shared boilerplate. Each indexed quotation was compared byte for byte, after the same hard-wrap joining rule, with the terminal sentence of a bullet in the supplement range named after it, and no quotation appeared without that verbatim terminal occurrence. The provenance triple on each entry resolves to that same terminal occurrence, giving 131 distinct bullet positions. The navigation distribution is ten development evidence-class statements, twenty native-or-reference-ISA boundary statements, twenty-nine physical-hardware boundary statements, twenty-seven booted-kernel, firmware-boot or target boundary statements, two interoperability boundary statements, twenty-six release-or-suite boundary statements and seventeen machine-behaviour or machine-contract boundary statements. The other 80 supplement bullets have no index entry at this snapshot. Their exclusion was audited rather than accidental: their terminal sentences only narrate mechanism, proof, validation or harness execution, use evidence as an input, define implementation responsibility or feature scope, or leave the classification in a non-terminal sentence. For example, sequences 18947–18995 bullet 5 carries its `tarwin-hosted` and reference-ISA caveat before the terminal root-gate execution sentence, sequences 18540–18572 bullet 3 carries its host fake-device scale caveat before the terminal GPT-scanning mechanism sentence and sequences 17966–17985 bullet 1 ends by explaining real linked-kernel fixture construction rather than assigning an evidence class. Likewise, sequences 17900–17942 bullet 2 ends with a proof through real EPT and sv48x4 radix tables and sequences 18032–18101 bullet 4 ends with on-machine timer validation; neither final sentence explicitly assigns an evidence class or contrasts the proof with weaker inspection or model evidence, so neither is indexed. Those caveats, mechanisms and execution surfaces remain canonical in their sequence pages; the additive index does not relocate or broaden them.
        """#)

        DocMarkdown("Open-gate preservation gate").docHeading(1).tocID("open-gate-preservation-gate")

        DocMarkdown(#"""
        The conversion gate is negative as well as positive. It is not enough for every copied sentence to match: a review must also show that no open gate disappeared. In particular, the release remains blocked, no requirement row becomes implemented, hosted macOS user-mode boots remain development evidence, QEMU and emulator rows remain emulator evidence, compile-only results remain compile/profile evidence, physical-hardware and reference-ISA acceptance remain separate, and missing tools or harnesses produce missing evidence rather than passes.
        """#)

        DocMarkdown(#"""
        Future maintenance must replay the full surface whenever `docs/coverage.md` or any converted coverage page changes: source digest, structural counts, exact text, source-line attributes, link-base attributes, relative-link inventory, evidence-class count and open-gate preservation. A correct new supplement may add evidence, but it may not silently retire an older caveat; only an explicit source-ledger correction may do that, and the conversion must carry the correction exactly.
        """#)

        DocMarkdown("DocKit pipeline replay gate").docHeading(1).tocID("dokit-pipeline-replay-gate")

        DocMarkdown(#"""
        The source-text audit above is necessary but not sufficient: the conversion is complete only when DocKit's own extractor sees the same ledger. At the audited snapshot, `dockit build --symbols <empty-symbol-input> --pages tessera-packages/tarwin/documentation/coverage --output <validation-output> --strict` completed with zero warnings. The extracted catalog contained forty pages and no empty page: the requirement ledger, the closing evidence page, the additive evidence-class index, the two conversion-audit pages and all thirty-five sequence-supplement pages. Its navigation closure is explicit rather than implicit: forty-three typed `doc:` links cover all forty page destinations exactly, and the evidence-class index's 131 inline `doc:` range links resolve to the thirty-three sequence pages that have indexed entries.
        """#)

        DocMarkdown(#"""
        Across those forty pages the pipeline extracts 788 nodes, including 94 headings with 94 explicit table-of-contents anchors. Exactly 357 nodes carry `tarwin.coverage.source-lines` and exactly 18 carry `tarwin.coverage.link-base`; both counts match the source replay dimensions rather than merely the input file count. Replaying every one of those 357 catalog nodes against the audited markdown snapshot through the documented table, paragraph and bullet transformations produces zero text mismatches and zero source-line-attribute mismatches.
        """#)

        DocMarkdown(#"""
        This pipeline gate does not add implementation evidence and does not make the generated catalog canonical. It catches a different class of conversion failure from the source audit: a page can be textually plausible in Swift yet disappear from extraction, lose a list level or attribute, or fail strict link processing. Link replay has two deliberate forms: the page sources spell additive navigation with the validated `doc:` scheme, while the canonical catalog stores a typed link's resolved page identity and rewrites an inline `doc:` destination to the renderer URL under the build's base URL. A replay therefore verifies resolution in the catalog without mistaking that canonical rewrite for source-text drift, and it never accepts an unresolved bare path as a substitute. Future coverage edits must rerun both the source replay and this strict extraction replay in the same request.
        """#)

        DocMarkdown("Canonical pages").docHeading(1).tocID("canonical-pages")

        DocLink(title: "`tarwin/coverage` — requirement-by-requirement status and release caveat.", destination: "doc:tarwin/coverage")

        DocLink(title: "`tarwin/coverage/evidence-open-gates` — closing caveats, hosted-QEMU matrix, host-test repetition and composition inputs.", destination: "doc:tarwin/coverage/evidence-open-gates")

        DocLink(title: "`tarwin/coverage/evidence-classes` — additive verbatim evidence-class navigation.", destination: "doc:tarwin/coverage/evidence-classes")

        DocLink(title: "`tarwin/coverage/conversion-integrity` — transformation contract, exactness invariants and source-line provenance.", destination: "doc:tarwin/coverage/conversion-integrity")
    }
}
