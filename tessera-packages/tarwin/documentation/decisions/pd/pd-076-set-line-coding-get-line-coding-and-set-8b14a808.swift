import DocKit

/// DocKit conversion of `PD-076` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-076 — SET_LINE_CODING, GET_LINE_CODING and SET_CONTROL_LINE_STATE are sent whatever the ACM…", path: "tarwin/decisions/pd/pd-076-set-line-coding-get-line-coding-and-set-8b14a808")
enum DecisionPD076SetLineCodingGetLineCoding8B14A808 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        SET_LINE_CODING, GET_LINE_CODING and SET_CONTROL_LINE_STATE are sent whatever the ACM descriptor's capability bits say, and a stall is answered `unsupported`; SEND_BREAK is sent only when the descriptor declares it. A line coding no line has (zero rate, data bits outside 5 to 8, one and a half stop bits with other than 5 data bits, two with 5) is answered `invalid` without asking the device. Bring-up lowers both control lines, adopts the device's line coding when it gives a valid one, and raises nothing: the client decides when the terminal is ready.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Many devices carry line requests without declaring them, and a stall is harmless; a break on a device without one can hang it. Raising DTR resets many development boards, which must be the client's choice.
        """#)

        DocText("Specification references").docHeading(1).tocID("specification-references-1")

        DocMarkdown(#"""
        CDC PSTN 1.2 5.3.2, 6.3
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2572, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
