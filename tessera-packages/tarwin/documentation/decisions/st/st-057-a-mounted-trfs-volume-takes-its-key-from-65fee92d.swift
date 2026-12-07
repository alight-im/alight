import DocKit

/// DocKit conversion of `ST-057` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-057 — A mounted TRFS volume takes its key from the security service through TRFSKeys…", path: "tarwin/decisions/st/st-057-a-mounted-trfs-volume-takes-its-key-from-65fee92d")
enum DecisionST057AMountedTrfsVolumeTakesIts65FEE92D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A mounted TRFS volume takes its key from the security service through `TRFSKeys` (`trfs/Sources/TRFSKeys/VolumeKey.swift`). The mount states the trusted identity it is about to mount (partition, first sector, sector count, key epoch) and presents the `FilesystemVolumeKey` object derived for it; `TrfsVolumeKey.binding` builds the media binding from that object and `keyPortable`/`keyCpu` expand the cipher schedules inside `KernelKeyring.withStoragePair`, directly into cipher storage the mount pinned. A key derived for another identity, a retired or destroyed key, a key of another class and a pair with equal halves key nothing and leave the storage uninitialized. The TRFS core (`TRFS`, `TRFSCpuAes`) keeps taking borrowed key bytes and does not import the security package.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §20.3 says keys are "kernel objects derived through the security service (section 25.7)" and names neither the join nor which side checks identity. Checking the identity on both sides (the key object's `operate(forMount:)` and the binding) means a key for one partition, geometry or epoch cannot be expanded for another even by a mistaken caller. Expanding inside the keyring's borrow keeps the two halves in keyring storage only; no copy exists for a driver, a block link or a caller to hold (TW-013). A separate target keeps the cipher usable by the known-answer and guest checks without a keyring, and keeps the layer-5 package's dependency on layer 3 in one place (§36.1).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1664, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
