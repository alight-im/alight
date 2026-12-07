import DocKit

/// DocKit conversion of `NET-060` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-060 — Endpoint operations are carried on a port's submission ring by EndpointRingCalls…", path: "tarwin/decisions/net/net-060-endpoint-operations-are-carried-on-a-port-s-3e7082d9")
enum DecisionNET060EndpointOperationsAreCarriedOnA3E7082D9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Endpoint operations are carried on a port's submission ring by `EndpointRingCalls` (`tarwin-net/Sources/TarwinNet/EndpointRing.swift`), which conforms to `PortRingAsyncCallBackend`: `connect`, `accept`, `send`, `receive`, `sendTo`, `receiveFrom`, `sendMany` and `receiveMany`. A record's operands are the call's arguments without its last two (port, key): the port is the ring's own, the key the record's. The turn, which holds the handle table and the port, only reserves the completion (kind 7, owner the submitting process and handle name, attachment a ticket never used twice) and parks the work (`CompletionPort.deferWork`); whoever drains the port after the turn gives the work to `carryOut`, which runs `EndpointSyncCalls` itself with the ticket as its completion target, so rights, entitlement, decoding and every refusal are the system call's, and a refusal the call would return is the operation's completion. `cancel` withdraws an operation from the worker before Cancelled is reported; work cancelled while parked is never carried out; `portClosed` forgets a port's operations. Each operation is its own ordering source in the port (the ticket with the high bit set), so completions leave in the order operations complete. A record's deadline is not used: no endpoint call has one. A kernel supplies `EndpointRingContext` (visit a port by koid under its lock, wake it, the turn clock). Finding an operation costs the same however many are outstanding (`EndpointRingScaleTests`: 6.4 µs with 64 outstanding, 6.9 µs with 32,768, debug build); cancelling one the worker holds still costs the worker's own scan of its operations.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §21.2 says operations are submitted through port rings and §10.5 rule 3 that completions are written in completion order per object; an endpoint operation reads user memory, which may sleep, and nothing sleeps under a port's lock (the pattern of IP-076). Running the call's own code keeps one decoder and one set of refusals for both entries.
        """#)

        DocText("Rejected alternatives").docHeading(1).tocID("rejected-alternatives")

        DocMarkdown(#"""
        Decoding again in the backend (two decoders to keep equal); ordering by endpoint (a receive waiting for the peer would hold back the completion of every later send on that endpoint); resolving a port handle at completion as the system call does (the ring's port is already known and held by the reservation).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1963, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
