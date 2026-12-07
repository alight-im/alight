import DocKit

/// DocKit conversion of `SE-017` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-017 — Retiring a kernel key always retires the kernel object even when backend zeroization is…", path: "tarwin/decisions/se/se-017-retiring-a-kernel-key-always-retires-the-kernel-baee6ca7")
enum DecisionSE017RetiringAKernelKeyAlwaysRetiresBAEE6CA7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Retiring a kernel key always retires the kernel object even when backend zeroization is uncertain; the false result is evidence for backend retry or hardware-error escalation, never permission to continue using the key object.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §25.7 does not define destruction failure. Leaving the object ready after a failed zeroization would fail open and contradict the non-exported-key boundary; retiring the object is the safest narrow behavior while the trusted backend handles uncertain physical destruction.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 515, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
