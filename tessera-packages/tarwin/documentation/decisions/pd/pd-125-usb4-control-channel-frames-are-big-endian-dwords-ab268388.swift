import DocKit

/// DocKit conversion of `PD-125` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-125 — USB4 control-channel frames are big-endian dwords on the wire, four-byte aligned…", path: "tarwin/decisions/pd/pd-125-usb4-control-channel-frames-are-big-endian-dwords-ab268388")
enum DecisionPD125Usb4ControlChannelFramesAreBigAB268388 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        USB4 control-channel frames are big-endian dwords on the wire, four-byte aligned, terminated by a four-byte big-endian CRC32C (Castagnoli, init and final complement) of everything before it; ring descriptors and the host-interface register block are little-endian. The frame's start- and end-of-frame fields both carry the control packet type and must agree. Read and write packets are header (route string, high bit clear on requests) plus the address dword (offset:13, length:6, port:6, space:2, sequence:2), writes followed by data dwords; a read is answered in the write shape, a write in the read shape, an error answers the oldest request on the wire because it carries no sequence number. Configuration access is bounded at 60 dwords, the wire field's and the hardware's common bound.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit.md 10.2 item 3 requires a USB4 router driver but neither it nor Tarwin.md fixes the control channel's encoding; the encoding is the USB4 specification's, cross-checked against the reference implementation's public headers, and the sequence field being two bits bounds in-flight requests at four. Big-endian payloads are what the wire carries regardless of host byte order, so the driver never reinterprets a frame. `WireTests` covers the CRC32C vector and every packet shape round trip; `ChannelTests` covers matching, corruption and timeouts.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2830, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
