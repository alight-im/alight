import DocKit

/// Specification audit for §3, Goals, non-goals and related work. Status: Informative.
///
/// Converted at full fidelity from `tessera-packages/tarwin/docs/spec-audit.md` lines 11817–11823.
/// The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end.
@DocPage(title: "§3 Goals, non-goals and related work — Informative", path: "tarwin/spec-audit/foundation/03-goals-non-goals-and-related-work")
enum SpecAudit03GoalsNonGoalsAndRelatedWork {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Status: Informative")
            .docAttribute("audit-status", "informative")

        DocText(#"""
        This page preserves every requirement audit, mechanism, partial-mechanism and gap assessment, evidence citation and unresolved gap from the markdown ledger. The original audit-entry order, hard-wrapped evidence lines and list nesting are preserved. Ledger prose is carried in DocKit markdown nodes, so inline code spans, emphasis and links remain exact markdown rather than being flattened or stripped. Markdown list markers are represented as typed DocKit list levels rather than substitute visible glyphs. A parent bullet continuation that resumes after nested rows is a separate unlisted node whose zero-based parent level is carried in `audit-continuation-level` metadata; its minimum continuation indentation is structural and removed, while every other continuation indentation remains exact. Every payload node carries one-based `audit-node-index` and exact `audit-node-source-lines` provenance metadata. Source span: `tessera-packages/tarwin/docs/spec-audit.md` lines 11817–11823. The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end; this conversion does not delete or rewrite it.
        """#)
            .docAttribute("audit-source-path", "tessera-packages/tarwin/docs/spec-audit.md")
            .docAttribute("audit-source-lines", "11817-11823")
            .docAttribute("audit-source-sha256", "7e636dba0329de620c80fccf4b0f0e3f9b4a6887b49585fda8f7b63b84acea89")

        DocText("Requirement and evidence ledger").docHeading(1).tocID("requirement-and-evidence-ledger")

        DocMarkdown(#"""
        The goals are measured by section 34.2; see §34. §3.2 re-read at 2462:
        a search of the kernel packages' sources for a module loader finds none,
        and hook points are registered once at start
        (`tarwin-probe/Sources/TarwinProbe/HookPoint.swift:239`); the only
        system-call table is LibTessera's (`tarwin-syscall`, see §10).
        """#)
            .docAttribute("audit-node-index", "1")
            .docAttribute("audit-node-source-lines", "11819-11823")
    }
}
