import DocKit

/// DocKit conversion of `EX-050` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-050 — Multi-subflow DSS checksum failure closes the affected subflow with a TCP RST carrying MP_FAIL.", path: "tarwin/decisions/ex/ex-050-multi-subflow-dss-checksum-failure-closes-the-affected-84a6274a")
enum DecisionEX050MultiSubflowDssChecksumFailureCloses84A6274A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Multi-subflow DSS checksum failure closes the affected subflow with a TCP RST carrying MP_FAIL. TcpConnection records the exact full 64-bit DSN of each failing segment; MpPipe queues that position through input and emits the reset before any later data service on the subflow. Emission backpressure retries without local teardown; successful emission closes locally even though the RST itself may be lost like any network packet.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        RFC 8684 §3.7 requires immediate subflow closure with MP_FAIL naming the start of the checksum-failing segment. Queueing through the pipe is necessary because input has no wire publication closure, while retry-before-teardown prevents queue backpressure from silently deleting the mandatory signal.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 741, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
