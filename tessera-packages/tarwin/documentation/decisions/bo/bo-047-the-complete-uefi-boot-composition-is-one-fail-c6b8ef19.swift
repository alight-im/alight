import DocKit

/// DocKit conversion of `BO-047` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-047 — The complete UEFI boot composition is one fail-closed ordered pipeline from firmware…", path: "tarwin/decisions/bo/bo-047-the-complete-uefi-boot-composition-is-one-fail-c6b8ef19")
enum DecisionBO047TheCompleteUefiBootCompositionIsC6B8EF19 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The complete UEFI boot composition is one fail-closed ordered pipeline from firmware admission through the architecture entry boundary. The selected object is measured and read while that one file is open, its whole-page allocation remains owned through the post-exit TBIB publication, the TBIB allocation is reserved before exit using the final-map scratch capacity plus six descriptors (the boot set, TBIB and kernel extents can each split one descriptor), and event-log capture either covers the complete pre-exit log plus final-event suffix or fails the boot. Absence of GOP leaves the TBIB framebuffer zero rather than making a headless machine unbootable; after measurement, kernel installation or an exit attempt there is no retry or memory reuse within the same boot.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 6 and 7 define the required ordering and artifacts but not the composition API or storage ownership. Exact worst-case handoff sizing is necessary because no allocation is possible after ExitBootServices, while open-file size/read ownership and noncopyable page reservations prevent a mutated object or ambiguous memory owner from becoming measured input. Appendix A.1 permits a zero framebuffer, so inventing a GOP dependency would exclude otherwise conformant machines.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1644, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
