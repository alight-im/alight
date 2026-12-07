import DocKit

/// DocKit conversion of `LT-043` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-043 — The waiting form of Service.reply (IP-082: bit 63 of the sixth word, the reply's counts…", path: "tarwin/decisions/lt/lt-043-the-waiting-form-of-service-reply-ip-082-a77031c5")
enum DecisionLT043TheWaitingFormOfServiceReplyA77031C5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The waiting form of `Service.reply` (IP-082: bit 63 of the sixth word, the reply's counts in the low halves of the fourth and sixth words and the buffers' room for the next request above them) is `serviceReplyAndReceive(_:transaction:message:responseBytes:handles:responseHandles:)`. It takes one byte buffer and one handle buffer, which are both the reply (their first `responseBytes` bytes and `responseHandles` handles) and the room for the next request, as the kernel reads and writes the same addresses. It makes the checks of `serviceReply` before entering (a transaction, a response header carrying it, counts inside the buffers and the message limits) and offers the kernel the buffers' size capped at the message limits. It throws only when nothing was replied; once the reply is accepted it returns `ServiceNext`: `.request` with the next call, or `.ended` with the error the wait ended with (`peerClosed`, `bufferTooSmall` with the needed bytes), built from the code and detail in the second result word under the kernel subsystem. The method takes no deadline because the call has none. The synchronous calls are tested on `KernelServiceContext` with `BootstrapCPU` scheduling host threads (`ServiceKernelTests`); the scripted channel of `BlockingCallTests` remains for a reply left queued and for a reply that is not the response to its request.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 31 requires a typed call for every kernel operation and section 16.4 a server loop without a second entry per call; the kernel's waiting reply had no LibTessera method. One buffer pair mirrors the wire: two pairs would let a caller pass different addresses the kernel cannot honor. An accepted reply whose wait ended must not look like a failed reply, or a server would answer the same call twice; a thrown error keeps the meaning it has for `serviceReply` (nothing was sent) and the ended wait is a value.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2215, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
