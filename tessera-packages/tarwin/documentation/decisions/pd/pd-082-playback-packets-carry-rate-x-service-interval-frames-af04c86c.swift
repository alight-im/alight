import DocKit

/// DocKit conversion of `PD-082` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-082 — Playback packets carry rate x service interval frames with the fraction carried in 16.16 to the next packet.", path: "tarwin/decisions/pd/pd-082-playback-packets-carry-rate-x-service-interval-frames-af04c86c")
enum DecisionPD082PlaybackPacketsCarryRateXServiceAF04C86C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Playback packets carry `rate x service interval` frames with the fraction carried in 16.16 to the next packet. On an asynchronous endpoint with a feedback endpoint the driver keeps two one-packet transfers on it and uses the last value (three bytes 10.14 frames a frame, four bytes 16.16 frames a microframe) scaled to the service interval, ignoring values further than an eighth from the nominal rate. Capture asks for the endpoint's full payload each interval and takes whole frames of what came. Implicit feedback is not written. Revision 2 streams on one clock source run at one rate: configure answers `busy` when another configured stream holds the clock at a different rate, and sets the clock otherwise; a clock whose frequency control is not programmable offers the one rate it reports. Revision 1 sets the endpoint's sampling frequency after selecting the setting when the endpoint has that control.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        USB 2.0 5.12.4 leaves the host's packet sizing to it within one frame of the rate; Audio 2.0 5.2.5.1.1 gives one frequency per clock source.
        """#)

        DocText("Specification references").docHeading(1).tocID("specification-references")

        DocMarkdown(#"""
        DeviceKit.md 6.4, 10.2; USB 2.0 5.12.4; Audio 1.0 5.2.3.2.3.1; Audio 2.0 5.2.5.1
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2578, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
