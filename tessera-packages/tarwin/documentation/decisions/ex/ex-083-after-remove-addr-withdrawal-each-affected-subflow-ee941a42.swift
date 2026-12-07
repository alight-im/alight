import DocKit

/// DocKit conversion of `EX-083` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-083 — After REMOVE_ADDR withdrawal, each affected subflow receives up to three…", path: "tarwin/decisions/ex/ex-083-after-remove-addr-withdrawal-each-affected-subflow-ee941a42")
enum DecisionEX083AfterRemoveAddrWithdrawalEachAffectedEE941A42 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        After REMOVE_ADDR withdrawal, each affected subflow receives up to three validity-checked TCP probes with bounded backoff. If no acceptable peer segment arrives by the final probe deadline, the pipe sends an ordinary TCP RST before local cleanup, retrying publication without resetting state; valid peer activity before that publication cancels closure. This refines EX-081: isolated silence or invalid input never closes a path, but a completed unanswered probe exchange is the RFC 8684 no-keepalive-response case.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        RFC 8684 section 3.4.2 requires keepalive-style validation and says receipt with no keepalive response should trigger RSTs before local state cleanup. Making the reset retryable preserves the required wire signal under egress backpressure without closing a path that later proves live.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 775, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
