import DocKit

/// Specification audit for §2, Terminology. Status: Informative.
///
/// Converted at full fidelity from `tessera-packages/tarwin/docs/spec-audit.md` lines 11810–11815.
/// The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end.
@DocPage(title: "§2 Terminology — Informative", path: "tarwin/spec-audit/foundation/02-terminology")
enum SpecAudit02Terminology {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Status: Informative")
            .docAttribute("audit-status", "informative")

        DocText(#"""
        This page preserves every requirement audit, mechanism, partial-mechanism and gap assessment, evidence citation and unresolved gap from the markdown ledger. The original audit-entry order, hard-wrapped evidence lines and list nesting are preserved. Ledger prose is carried in DocKit markdown nodes, so inline code spans, emphasis and links remain exact markdown rather than being flattened or stripped. Markdown list markers are represented as typed DocKit list levels rather than substitute visible glyphs. A parent bullet continuation that resumes after nested rows is a separate unlisted node whose zero-based parent level is carried in `audit-continuation-level` metadata; its minimum continuation indentation is structural and removed, while every other continuation indentation remains exact. Every payload node carries one-based `audit-node-index` and exact `audit-node-source-lines` provenance metadata. Source span: `tessera-packages/tarwin/docs/spec-audit.md` lines 11810–11815. The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end; this conversion does not delete or rewrite it.
        """#)
            .docAttribute("audit-source-path", "tessera-packages/tarwin/docs/spec-audit.md")
            .docAttribute("audit-source-lines", "11810-11815")
            .docAttribute("audit-source-sha256", "60aa581ed9a7eb7dfb65fe3e43b30cd9635b1c73f8b3d0b39cdb47ae03734c90")

        DocText("Requirement and evidence ledger").docHeading(1).tocID("requirement-and-evidence-ledger")

        DocMarkdown(#"""
        Re-read at 2462 against the sections each term points to (the handle
        value of §9.3 rule 1 is 8 + 36 + 20 = 64 bits; the ring of Appendix A.4;
        the probe of §27.1; the boot-critical drivers of §4.2). No term
        disagrees with its section.
        """#)
            .docAttribute("audit-node-index", "1")
            .docAttribute("audit-node-source-lines", "11812-11815")
    }
}
