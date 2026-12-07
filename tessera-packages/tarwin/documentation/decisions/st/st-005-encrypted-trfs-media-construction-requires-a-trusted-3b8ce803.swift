import DocKit

/// DocKit conversion of `ST-005` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-005 — Encrypted TRFS media construction requires a trusted crypto binding containing the…", path: "tarwin/decisions/st/st-005-encrypted-trfs-media-construction-requires-a-trusted-3b8ce803")
enum DecisionST005EncryptedTrfsMediaConstructionRequiresA3B8CE803 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Encrypted TRFS media construction requires a trusted crypto binding containing the nonzero opaque partition identity, nonzero key epoch, nonzero nonexportable key object and exact sector count. Both software-XTS and inline-encryption media reject construction before key use when the trusted block binding's partition or geometry differs; software XTS also requires its cipher object to be the bound object. Inline encryption programming is a one-shot trusted mount-time callback over that binding and may install only an already hardware-wrapped key; no key bytes or keyslot programming primitive are represented in the driver protocol.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TRFS requires geometry, key epoch and partition to be bound to the mount but does not define the kernel-object representation. Making the binding explicit and comparing it before programming or first I/O is the narrowest fail-closed composition boundary; epoch rotation remains a security-service key derivation change because the format fixes the sector-index tweak. The opaque identity is equality-only and does not invent an on-disk partition format.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1363, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
