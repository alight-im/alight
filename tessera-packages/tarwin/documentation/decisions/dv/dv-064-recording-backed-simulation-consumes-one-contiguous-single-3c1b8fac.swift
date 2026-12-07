import DocKit

/// DocKit conversion of `DV-064` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-064 — Recording-backed simulation consumes one contiguous single-device recording through a constant-time cursor.", path: "tarwin/decisions/dv/dv-064-recording-backed-simulation-consumes-one-contiguous-single-3c1b8fac")
enum DecisionDV064RecordingBackedSimulationConsumesOneContiguous3C1B8FAC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Recording-backed simulation consumes one contiguous single-device recording through a constant-time cursor. Driver operations must match the next recorded entry exactly in order; asynchronous interrupts must be explicitly delivered at their recorded positions, and a mismatch never advances the cursor. MMIO and PCIe configuration reads return their recorded values and outcomes. DMA creation matches the portable pinned span and direction, not the original Memory KOID or kernel-selected IOVA: both are execution-local facts, while the recorded IOVA is the response the simulation returns. DMA unmapping then matches that exact IOVA and length. Mixed group/epoch captures, overwritten sequence gaps, rewinding timestamps and malformed events are rejected at load rather than repaired or guessed.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit §20.3 requires recordings replayed with response matching but does not define the match keys, ordering or treatment of kernel object identities. Object KOIDs and IOVAs are not stable across processes or boots, so requiring them would make every recording useless while ignoring order would let a driver pass with different device behavior. Exact ordered matching makes a regression prove the same interaction sequence; using span/direction for DMA creation is the narrowest portable evidence the driver controls. Refusing incomplete or mixed captures follows the rule that simulation must not invent missing device responses.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1172, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
