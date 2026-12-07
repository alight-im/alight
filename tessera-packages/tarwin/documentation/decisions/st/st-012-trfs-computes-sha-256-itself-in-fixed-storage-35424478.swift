import DocKit

/// DocKit conversion of `ST-012` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-012 — TRFS computes SHA-256 itself in fixed storage through TrfsSHA256; TrfsMedia and the…", path: "tarwin/decisions/st/st-012-trfs-computes-sha-256-itself-in-fixed-storage-35424478")
enum DecisionST012TrfsComputesSha256ItselfIn35424478 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        TRFS computes SHA-256 itself in fixed storage through `TrfsSHA256`; `TrfsMedia` and the encrypted block transport only move, flush and erase sectors. The same non-allocating implementation authenticates plaintext after software-XTS decryption, plaintext inside the hardware-inline trust boundary, and unencrypted media. Digest state is one-shot and cannot be extended after finish.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TRFS defines the hash as part of the authenticated volume format, not as a device or driver service. Letting media supply the hash would give the untrusted storage layer control over the authentication primitive and produced divergent hosted, test and guest implementations. Keeping it in TRFS removes that ambiguity while preserving §8.2 fixed-storage behavior; the byte-at-a-time public streaming boundary is chunk-compressed internally so sector verification cost stays linear without allocation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1370, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
