import DocKit

/// DocKit conversion of `EX-093` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-093 — Inbound infinite fallback signaled by an infinite mapping is connection-wide even when…", path: "tarwin/decisions/ex/ex-093-inbound-infinite-fallback-signaled-by-an-infinite-mapping-302da52e")
enum DecisionEX093InboundInfiniteFallbackSignaledByAn302DA52E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Inbound infinite fallback signaled by an infinite mapping is connection-wide even when several subflows are currently attached. The subflow carrying the infinite mapping survives; every other subflow leaves scheduling immediately, its unacknowledged connection data returns to the survivor's schedulable set, and its service point owes a retryable plain TCP RST. The reset is plain because the fallback ends MPTCP signaling rather than diagnosing an error on the terminated path.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        RFC 8684 section 3.7 says that after fallback only one subflow can send data and in practice all MPTCP subflows except one must be terminated. It does not assign an MP_TCPRST reason to that required termination, so inventing one would misstate the wire cause; ordinary TCP teardown is the narrowest signal that completes the required single-path state. An MP_FAIL on a failing subflow in multi-subflow operation remains that subflow’s failure signal rather than proof of connection-wide infinite fallback.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 785, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
