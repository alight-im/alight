import DocKit

/// DocKit conversion of `DV-140` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-140 — The single-port virtio-console driver acknowledges exactly VIRTIO_CONSOLE_F_SIZE (bit…", path: "tarwin/decisions/dv/dv-140-the-single-port-virtio-console-driver-acknowledges-exactly-314350e0")
enum DecisionDV140TheSinglePortVirtioConsoleDriver314350E0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The single-port virtio-console driver acknowledges exactly VIRTIO_CONSOLE_F_SIZE (bit 0) and VIRTIO_CONSOLE_F_EMERG_WRITE (bit 2); VIRTIO_CONSOLE_F_MULTIPORT (bit 1) is never acknowledged because the driver owns exactly port zero's architected queue pair (receive 0, transmit 1) and creates neither the control queue nor the added port pairs the feature would contractually bind. `ConsoleConfiguration.snapshot` is generation-consistent like the block and network snapshots: cols/rows are the exact little-endian bytes at offsets 0 and 2 and are read only when SIZE was negotiated — without the feature no configuration byte is read at all, because none is meaningful to this driver (max_nr_ports is meaningless without MULTIPORT and emerg_wr is write-only). A window shorter than the rows field with SIZE negotiated is malformed. `ConsoleEmergencyWriter` exists only against a negotiated EMERG_WRITE feature and emits one byte per 32-bit store at configuration offset 8, in order, advancing its count only past a completed store so a refused byte is retried rather than skipped and no byte is ever written twice.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin's panic and early-debug output needs a console write path that does not depend on queue machinery (Tarwin.md sections 28, 30), while virtio leaves the feature set and the emergency-write ordering discipline to the driver. Acknowledging SIZE makes the console dimensions honest evidence rather than a guessed geometry; refusing MULTIPORT keeps every input byte either delivered to the single owned port or never taken from the device, since an acknowledged multiport contract the driver cannot serve would silently drop the other ports' input. The one-store-per-byte serialization is exactly what section 5.3 of the virtio specification defines for emerg_wr: the MMIO store completes before the next begins, so byte order needs no extra ordering machinery, and interleaving with live queue output is accepted because the emergency user writes only when the queue path is absent, broken or already stopped. `ConsoleTests` covers the negotiation mask, exact byte offsets and read counts, the no-read path without SIZE, short-window refusal, generation retry and exhaustion, exact emergency-write byte ordering, stop-at-refusal and never-repeat behavior, and the architected port-zero queue assignment agreeing with the byte-stream channel indices.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2935, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
