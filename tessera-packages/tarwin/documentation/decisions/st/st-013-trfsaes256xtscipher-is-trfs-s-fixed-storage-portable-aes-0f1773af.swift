import DocKit

/// DocKit conversion of `ST-013` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-013 — TrfsAes256XtsCipher is TRFS's fixed-storage portable AES-256 implementation.", path: "tarwin/decisions/st/st-013-trfsaes256xtscipher-is-trfs-s-fixed-storage-portable-aes-0f1773af")
enum DecisionST013Trfsaes256xtscipherIsTrfsSFixedStorage0F1773AF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `TrfsAes256XtsCipher` is TRFS's fixed-storage portable AES-256 implementation. It expands the distinct XTS data/tweak keys once inside pinned kernel cipher state, rejects identical halves, never stores the input key bytes after expansion and compiles without allocation on all three kernel targets. Platform composition may substitute a CPU-AES-instruction implementation of the same `XtsCipher` boundary without changing media, drivers or key objects.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TRFS requires kernel software AES-256-XTS when controller inline encryption cannot use hardware-wrapped keys, but does not name the cipher implementation boundary. Keeping even the portable implementation inside TRFS gives every target a verified correctness baseline while preserving the narrower performance-critical hardware acceleration boundary; neither form exposes key bytes, schedules or plaintext to the driver protocol.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1371, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
