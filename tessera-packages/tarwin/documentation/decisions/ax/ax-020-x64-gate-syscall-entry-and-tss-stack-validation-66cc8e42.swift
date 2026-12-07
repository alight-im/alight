import DocKit

/// DocKit conversion of `AX-020` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-020 — x64 gate, SYSCALL-entry and TSS-stack validation carries the active paging mode: LA57…", path: "tarwin/decisions/ax/ax-020-x64-gate-syscall-entry-and-tss-stack-validation-66cc8e42")
enum DecisionAX020X64GateSyscallEntryAndTss66CC8E42 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        x64 gate, SYSCALL-entry and TSS-stack validation carries the active paging mode: LA57 accepts the full canonical upper half beginning at `0xff00000000000000`, while the four-level default keeps the `0xffff800000000000` boundary. Low canonical and noncanonical holes remain invalid in both modes.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 13.1 makes LA57 optional hardware support and defines the kernel range as the architecture's upper half. Encoding the four-level boundary in serializers made valid LA57 kernel addresses unusable and would have split security validation from the same mode-aware rule already used by page-table construction.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1348, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
