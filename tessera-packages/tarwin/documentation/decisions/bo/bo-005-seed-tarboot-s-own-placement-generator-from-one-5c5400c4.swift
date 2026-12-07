import DocKit

/// DocKit conversion of `BO-005` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-005 — Seed tarboot's own placement generator from one fresh 64-byte RAW platform-entropy…", path: "tarwin/decisions/bo/bo-005-seed-tarboot-s-own-placement-generator-from-one-5c5400c4")
enum DecisionBO005SeedTarbootSOwnPlacementGenerator5C5400C4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Seed tarboot's own placement generator from one fresh 64-byte RAW platform-entropy sample, separate from the TBIB boot seed. Condition that sample with domain-separated BLAKE3 into the ratcheting ChaCha stream used for placement; consume a fresh stream word for every virtual/physical draw, never use a raw word or an unspecified firmware default, and independently qualify every provider discovery can select as trustworthy and hardware-seeded.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 7.6 requires uniform placement from the platform entropy source. Raw entropy need not be uniform, and stock QEMU/EDK2 exposes a hardware-backed RAW virtio source but no named SP 800-90 DRBG, so tarboot-local cryptographic conditioning is the portable uniform boundary without weakening source admission.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 271, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
