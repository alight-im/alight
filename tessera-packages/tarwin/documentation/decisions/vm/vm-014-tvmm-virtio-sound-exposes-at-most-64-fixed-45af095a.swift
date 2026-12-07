import DocKit

/// DocKit conversion of `VM-014` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-014 — tvmm virtio-sound exposes at most 64 fixed PCM streams whose identifiers are their configuration indexes.", path: "tarwin/decisions/vm/vm-014-tvmm-virtio-sound-exposes-at-most-64-fixed-45af095a")
enum DecisionVM014TvmmVirtioSoundExposesAtMost45AF095A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        tvmm virtio-sound exposes at most 64 fixed PCM streams whose identifiers are their configuration indexes. The reference profile is message transport of interleaved mono/stereo S16 samples at 48 kHz; it advertises zero jacks, zero channel maps and zero control elements and does not offer VIRTIO_SND_F_CTLS, shared-memory transport, polling suppression, period or xrun events. PCM information uses one virtual HDA function group and honors the query stride for forward-compatible response spacing. Stream lifecycle commands commit only after the VM-scoped host audio-service transition commits; parameter validation includes the reserved padding byte. TX data changes ownership only when the host consumes the complete frame message, and RX posts are filled completely except for an explicit final short input. `.wait` is definite pre-transfer backpressure and leaves stream accounting, guest memory and the descriptor head untouched for a readiness continuation. Because no event type is offered, a valid eventq buffer remains owned but unconsumed rather than being completed as a fabricated notification.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 24.3 requires virtio-sound through the host audio service but does not choose the optional virtio sound feature set, stream profile or host-starvation boundary. The fixed mono/stereo S16/48 kHz profile is the smallest exact profile that carries both input and output without fabricating control, mixing or shared-memory behavior. Zero item counts are the architectural representation of absent optional jacks, channel maps and control elements. Atomic completion is required because a partially consumed audio message cannot be represented in the virtio status and retrying it would duplicate or drop frames; retaining event buffers is preferable to manufacturing events the host never raised.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1214, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
