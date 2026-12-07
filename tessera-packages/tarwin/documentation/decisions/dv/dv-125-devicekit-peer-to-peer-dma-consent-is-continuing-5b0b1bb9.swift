import DocKit

/// DocKit conversion of `DV-125` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-125 — DeviceKit peer-to-peer DMA consent is continuing authority, not a one-time capability…", path: "tarwin/decisions/dv/dv-125-devicekit-peer-to-peer-dma-consent-is-continuing-5b0b1bb9")
enum DecisionDV125DevicekitPeerToPeerDmaConsent5B0B1BB9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        DeviceKit peer-to-peer DMA consent is continuing authority, not a one-time capability independent of the drivers' agreement. `PeerDmaConsentBroker` (`tarwin-device/Sources/TarwinDeviceKit/PeerDma.swift`) joins only exact matching transfer descriptors — source node, target node, physical source aperture and access — recorded from the current driver of each slot. It binds the registry's live group, process and epoch itself, requires both nodes to be running with their registry driver matching their lease, requires the aperture to lie wholly inside one trusted device-memory aperture of the source, and requires the platform's isolation verdict before minting. One process that drives both ends satisfies both sides with a single agreement. Re-submitting an unchanged agreement is idempotent, consent identifiers are never reused, and withdrawal or a node state, binding or lease change revokes exactly the affected consent while leaving the other driver's still-current agreement recorded. Several mappings may share one live consent; the kernel composition must reference-count the consent reservation and retire every mapping when revocation arrives. Lookup, authentication and revalidation are indexed by transfer, consent identifier and node rather than scanning unrelated peer state.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin.md §19.4.4 requires both slots' drivers to agree through DeviceKit and the platform to keep the transfer isolated, but does not define the agreement's shape or lifetime. Drivers can know the transfer parameters but must not be trusted to invent group, process or epoch evidence, so the manager binds those facts itself. Continuing authority matches the requirement that the drivers agree: once either withdraws or no longer owns the exact slot, the agreement no longer exists and a stale consent must not mint new mappings or leave old ones without revocation. Treating a shared driver as both sides avoids a meaningless duplicate self-agreement without widening authority. Keeping identifiers single-use-per-boot and indexing the inventory make authentication exact and independent of device population. `DeviceKitPeerDmaTests` covers mutual agreement, exact refusal boundaries, idempotent retry, withdrawal, lease revalidation, shared ownership and 4,096-agreement scaling.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2726, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
