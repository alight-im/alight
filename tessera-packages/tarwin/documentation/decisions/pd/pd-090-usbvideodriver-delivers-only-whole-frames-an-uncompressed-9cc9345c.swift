import DocKit

/// DocKit conversion of `PD-090` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-090 — UsbVideoDriver delivers only whole frames: an uncompressed frame that has exactly the…", path: "tarwin/decisions/pd/pd-090-usbvideodriver-delivers-only-whole-frames-an-uncompressed-9cc9345c")
enum DecisionPD090UsbvideodriverDeliversOnlyWholeFramesAn9CC9345C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        `UsbVideoDriver` delivers only whole frames: an uncompressed frame that has exactly the bytes of its format, an MJPEG frame that begins with a start-of-image marker and ended with the end-of-frame bit or the next frame's identifier. A frame that lost a payload, carried the error bit, overran its slot or came short is dropped and counted, and assembly goes on at the next change of frame identifier. A frame is stamped with the monotonic time of the completion that carried its first payload (the controller's frame counter carried to the monotonic clock), not with the payload header's PTS. Over isochronous endpoints the driver selects the smallest alternate setting whose payload carries `dwMaxPayloadTransferSize`; a stream stops by selecting setting zero, a bulk stream by cancelling its transfers, the endpoint not having halted.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2586, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
