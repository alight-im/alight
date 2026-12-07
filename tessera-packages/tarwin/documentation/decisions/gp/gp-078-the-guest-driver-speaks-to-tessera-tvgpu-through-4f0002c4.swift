import DocKit

/// DocKit conversion of `GP-078` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-078 — The guest driver speaks to tessera.tvgpu through one serialized control-plane object…", path: "tarwin/decisions/gp/gp-078-the-guest-driver-speaks-to-tessera-tvgpu-through-4f0002c4")
enum DecisionGP078TheGuestDriverSpeaksToTessera4F0002C4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The guest driver speaks to `tessera.tvgpu` through one serialized control-plane object, `TvGpuControlClient`, over exact-width MMIO operations supplied by its platform mapping. It probes version 1 and the mandatory profile bits, negotiates a lane only through the atomic control-page commit, forms the trusted `TvGpuQueueNegotiation` from the accepted lane epoch plus the device identity DeviceKit already authenticated, registers plain images and the lane's one surface through the same atomic path, and forms a `MosaicGrant` only while the surface registration still names that exact lane epoch. Ring bytes, image backing, doorbell mappings and interrupt binding remain platform ownership, never control-page or shared-memory evidence.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        GP-074 and GP-075 define the device side of the control page but not how the guest driver uses it without smearing register order, trusted identity and grant construction across every platform binding. One serialized client keeps the driver on the wire contract while preserving the separation section 22 requires: local DeviceKit identity is trusted object evidence, the device epoch is device evidence, and client memory never becomes negotiation evidence. `TvGpuControlClientTests` drives the real register-file implementation through the client, including refusal rewrite, surface grant binding, doorbell closure and teardown liveness.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1267, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
