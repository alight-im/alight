import DocKit

/// DocKit conversion of `IP-082` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-082 — Section 16.4 gives a server Service.receive and Service.reply and no call that does…", path: "tarwin/decisions/ip/ip-082-section-16-4-gives-a-server-service-receive-9602c1fc")
enum DecisionIP082Section164GivesAServer9602C1FC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        Section 16.4 gives a server `Service.receive` and `Service.reply` and no call that does both, so after a reply switches back to the caller the server must run once more only to wait again; a caller that outranks the server finds it not waiting and its call takes the queued path. `Service.reply` (private call 65546) has a waiting form, selected by bit 63 of its sixth word, that replies and waits for the next request in one system call (`ServiceReplyWait` in `tarwin-ipc/Sources/TarwinIPCObservers/ServiceCalls.swift`). Choices: (1) no new call number: the fourth word is response byte count in the low half and request byte capacity in the high half, the sixth is the flag, request handle capacity in bits 32–62 and response handle count in the low half; the request is written into the buffers the response was read from; (2) the wait has no deadline, as a server loop has none; a server that needs one uses the two calls; (3) the call fails, with the ordinary status, only when nothing was replied; once the reply is accepted the call succeeds, returning the transaction and packed sizes like `Service.receive`, or transaction 0 with the wait's error code in the low half of the second word and its detail above it, so a server never repeats a reply that went out; (4) the name needs write and read rights, both checked before anything is replied; (5) below the call, `DirectSwitchCPU.replyAndWait` lets a scheduler publish the reply, switch to the caller and leave the server parked as a receiver of the same service in one step, so the next call switches to it without the server having run; the server is left parked only when the call was a direct one on this CPU, nothing is queued toward its end, it holds no retained request, and a waiter slot and the parking directory have room; in every other case, and on a scheduler that has only the default (reply, server left schedulable), the same system call replies and then receives as the two calls would.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2543, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
