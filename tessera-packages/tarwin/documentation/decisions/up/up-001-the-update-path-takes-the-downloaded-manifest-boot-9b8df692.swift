import DocKit

/// DocKit conversion of `UP-001` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the DocKit pipeline renders this tree end-to-end.
@DocPage(title: "UP-001 — The update path takes the downloaded manifest, boot set and delta as byte ranges and…", path: "tarwin/decisions/up/up-001-the-update-path-takes-the-downloaded-manifest-boot-9b8df692")
enum DecisionUP001TheUpdatePathTakesTheDownloaded9B8DF692 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocText(#"""
        The update path takes the downloaded manifest, boot set and delta as byte ranges and reaches TRFS, the boot-set store, protected slot state, the platform key chain, DeviceKit's driver registry, the TPM and the lifecycle service only through protocols declared in `tarwin-update` (`SystemSnapshotStore`, `BootSetStore`, `TrainAuthority`, `RequiredDriverInventory`, `LiveActivationPlatform`, `SoftRebootPlatform`) plus TarwinBoot's `ProtectedSlotStore`. Transport is not part of the kernel package.
        """#)

        DocText("Specification references").docHeading(1).tocID("specification-references")

        DocText(#"""
        Tarwin §29.1 names the steps, not the carriers; generic protocols keep the package allocation-free and make integration a linking exercise.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2087, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row is the canonical source until the DocKit pipeline renders the converted tree end-to-end.
        """#)
    }
}
