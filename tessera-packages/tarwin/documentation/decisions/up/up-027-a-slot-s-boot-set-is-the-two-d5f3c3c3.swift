import DocKit

/// DocKit conversion of `UP-027` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-027 — A slot's boot set is the two objects tarboot reads from the FAT volume it was started…", path: "tarwin/decisions/up/up-027-a-slot-s-boot-set-is-the-two-d5f3c3c3")
enum DecisionUP027ASlotSBootSetIsD5F3C3C3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A slot's boot set is the two objects `tarboot` reads from the FAT volume it was started from: `\EFI\TARWIN\BOOT-A.TIR` and `BOOT-A.SIG` (`-B` for the other slot), the archive and its detached signature. `BootSetObjects` carries the pair through `TrainAuthority.authenticateBootSet`, `BootSetStore` and `SoftRebootPlatform.loadBootSet`. The train manifest is revision 2 and signs the signature's size and SHA-256 at offsets 388 and 392; the download fetches it as a fourth artifact (`bootSetSignature`) between the archive and the delta. `EspBootSets` is the `BootSetStore` over the EFI system partition (FAT16 or FAT32, any sector size from 512 to 4096, with or without FAT mirroring; FAT12 and a missing `\EFI\TARWIN` folder are refused without a write). A replacement first makes the FAT's copies equal, then empties the old signature and the old archive (entry to no clusters and size zero, flushed, before their chains are freed), then for each new object writes the data into free clusters and flushes, links the chain and flushes, and only then points the directory entry at it and flushes. The FAT32 information sector's free count is set to unknown. Clusters an interrupted replacement left allocated but unnamed are returned by `reclaim`, which reads the whole tree, changes nothing unless every chain is sound, and runs only when a replacement finds the volume full. The read path refuses a chain that does not end where the size says.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §6.5 rule 1 has `tarboot` load the selected slot's boot set and §6.3 authenticates an archive against a detached signature; `tarboot` (`Tarboot/BootSetPath.swift`) opens exactly these paths, so §29.1's 'writes the new boot set' has to write them. Signing the signature's digest in the manifest lets the download and the read-back after writing check the object that boot will use rather than only authenticating it. Every cut point leaves a volume other readers accept: directory entries only ever name complete, flushed chains or nothing; the worst a cut leaves is unnamed allocated clusters, which no reader follows. The slot being written is never the running one, and emptying both old objects first means the slot holds the old set whole, no set, or the new set whole, never an archive with another archive's signature. Removing the old set before writing the new one is what lets a boot set larger than half the free space fit. A whole-tree scan costs with the volume, so it is kept off the normal path.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2113, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
