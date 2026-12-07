import DocKit

/// DocKit conversion of `ST-017` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-017 — The portable AES-256 cipher uses key-independent substitution tables generated…", path: "tarwin/decisions/st/st-017-the-portable-aes-256-cipher-uses-key-independent-5e629811")
enum DecisionST017ThePortableAes256CipherUses5E629811 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The portable AES-256 cipher uses key-independent substitution tables generated arithmetically at key-pinning time and round-composed word tables for encryption and inverse-cipher decryption. Decryption expands a distinct inverse-MixColumns round-key schedule so its rounds compose substitution, inverse mixing and key addition in one word-oriented step; `crypt` is mutating to avoid copying the pinned cipher state. The measured correctness baseline is about 211 µs per 4 KiB XTS sector on the shared x86_64 development host, with CPU AES instructions still the performance substitution boundary.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A byte-at-a-time portable cipher made the software-XTS fallback needlessly expensive on every target, but TRFS cannot omit a portable correctness implementation before platform AES veneers exist. T tables preserve the fixed-storage/no-allocation contract and move the platform-specific acceleration decision behind `XtsCipher` without weakening the rule that drivers never receive keys or plaintext. The inverse schedule is required because the scalar inverse cipher adds a round key before inverse MixColumns; using the forward schedule directly would not be AES decryption.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1375, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
