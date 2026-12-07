import DocKit

/// DocKit conversion of `BO-017` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-017 — The required boot-set member spellings are kernel, boot.json, tessera.init…", path: "tarwin/decisions/bo/bo-017-the-required-boot-set-member-spellings-are-kernel-d1706786")
enum DecisionBO017TheRequiredBootSetMemberSpellingsD1706786 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The required boot-set member spellings are `kernel`, `boot.json`, `tessera.init`, `devicekit.manager`, `LibTessera` and `system.trfs.root`; the last is one nonzero raw 32-byte TRFS root hash. Platform installation policy names one to sixteen uncompressed boot-device storage-driver members in load order, each at most 256 UTF-8 path bytes. Optional device-tree overlays and other platform members never satisfy those required roles.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §6.3 fixes the inventory but not its member spellings or a bound for platform-dependent drivers. Fixed spellings make the signer, packer and loader agree; the small driver bound and path cap keep inventory validation bounded in the no-allocation boot profile, while the nonzero TRFS root hash is the snapshot commitment later measured into PCR 11.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 279, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
