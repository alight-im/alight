import DocKit

/// DocKit conversion of `LT-024` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-024 — SendFlags.transmitTime is bit 2 of the send flags, and TransmitTime is the eight-byte…", path: "tarwin/decisions/lt/lt-024-sendflags-transmittime-is-bit-2-of-the-send-b4f3af70")
enum DecisionLT024SendflagsTransmittimeIsBit2OfB4F3AF70 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `SendFlags.transmitTime` is bit 2 of the send flags, and `TransmitTime` is the eight-byte value (little-endian nanoseconds on the Monotonic clock) that the first buffer of a timed datagram names. `endpointSend`, `endpointSendTo` and `endpointSendMany`, by call and through the submission ring, refuse the flag before entering the kernel when it is combined with `More` or when a message's first buffer is not exactly a `TransmitTime`; for a batch the call's flags apply to every message, so each message is checked. Without the flag no record is read.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 21.5 has QUIC in user space pace through a per-packet transmit time, and LibTessera.md section 15 gives `SendFlags` only `Push` and `More` and no record a field for a time (spec-audit open question 16). The kernel carries it as NET-047 defines; LibTessera names that bit and that value so a caller does not build either by hand, and adds nothing to any record layout. The local refusals are the ones NET-047 makes invalid arguments and that the library can decide from the caller's own memory; the horizon and the endpoint's protocol stay the kernel's to judge.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2196, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
