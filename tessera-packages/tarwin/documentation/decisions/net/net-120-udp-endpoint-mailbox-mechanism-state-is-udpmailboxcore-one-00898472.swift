import DocKit

/// DocKit conversion of `NET-120` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-120 — UDP endpoint mailbox mechanism state is UdpMailboxCore: one MessageRing, one…", path: "tarwin/decisions/net/net-120-udp-endpoint-mailbox-mechanism-state-is-udpmailboxcore-one-00898472")
enum DecisionNET120UdpEndpointMailboxMechanismStateIs00898472 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        UDP endpoint mailbox mechanism state is `UdpMailboxCore`: one `MessageRing`, one `DirectReceiveList`, one `DatagramEgressRing` and fixed multicast membership formatted in owner-supplied words, with receive payload, complete egress packet and MSG_MORE cork bytes in fixed owner memory. Direct fills carry only tokens and outcomes in the mechanism; the owner supplies the memory write when input selects a token. ReceiveBuffer and SendBuffer are budgets inside that memory rather than promises to grow it: configured pre-bind values size the hosted mailbox before binding, later mutation may shrink and grow inside it, and a live increase beyond it is refused when the option is set. Zero cork memory honestly makes corking unavailable. `UdpMailboxHosted.swift` keeps the endpoint object, array binding facade, direct-write closures and hosted packet copies outside the kernel profile.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        UDP mailbox state is endpoint admission evidence, not hosted object-graph storage that can grow after binding. Fixed owner memory makes buffer options exact, keeps process-memory writes outside the kernel mechanism and gives corked bytes the same explicit lifetime as complete packets; retaining the array facade only in hosted code preserves the existing worker surface without putting allocation in the profile. Tests: `UdpMailboxCore` suites and `check-kernel-profile.sh` on all three targets.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 119, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
