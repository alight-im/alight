import DocKit

/// DocKit conversion of `AR-023` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-023 — rv64 user threads start with scalar floating-point and vector state zeroed and…", path: "tarwin/decisions/ar/ar-023-rv64-user-threads-start-with-scalar-floating-point-a26a26af")
enum DecisionAR023Rv64UserThreadsStartWithScalarA26A26AF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        rv64 user threads start with scalar floating-point and vector state zeroed and `sstatus.FS=Initial` together with `sstatus.VS=Initial`. Kernel trap and switch paths temporarily assert supervisor FS/VS only around eager state access; the interrupted frame's original `sstatus` remains the user-enablement fact restored toward U-mode.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.10 makes ordinary floating-point and vector state eager but does not choose RISC-V dirty-tracking initial values. Initial is the architectural state for a clean zeroed register file. Keeping supervisor permission separate prevents a user frame with FS/VS clear from disabling the kernel's own save/restore instructions without turning that malformed or transitional frame into user vector authority.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1353, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
