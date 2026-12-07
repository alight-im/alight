import DocKit

/// DocKit conversion of `LD-110` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-110 — Loader certificate revocation never materializes a certificate serial or admission closure in heap storage.", path: "tarwin/decisions/ld/ld-110-loader-certificate-revocation-never-materializes-a-1d6e66e0")
enum DecisionLD110LoaderCertificateRevocationNeverMaterializesA1D6E66E0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Loader certificate revocation never materializes a certificate serial or admission closure in heap storage. The legacy sorted revocation list gains a direct immutable-byte lookup whose comparison follows the canonical `(role, length, bytes)` ordering, and chain validation passes only inline nonescaping admission closures; the canonical wire-member lookup remains the kernel train-update representation.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §25.3 item 4 requires revocation enforcement at load and §8.2 forbids implicit allocation. Copying each X.509 serial into a temporary array made admission cost and lifetime depend on image-controlled input and made Embedded Swift reject the loader. Comparing immutable certificate bytes in place preserves the same revocation relation; inline closures are sufficient because admission never outlives chain validation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1462, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
