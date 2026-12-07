import DocKit

/// DocKit conversion of `OB-108` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-108 — pollDebugNetworkDeviceTransport is the bounded composition step between one…", path: "tarwin/decisions/ob/ob-108-polldebugnetworkdevicetransport-is-the-bounded-composition-001b3ef3")
enum DecisionOB108PolldebugnetworkdevicetransportIsTheBoundedComposition001B3EF3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `pollDebugNetworkDeviceTransport` is the bounded composition step between one `PolledNetworkDevice` and the network debugger: it copies at most one complete Ethernet frame into fixed caller scratch, runs the TCP endpoint and verified-debug byte pump, then polls retransmission and asynchronous output. Input is processed before retransmission so a waiting acknowledgement cannot be answered by a spurious resend. `machineStoppedDebugNetworkDeviceTransport` publishes the later synchronous all-CPU stop through the same device. A device-receive contradiction or any failed transmission discards the endpoint connection without attempting another wire write, closes the byte pump through its normal resume path and erases fixed output storage; `DebugNetworkEndpoint.discardConnection` exists only for this no-reset-can-be-emitted failure. The poll returns whether a protocol interrupt byte arrived, but stopping remains the architecture polling loop's operation.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        OB-107 made the device boundary fail closed, while OB-103's transport composition still required every caller to wire device reception, emission failure, retransmission order, asynchronous stop output and stream teardown by hand. A transmit frame cannot be rolled back once the endpoint has advanced sequence state, and a failed NIC cannot carry a trustworthy RST; the only canonical recovery is to abandon the byte stream and let a later connection start clean. Keeping the composition as free functions over separately pinned values preserves the Embedded Swift ownership model rather than inventing an allocating network object. The host evidence runs a verified-debug `g`, continue, interrupt and machine-stop exchange end to end through the virtio-net model, proves a deadline-simultaneous acknowledgement is not retransmitted, and proves a silent transmit resumes the machine exactly once with no partial reply emitted.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3100, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
