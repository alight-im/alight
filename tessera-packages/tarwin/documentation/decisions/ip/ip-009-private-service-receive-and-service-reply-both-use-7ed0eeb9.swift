import DocKit

/// DocKit conversion of `IP-009` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-009 — Private Service.receive and Service.reply both use six-word syscall shapes and name the…", path: "tarwin/decisions/ip/ip-009-private-service-receive-and-service-reply-both-use-7ed0eeb9")
enum DecisionIP009PrivateServiceReceiveAndServiceReply7ED0EEB9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Private `Service.receive` and `Service.reply` both use six-word syscall shapes and name the bound server channel endpoint, never the kernel-private Service object. Receive is `(channel, request, requestCapacity, requestHandles, requestHandleCapacity, deadline)` and returns `first = transaction`, `second = (bytes << 32) | handles`; reply is `(channel, transaction, response, responseCount, responseHandles, responseHandleCount)`. Reply messages must carry the 24-byte service wire header, while capacities are bounded by the channel maxima of 64 KiB and 64 handles. The providers authorize the channel before validating user ranges; composition owns pinning, direct/queued selection and cancellation.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 16.4 requires Service objects and the private syscall bank already assigns receive and reply numbers, but neither specification fixes their register shape or how user code names a private Service object. Naming the transport endpoint preserves IP-006's split between scheduler identity and transport authority without inventing a public service creation call. Packing byte and handle counts keeps transaction a full 64-bit value; enforcing the wire header at the syscall boundary preserves the service-message invariant while leaving exactly-once donation and fallback semantics in the IPC implementation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 685, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
