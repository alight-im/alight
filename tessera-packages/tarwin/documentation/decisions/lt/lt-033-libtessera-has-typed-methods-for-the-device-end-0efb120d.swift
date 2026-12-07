import DocKit

/// DocKit conversion of `LT-033` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-033 — LibTessera has typed methods for the device end of a stream, the five train-private…", path: "tarwin/decisions/lt/lt-033-libtessera-has-typed-methods-for-the-device-end-0efb120d")
enum DecisionLT033LibtesseraHasTypedMethodsForThe0EFB120D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        LibTessera has typed methods for the device end of a stream, the five train-private calls of EX-156 to EX-161 (66304 to 66308): `streamCreate` (returning both ends as `StreamEnds`), `streamNext` (a `StreamDeviceEvent`: a slot with the client's packet, a state change, a flush request or a reconfiguration request with its descriptor; nil when there is none), `streamComplete` (status `delivered`, `overrun` or `underrun`), `streamLost(count:requeue:)` and `Stream.configure` as two methods, `streamConfigure` (accept, with the new ring) and `streamRefuse` (an error code). `streamInfo` reads `StreamInfo` from either end, and `Completion.streamSlot` and `streamPacket` read a `Stream.enqueue` completion, taking the slot from the error's detail when the completion failed. A ring whose length is not the descriptor's count, a loss report of nothing and a refusal with `Ok` are `InvalidArgument` before the kernel is entered. An event record of a kind or device class the library does not name is `Internal` from the kernel subsystem, never nil.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 10.1 accepts a system call only from LibTessera's code, so the Devices service and a driver's runtime reach their end of a stream only through it, as with the device bank (LT-030). The kernel reads `bufferCount` handle words from the address it is given, so a shorter array would have it read past the caller's; the other two refusals are ones the kernel would give from the words alone. `Stream.next` removes the event from the stream, so reporting an unreadable one as "none" would lose it silently. Accept and refuse take different arguments and one status word would let a caller pass a ring with an error.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2205, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
