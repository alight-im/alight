import DocKit

/// DocKit conversion of `AX-018` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-018 — x64 control-protection decoding treats error-code bits 14:0 as the architectural cause…", path: "tarwin/decisions/ax/ax-018-x64-control-protection-decoding-treats-error-code-bits-304382bb")
enum DecisionAX018X64ControlProtectionDecodingTreatsError304382BB {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        x64 control-protection decoding treats error-code bits 14:0 as the architectural cause class, bit 15 as the in-enclave bit, and causes 1...5 as near RET, far RET/IRET, missing ENDBR, RSTORSSP and SETSSBSY. Unknown classes and higher bits remain visible as reserved-or-new evidence rather than being coerced into a CET violation kind.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin makes CET shadow stacks and IBT mandatory but does not restate the #CP error encoding. The cause class determines whether backward-edge or forward-edge integrity failed; misdecoding it would make the security suite and process termination reason wrong, while preserving future classes keeps newer CPU evidence fail-closed instead of misclassified.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1345, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
