import DocKit

/// DocKit conversion of `GP-003` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-003 — The provisional MosaicDisplay presentation transport is a pair of…", path: "tarwin/decisions/gp/gp-003-the-provisional-mosaicdisplay-presentation-transport-is-a-e1304e50")
enum DecisionGP003TheProvisionalMosaicdisplayPresentationTransportIsE1304E50 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The provisional MosaicDisplay presentation transport is a pair of single-producer/single-consumer fixed-slot rings in shared memory. Each ring has one cache-line-separated monotonic producer position, one cache-line-separated monotonic consumer position and a power-of-two slot array whose capacity follows Ember.md section 29.4 (64…65,536); positions do not wrap, slot index is position modulo capacity, publication is release/acquire ordered, and every payload is copied into or out of its slot before the position is published. The transport layer owns the shared-memory lifetime, cache-coherence policy and doorbell/interrupt edge; the ring performs no allocation, kernel call or implicit notification. The guest command slot is the 64-byte TMS1 record. Its completion ring uses 64-byte slots carrying the 32-byte TMC1 receipt followed by 32 reserved-zero bytes, and the receiver validates that padding before parsing the copied record. Copies whose caller buffer overlaps ring storage, overlapping command/completion control or slot ranges, and consumer positions outside the producer's capacity window are rejected rather than treated as queue evidence; disjoint ring subranges may share one validated allocation. This is not the full `tessera.tvgpu` shader/binary transport.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin.md section 24.3 names `tessera.tvgpu` for Tessera guests and DeviceKit.md makes the GPU family the driver contract of Ember.md section 29.3, but TVISA.md is not present in this repository revision. Ember.md is now present and defines the general user-mode queue contract; the TMS1/TMC1 presentation profile and notification split remain implementation choices beneath it. SPSC rings are the smallest mutual-distrust-safe transport consistent with Tarwin's allocation-free shared-memory model and section 22's doorbell contract: the two positions make progress visible without a lock, copying before publication prevents a peer race from changing admitted bytes, and monotonic positions preserve FIFO identity across slot-index wraparound without a generation word. Separate notification ownership lets a real device use one doorbell per ring while a pollable debug transport uses the same byte contract.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1276, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
