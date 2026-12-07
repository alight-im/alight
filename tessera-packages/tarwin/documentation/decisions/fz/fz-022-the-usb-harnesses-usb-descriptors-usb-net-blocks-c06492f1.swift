import DocKit

/// DocKit conversion of `FZ-022` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "FZ-022 — The USB harnesses (usb-descriptors, usb-net-blocks, usb-storage) judge with their own…", path: "tarwin/decisions/fz/fz-022-the-usb-harnesses-usb-descriptors-usb-net-blocks-c06492f1")
enum DecisionFZ022TheUsbHarnessesUsbDescriptorsUsbC06492F1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The USB harnesses (`usb-descriptors`, `usb-net-blocks`, `usb-storage`) judge with their own readers of USB 2.0 and 3.2 chapter 9, CDC 1.2, NCM 1.0 and Bulk-Only Transport 1.0, each giving one of three verdicts. Where the texts leave a host a choice the harness accepts either answer and only checks what was accepted: a device release below its speed, an interface descriptor longer than nine bytes, a companion at a USB 2 speed or without an endpoint, a configuration with no interface, reserved attribute bits, interface numbers out of order, a missing default setting and an endpoint whose packet size or interval its speed does not allow; for transfer blocks a misaligned or overlapping table, half a terminator, a frame shorter than an Ethernet header and one over the frame limit; a `GET_NTB_PARAMETERS` answer whose length field is above 28. The storage device is a scripted Bulk-Only SCSI disk that lies at transport calls chosen by ordinal. After a transport error, an invalid status wrapper, a phase-error status, a stalled command wrapper or a status wrapper stalled twice the harness requires reset recovery (class reset, then both halts cleared) before the next command wrapper, and a request that ended in any of these is never counted as done. A request of more than 128 KiB, which a driver may bound by its transfer limit, may be refused as long as it does not reach the device
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 25.2 puts a USB device outside the trusted base and section 34 asks for negative coverage of every such surface; a judge that shared the packages' parsing would repeat their errors, and one stricter than the texts would report choices as defects. Bulk-Only Transport 5.3.3 and 6.6.1 make reset recovery the only way back to a known command state, so a driver that skips it can pair a status with the wrong command
        """#)

        DocText("Evidence references").docHeading(1).tocID("evidence-references-1")

        DocMarkdown(#"""
        `tarwin/conformance/fuzz/Sources/UsbFuzz/`
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2424, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
