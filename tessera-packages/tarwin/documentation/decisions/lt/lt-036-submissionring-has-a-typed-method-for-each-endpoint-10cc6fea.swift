import DocKit

/// DocKit conversion of `LT-036` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-036 — SubmissionRing has a typed method for each endpoint operation the kernel carries on a…", path: "tarwin/decisions/lt/lt-036-submissionring-has-a-typed-method-for-each-endpoint-10cc6fea")
enum DecisionLT036SubmissionringHasATypedMethodFor10CC6FEA {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `SubmissionRing` has a typed method for each endpoint operation the kernel carries on a port ring (NET-060): `endpointConnect`, `endpointSendTo` and `endpointReceiveFrom` join `endpointAccept`, `endpointSend`, `endpointReceive`, `endpointSendMany` and `endpointReceiveMany` (`libtessera/Sources/LibTesseraNative/Submissions.swift`). A record carries the call's words in order without the trailing port and key: connect two (endpoint, address), sendTo and receiveFrom five (endpoint, list, count, address, flags), which is the most a record holds without an A.3 block. The ring forms of `endpointConnect` and `endpointSendTo` take the address by pointer where the system-call forms take it by value: the caller keeps it valid and unchanged until the completion. They refuse what the system-call forms refuse before a trap (an empty list, a timed send without its time). `NetworkKernelTests` runs all eight through the kernel's ring reader, its interpreter and `EndpointRingCalls` over the loopback worker.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 21.2 has operations submitted through port rings, and the three were reachable only through the untyped `submit(call:…)`, which checks nothing. The kernel reads a ring operation's operands when the entering thread carries the parked work out, after the writer has returned, so a by-value address would be a pointer into a frame that no longer exists; the system call copies at entry and has no such window.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2208, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
