import DocKit

/// DocKit conversion of `DV-126` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-126 — Peer DMA consent reservations are reference-counted in the kernel composition with…", path: "tarwin/decisions/dv/dv-126-peer-dma-consent-reservations-are-reference-counted-in-fb3fb046")
enum DecisionDV126PeerDmaConsentReservationsAreReferenceFB3FB046 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Peer DMA consent reservations are reference-counted in the kernel composition with `PeerDmaReservationLedger` (`tarwin-device/Sources/TarwinDevice/PeerDmaReservations.swift`). Acquiring a mapping reference creates or reuses one consent record; revocation closes that record to new references without erasing live ones; release after a retired mapping decrements only that mapping's reference; and the platform's underlying aperture-reservation release runs exactly once when the consent has been revoked and no reference remains. Reaching zero references while the consent is live releases nothing, because continuing consent may validly be mapped again. Revoking a reference-free reservation performs that release immediately; uncertainty is retried through the same revocation. When the final mapped reference retires after revocation, an uncertain release leaves the reference at one so the identical release is retried, never skipped and never performed twice. The ledger has a fixed caller-chosen capacity of at most 4,096 live consent reservations, uses caller-supplied storage, and indexes consent identifiers with the same open-addressed table discipline as the hardware registry.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DV-125 makes a DeviceKit peer-DMA consent continuing authority and permits several mappings to share it, but Tarwin.md §19.4.4 does not say how the kernel knows when the aperture reservation may end. A one-release-per-mapping rule would release too early and a one-release-per-revocation rule would release while device-visible translations may still exist. Counting mapping references is therefore the only rule that matches both the consent lifetime and the mandatory unmapping order. Revocation cannot remove the record because outstanding references are exactly the evidence of mappings still requiring retirement; it only prevents new mappings. Fixed storage and indexed lookup follow the device package's kernel form and keep hot-path cost independent of unrelated peer state. `PeerDmaReservationLedgerTests` covers shared references, exact-once final release, uncertain-release retry, revocation, capacity reuse and scaling to 4,000 unrelated reservations.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2727, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
