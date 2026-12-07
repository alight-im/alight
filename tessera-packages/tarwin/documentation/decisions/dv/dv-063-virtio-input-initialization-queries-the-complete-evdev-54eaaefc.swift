import DocKit

/// DocKit conversion of `DV-063` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-063 — Virtio-input initialization queries the complete evdev event-type space 0...0x1f…", path: "tarwin/decisions/dv/dv-063-virtio-input-initialization-queries-the-complete-evdev-54eaaefc")
enum DecisionDV063VirtioInputInitializationQueriesTheComplete54EAAEFC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Virtio-input initialization queries the complete evdev event-type space 0...0x1f because virtio-input mirrors evdev but does not itself enumerate the valid type assignments. Bitmap bit n is bit `n % 8` of byte `n / 8`. Empty or all-zero event bitmaps are unsupported types; a nonzero bitmap is preserved byte-for-byte. Discovery queries ABS_INFO for every advertised EV_ABS axis in ascending order, requires that exact record to exist, rejects an axis above the u8 subselection range, and treats wrong nonzero typed sizes or invalid identity UTF-8 as malformed device evidence that fails the whole inventory rather than as absent optional metadata. The older single-item convenience interface may continue to represent absent strings/bitmaps as empty values, but the discovery boundary keeps absent and malformed evidence distinct.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The virtio-input specification requires the device to be queried for supported event types and codes but does not state the upper type bound, bitmap bit order, or how a driver treats inconsistent or malformed capability evidence. The type bound and bit order are fixed by the evdev interface virtio-input explicitly mirrors. Fail-closed discovery is required because partial capabilities can make the input service invent or lose device behavior; exact absence distinction is required because the specification uses size zero for unsupported items while malformed nonzero bytes are device corruption, not an optional absence.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1171, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
