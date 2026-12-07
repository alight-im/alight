import DocKit

/// DocKit conversion of `VM-048` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-048 — \"NAT by default\" (§24.3) on a host where tvmm is an ordinary process is a NAT inside…", path: "tarwin/decisions/vm/vm-048-nat-by-default-24-3-on-a-host-9c46f636")
enum DecisionVM048NatByDefault243On9C46F636 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        "NAT by default" (§24.3) on a host where tvmm is an ordinary process is a NAT inside tvmm: the guest's frames end in an engine (`TvmmNat`, `tvmm/Sources/TVMM/Nat.swift`, `NatStream.swift`) that speaks for the rest of the network and continues each flow on an unprivileged host socket, so no host interface, route or privilege is needed and the guest appears to the network as the tvmm process. The spec fixes no addressing; the link is 10.0.2.0/24 with the router at .2, a name server at .3 and the guest at .15, all configurable (`TvmmNatConfiguration`), and the guest is told them by DHCP (one address, a lease that does not end; a request for any other address is refused). ARP is answered for the router and name server only. TCP is terminated in the engine: a connection is answered once the host's connect stands (a refusal becomes a reset), each direction holds at most 256 KiB for a slow reader and the advertised window is what is free, so the guest's sender and the host's are each held to the other's pace; loss toward the guest is repaired by go-back-N on three repeated acknowledgments or a timer that doubles from one second and resets the connection after eight tries; out-of-order segments from the guest are not kept. UDP is one host socket per guest port (any peer may answer it), with the quietest flow given up when `datagramLimit` flows exist; echo requests to the router and name server are answered by the engine, others go through the host's unprivileged echo socket where the host allows one. The link carries IPv4 only (IPv6 frames are dropped, so a guest gets no IPv6 address), fragments from the guest are dropped, and packets larger than the link toward the guest are fragmented. The name server's address leads to the host's first IPv4 resolver (`/etc/resolv.conf`) for port 53 over UDP and TCP and to nothing else of that host, which is often this one; the router's address leads to the host's loopback only when the embedder sets `hostLoopback` (off for `tvmm run`: a guest has no claim on what the host serves itself); the link's own network, multicast and loopback destinations lead nowhere. The engine runs on the machine lane; `NatSockets` (`tvmm/Sources/TVMMLinux/NatLink.swift`) gives it nonblocking sockets and one epoll thread, and it is told of time only while a stream waits for an acknowledgment. Costs do not grow with the number of flows: lookups are by key, the ready ring holds only streams with something to send, and the timer visits only streams awaiting acknowledgment. The device (`HostMachine`, slot 31) has one queue pair, because Linux takes more only over a control queue the model does not have yet, and offers checksum and TSO4 toward the host. A snapshot carries the device's queues (`NetBackend.stoppedState`) and none of the NAT's flows: after a restore the guest keeps its lease and its connections are reset by a NAT that does not know them, as when a router restarts. `tvmm run --net tap` on the KVM backend is refused: there is no bridged attachment there yet.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §24.3
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1913, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
