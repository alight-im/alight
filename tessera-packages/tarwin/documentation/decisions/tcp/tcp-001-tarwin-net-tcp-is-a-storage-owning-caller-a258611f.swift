import DocKit

/// DocKit conversion of `TCP-001` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TCP-001 — tarwin-net/tcp is a storage-owning, caller-driven TCP core rather than a socket task…", path: "tarwin/decisions/tcp/tcp-001-tarwin-net-tcp-is-a-storage-owning-caller-a258611f")
enum DecisionTCP001TarwinNetTcpIsAStorageA258611F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `tarwin-net/tcp` is a storage-owning, caller-driven TCP core rather than a socket task: applications and the network composition pin send/receive/flight storage, input and output are synchronous, pacing is exposed as `notBefore`, and timers are interrogated and expired by the caller. TCP retransmission uses one sequence-ordered flight record per original contiguous send, with retransmission represented by timing/state on that record rather than overlapping sequence entries; partial ACK or SACK overlap therefore advances or splits accounting conservatively instead of duplicating sequence ownership. TIME-WAIT is armed when the state is entered, at two times the configured maximum segment lifetime.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin section 21.1 names RFC 9293, SACK, timestamps, window scaling, RACK-TLP, accurate ECN/L4S, BBRv3 and CUBIC but leaves the execution and storage shape unspecified. A caller-driven core keeps the transport composable with kernel packet queues and embedded execution, and sequence-unique flight ownership is required for exact RACK delivery ordering without allocation or unbounded retransmission fragmentation. Tests: `TcpFoundationTests`, `TcpControlTests` and `TcpConnectionLifecycleTests` in `tarwin-net/tcp`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3027, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
