import DocKit

/// DocKit conversion of `SE-001` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-001 — Represent every kernel key by an opaque non-exported hardware/keyring reference.", path: "tarwin/decisions/se/se-001-represent-every-kernel-key-by-an-opaque-non-75aabbef")
enum DecisionSE001RepresentEveryKernelKeyByAn75AABBEF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Represent every kernel key by an opaque non-exported hardware/keyring reference. Crypto callbacks receive the reference inside the kernel or secure element; user space can receive only operation results.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 25.7 makes non-exportability the security boundary. A handle alone would not prove that bytes cannot leave.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 499, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
