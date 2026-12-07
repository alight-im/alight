import DocKit

/// DocKit conversion of `IP-081` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-081 — Section 34.2 gates the \"IPC round trip (against futex, pipe and Unix-socket ping-pong)\"…", path: "tarwin/decisions/ip/ip-081-section-34-2-gates-the-ipc-round-trip-02b5bcb8")
enum DecisionIP081Section342GatesTheIpc02B5BCB8 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        Section 34.2 gates the "IPC round trip (against futex, pipe and Unix-socket ping-pong)" at ≤ Linux without saying what is exchanged or how one trial becomes a value. `TarwinIPCRoundTrip` (`tarwin-ipc/Sources/TarwinIPCRoundTrip/RoundTrip.swift`) and `tarwin-ipc/linux/ping-pong.c` are the two sides. Choices where the section is silent: (1) the message is the 64 bytes of section 16.4 rule 4 in both directions, on both systems; on Tarwin its first 24 bytes are the channel wire header, on Linux all 64 are body; (2) the server changes every body byte and the client checks every byte of each answer, so a round that returned the request or a stale answer is a failure, and a trial with any failure, no rounds or no measurable span has no value rather than a value over fewer rounds; (3) client and server are two processes pinned to one CPU, as rule 4 states; (4) a warm-up runs first, untimed and checked like the rest; the clock is read once before and once after the timed rounds, never inside them; (5) the value is span ÷ rounds in microseconds with six fractional digits (picoseconds, rounded down), which the acceptance adapter takes as unrounded text; (6) Tarwin's value for `ipc.pipe`, `ipc.unix-socket` and `ipc.futex` is the same `Channel.call`/`Service.reply` round trip, since that path is what RIDL services use (rule 5) where a Linux program would use any of the three; (7) the Linux futex workload is two shared words, each waited on and woken with `FUTEX_WAIT`/`FUTEX_WAKE`, with the message in shared memory, the cheapest of the three and so the hardest to meet.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2542, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
