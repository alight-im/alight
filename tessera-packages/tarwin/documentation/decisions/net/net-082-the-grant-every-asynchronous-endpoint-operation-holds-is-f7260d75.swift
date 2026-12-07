import DocKit

/// DocKit conversion of `NET-082` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-082 — The grant every asynchronous endpoint operation holds is EndpointGrant…", path: "tarwin/decisions/net/net-082-the-grant-every-asynchronous-endpoint-operation-holds-is-f7260d75")
enum DecisionNET082TheGrantEveryAsynchronousEndpointOperationF7260D75 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The grant every asynchronous endpoint operation holds is `EndpointGrant` (`tarwin-net/Sources/TarwinNet/EndpointGrant.swift`, compiled by `check-kernel-profile.sh`): a noncopyable value generic over its payload, pairing the pinned endpoint object with the port's I/O reservation, finishing exactly once — completion drops the credit, releases the pins and retires the object in that order, and withdrawal is the same finish with a Cancelled packet. It names no collection, no class and no concrete endpoint kind: the payload is the generic argument, and the hosted conformances (`TcpAcceptedStream`, beside its class in `TcpService.swift`; the mailboxes beside themselves) are what bind it to the unconverted object model. Behavior is unchanged; the existing operation suites (`EndpointAcceptTests`, `NetWorkerDatagramTests`, `EndpointManyProviderTests`) exercise acquisition, completion, cancellation and port-close withdrawal through it.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §21.2 carries endpoint operations through port rings, and the kernel profile (AC-008, NET-036) allows no class. The grant was already allocation-free mechanism but could not compile in the profile while its file named the hosted stream class; the conformance is a fact of the class, not of the grant, so it belongs beside the class.
        """#)

        DocText("Rejected alternatives").docHeading(1).tocID("rejected-alternatives")

        DocMarkdown(#"""
        Keep the conformance in the grant's file (not expressible in the profile, and nothing is gained: the grant never uses the concrete type). Make the grant generic in spirit but duplicate it per payload kind (three copies of one ownership discipline). Typeerase the payload behind a class box (an allocation and a class per operation, against the profile).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1985, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
