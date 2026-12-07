import DocKit

/// DocKit conversion of `LD-114` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-114 — Native-image authentication storage is sized from the immutable image before any…", path: "tarwin/decisions/ld/ld-114-native-image-authentication-storage-is-sized-from-the-9446a92a")
enum DecisionLD114NativeImageAuthenticationStorageIsSized9446A92A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Native-image authentication storage is sized from the immutable image before any cryptographic use: the exact canonical signing-transcript byte count, exact decoded leaf/root certificate sizes, leaf-certificate-sized subject outputs and the largest decoded certificate in either chain for the two alternating chain-validation work buffers. The sizing query is read-only and returns no trust or validity evidence.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §8.2 requires caller-pinned fixed storage, but IMAGE-WIRE’s variable certificate envelope otherwise forces every loader caller either to overprovision by the whole image size or to duplicate Base64 and transcript sizing logic. Exact query sizes keep memory cost proportional to the actual certificate chain while preserving a single source for transcript arithmetic; authentication still fails closed if a caller supplies one byte less.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1632, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
