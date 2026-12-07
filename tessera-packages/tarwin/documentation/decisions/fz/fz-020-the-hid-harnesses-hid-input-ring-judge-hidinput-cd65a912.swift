import DocKit

/// DocKit conversion of `FZ-020` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "FZ-020 — The HID harnesses (hid, input-ring) judge HIDInput with a reader of their own that…", path: "tarwin/decisions/fz/fz-020-the-hid-harnesses-hid-input-ring-judge-hidinput-cd65a912")
enum DecisionFZ020TheHidHarnessesHidInputRingCD65A912 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The HID harnesses (`hid`, `input-ring`) judge `HIDInput` with a reader of their own that gives one of three verdicts. Sound: only constructs HID 1.11 section 6.2.2 defines completely, so the package must accept and agree field for field. Malformed: an item cut short, a main item without Report Size or Report Count, Report ID 0 or above 255, some reports with an ID and some without, a Pop on an empty stack, an End Collection with nothing open, a collection left open; the package must refuse. Undecided: everything the class definition leaves to the host or that only a limit decides (a main item outside an application collection, zero-sized fields, elements wider than the package reads, an empty logical range, more than one usage range on an item, more than one usage naming a collection, reserved tags and types, delimiters, sizes at a limit); there only the invariants of an accepted descriptor are checked. Usages are held in declaration order, single usages and ranges mixed. Ring records are judged against a model in which a report exists only as a whole run: first to last, one device, one kind, one sequence number, offsets contiguous, lengths adding up, no reserved bit; anything else discards the open run and marks the next report lost. The device transport answers from input bytes and may fail, return another report or a different length.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 25.2 asks that descriptors and reports from a device be treated as hostile; a keyboard or touchpad is the most reachable such device. A model that guessed at host-defined behavior would report differences that are not defects, and one that only checked crashes would miss a field read from the wrong bits. Declaration order is HID 1.11 section 6.2.2.8.
        """#)

        DocText("Evidence references").docHeading(1).tocID("evidence-references-1")

        DocMarkdown(#"""
        `conformance/fuzz/Sources/InputFuzz/`
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2422, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
