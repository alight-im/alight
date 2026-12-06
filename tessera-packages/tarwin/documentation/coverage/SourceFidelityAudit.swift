import DocKit

/// Source-snapshot fidelity audit for the Tarwin coverage conversion.
///
/// This page is conversion metadata rather than implementation evidence. It
/// records the exact source snapshot, replay dimensions and relative-link
/// resolution contract used to audit the surrounding coverage pages.
@DocPage(title: "Tarwin coverage source fidelity audit", path: "tarwin/coverage/source-fidelity-audit")
enum CoverageSourceFidelityAudit {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown("Purpose and audit boundary").docHeading(1).tocID("purpose-and-audit-boundary")

        DocMarkdown(#"""
        This audit page makes the coverage conversion checkable as conversion rather than as new implementation evidence. It adds no evidence, changes no requirement status and does not weaken the release-blocked state. The canonical evidence remains in `tarwin/coverage`, the thirty-five sequence-supplement pages and `tarwin/coverage/evidence-open-gates`; `tarwin/coverage/conversion-integrity` remains the transformation contract and source-line map.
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
        At the audited snapshot the source contains twenty-seven inline-link instances: twenty-five repository-relative instances across nineteen unique destinations and two external HTTPS Cairn changeset references. All nineteen repository-relative destinations resolve to a repository file or directory when normalised against `tessera-packages/tarwin/docs`. The inventory below is part of the conversion audit and must move in the same request as any source link edit or repository target move.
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
        `tarwin/coverage/evidence-classes` is additive navigation, not another evidence ledger. At the audited snapshot it carries ninety-nine verbatim classification-sentence instances from the thirty-five sequence supplements. Each indexed sentence occurs verbatim in the supplement range named after it. Repeated boilerplate is counted once per supplement instance rather than deduplicated, because the count audits how many supplement bullets close with that classification.
        """#)

        DocMarkdown(#"""
        The index intentionally does not harvest classification statements from the requirement table, closing paragraphs or non-terminal supplement sentences. Those statements remain canonical in their own source-derived nodes. This boundary prevents an additive index from broadening a caveat or turning a host, emulator, compile-only, package-test or firmware-interop result into physical or reference-ISA acceptance.
        """#)

        DocMarkdown("Open-gate preservation gate").docHeading(1).tocID("open-gate-preservation-gate")

        DocMarkdown(#"""
        The conversion gate is negative as well as positive. It is not enough for every copied sentence to match: a review must also show that no open gate disappeared. In particular, the release remains blocked, no requirement row becomes implemented, hosted macOS user-mode boots remain development evidence, QEMU and emulator rows remain emulator evidence, compile-only results remain compile/profile evidence, physical-hardware and reference-ISA acceptance remain separate, and missing tools or harnesses produce missing evidence rather than passes.
        """#)

        DocMarkdown(#"""
        Future maintenance must replay the full surface whenever `docs/coverage.md` or any converted coverage page changes: source digest, structural counts, exact text, source-line attributes, link-base attributes, relative-link inventory, evidence-class count and open-gate preservation. A correct new supplement may add evidence, but it may not silently retire an older caveat; only an explicit source-ledger correction may do that, and the conversion must carry the correction exactly.
        """#)

        DocMarkdown("Canonical pages").docHeading(1).tocID("canonical-pages")

        DocLink(title: "`tarwin/coverage` — requirement-by-requirement status and release caveat.", destination: "tarwin/coverage")

        DocLink(title: "`tarwin/coverage/evidence-open-gates` — closing caveats, hosted-QEMU matrix, host-test repetition and composition inputs.", destination: "tarwin/coverage/evidence-open-gates")

        DocLink(title: "`tarwin/coverage/evidence-classes` — additive verbatim evidence-class navigation.", destination: "tarwin/coverage/evidence-classes")

        DocLink(title: "`tarwin/coverage/conversion-integrity` — transformation contract, exactness invariants and source-line provenance.", destination: "tarwin/coverage/conversion-integrity")
    }
}
