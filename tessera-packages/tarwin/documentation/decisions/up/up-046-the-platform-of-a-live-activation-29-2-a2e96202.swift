import DocKit

/// DocKit conversion of `UP-046` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-046 — The platform of a live activation (§29.2) over TRFS is LiveSystemImages in the module…", path: "tarwin/decisions/up/up-046-the-platform-of-a-live-activation-29-2-a2e96202")
enum DecisionUP046ThePlatformOfALiveActivationA2E96202 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The platform of a live activation (§29.2) over TRFS is `LiveSystemImages` in the module `TarwinUpdateLive`: the system snapshots the running system has mounted, over the two slots' system volumes. `mountMeasured` finds the volume whose anchor publishes the root (the inactive slot's first, where a train is installed), opens a second read-only mount of that volume pinned to the root by TRFS's system mount, and has the mount's measure step extend PCR 11 through the kernel's measurement state (`SystemRootMeasurement`, which `UpdateMeasurements` is); a root no volume publishes, a head that does not hash to it and a full table are `absent` with nothing measured, and a mount that fails once the measurement was asked for is `failed`. Trains activated one after another without a reboot are installed into the same slot, each extending the volume the one before it is still served from; TRFS volumes only append, so the earlier mount keeps reading its snapshot. A root activated again while processes of an earlier activation still run from it is measured again and shares the one mount, which is dropped when every activation that holds it has retired it. The snapshot the kernel mounted at boot is taken over with `adoptBootSnapshot`, only as the root it is mounted on. The service manager is the protocol `SystemServiceManager`: it restarts every service against the `LiveSnapshots` table and notes in a `RetiredSnapshots` list what each release reported, and the platform unmounts those, also when a service did not come back; a process exit goes through `releaseProcess(_:in:)`, which unmounts the snapshot its last process left. `withSnapshot` lends the mounted volume of a root to the file service. Storage is seventeen pages the caller provides (a page for each of sixteen mounts and one for reading anchors); nothing allocates, and a mount reads two anchors and the head whatever the image holds.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §29.2 says services restart on the new snapshot, running applications continue on the old one and the old one is retired when no process uses it, and §6.4.3 has PCR 11 describe the system image; the protocol `LiveActivationPlatform` stated that, but its only conformer over real TRFS was in the tests, so no kernel could activate a train. The spec does not say where the new snapshot is found, how two snapshots of one volume are served at once, or what retiring means on an append-only volume: it is unmounting, since space returns only when the slot is next formatted (UP-043 keeps that from a volume in use). The service manager is a process outside the kernel, so it is a protocol boundary; a list rather than a callback lets it be a member of the platform without overlapping access.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2132, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
