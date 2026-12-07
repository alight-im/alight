import DocKit

/// DocKit conversion of `NET-119` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-119 — Raw and ICMP mailbox mechanism state is RawMailboxCore: its MessageRing formats in…", path: "tarwin/decisions/net/net-119-raw-and-icmp-mailbox-mechanism-state-is-rawmailboxcore-1e0368b0")
enum DecisionNET119RawAndIcmpMailboxMechanismState1E0368B0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Raw and ICMP mailbox mechanism state is `RawMailboxCore`: its `MessageRing` formats in owner-supplied word and byte memory fixed before the mailbox exists, with the array endpoint object and its allocation confined to `RawEndpointHosted.swift`. ReceiveBuffer is memory geometry as well as admission policy: a pre-bind value sizes the mailbox before binding, later mutation may shrink and grow inside that fixed memory, and a live increase beyond it is refused when the option is set rather than stored for admission to misreport.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A buffer option that outruns fixed memory would make later admission contradict the option the endpoint accepted. Treating the configured value as memory geometry before binding preserves exact socket behavior while removing hidden allocation from the kernel-profile mechanism. Tests: the raw/ICMP endpoint suites and `check-kernel-profile.sh` on all three targets.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 120, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
