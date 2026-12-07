import DocKit

/// DocKit conversion of `PD-083` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-083 — UsbAudioFunction takes as a stream's endpoint kind the terminal at the far end of its…", path: "tarwin/decisions/pd/pd-083-usbaudiofunction-takes-as-a-stream-s-endpoint-kind-5ea9034b")
enum DecisionPD083UsbaudiofunctionTakesAsAStreamS5EA9034B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `UsbAudioFunction` takes as a stream's endpoint kind the terminal at the far end of its path through the AudioControl topology (from each non-USB output terminal upstream to the stream's USB input terminal for playback; from the stream's USB output terminal upstream to a non-USB input terminal for capture) and as its controls the first feature unit with a volume or mute met on that walk upstream, on the master channel when it has the control and on each channel that has it otherwise. Selector and mixer units are walked through by their first pin that reaches; they are not offered as controls. Descriptors that are malformed (a size past the end, two entities with one number, no header) give no function. `usbFunctionInterfaces` (PD-061) also gives an Audio 1.0 control interface the streaming interfaces its header collects, and reads a Union descriptor only under a communication interface, whose subtype number a feature unit shares.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        13.1 asks for the volume and mute "exposed by the hardware"; Audio 1.0 functions name their interfaces in the header (4.3.2) and usually carry no interface association, so without it the function driver's session could not reach its streams.
        """#)

        DocText("Specification references").docHeading(1).tocID("specification-references-1")

        DocMarkdown(#"""
        §19; DeviceKit.md 6.4, 10.2, 13.1; Audio 1.0 4.3.2
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2579, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
