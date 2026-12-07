import DocKit

/// DocKit conversion of `UP-005` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-005 — Anti-rollback and signature checks for a downloaded boot set use the same rule as slot…", path: "tarwin/decisions/up/up-005-anti-rollback-and-signature-checks-for-a-downloaded-3adec748")
enum DecisionUP005AntiRollbackAndSignatureChecksFor3ADEC748 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Anti-rollback and signature checks for a downloaded boot set use the same rule as slot selection (`bootSetError`): TARWIN-B0001 for a bad signature, TARWIN-B0002 for a security version below the monotonic counter. They are repeated on the copy in reserved memory before a soft reboot.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §6.5 protects boot; refusing at install time avoids arming a slot that `tarboot` would reject, and re-verifying the bytes that will actually run closes the gap between install and reboot.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2091, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
