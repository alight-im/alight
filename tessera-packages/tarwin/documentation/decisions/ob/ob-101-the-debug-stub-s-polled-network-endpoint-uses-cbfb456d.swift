import DocKit

/// DocKit conversion of `OB-101` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-101 — The debug stub's polled network endpoint uses canonical Ethernet II, unfragmented IPv4…", path: "tarwin/decisions/ob/ob-101-the-debug-stub-s-polled-network-endpoint-uses-cbfb456d")
enum DecisionOB101TheDebugStubSPolledNetworkCBFB456D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The debug stub's polled network endpoint uses canonical Ethernet II, unfragmented IPv4 and TCP wire forms implemented inside `tarwin-trace`: VLAN encapsulation, IPv4 fragments/reassembly and TCP options the endpoint does not negotiate are refused rather than interpreted. ARP is exactly the fixed Ethernet/IPv4 packet shape, with Ethernet minimum-frame padding ignored outside the message. Every received IPv4 header and TCP segment is checksummed before any field is trusted, and emitted IPv4/TCP headers carry correct checksums; the TCP all-ones spelling is used when the one's-complement checksum is negative zero.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.5 requires a serial or network transport but does not define its network wire. Reusing the process network stack is impossible while the debugger has stopped all CPUs, so the debug image needs a small polled transport of its own. Canonical refusal of fragmentation and unnegotiated options keeps the stopped-machine parser bounded and small; validating checksums before use prevents link corruption from becoming debugger commands or memory writes. These wire readers and writers are the transport's first layer, not a claim that the TCP endpoint itself is complete.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3078, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
