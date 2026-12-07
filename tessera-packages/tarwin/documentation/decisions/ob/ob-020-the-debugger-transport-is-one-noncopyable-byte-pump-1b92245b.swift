import DocKit

/// DocKit conversion of `OB-020` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-020 — The debugger transport is one noncopyable byte-pump owner shared by serial and network endpoints.", path: "tarwin/decisions/ob/ob-020-the-debugger-transport-is-one-noncopyable-byte-pump-1b92245b")
enum DecisionOB020TheDebuggerTransportIsOneNoncopyable1B92245B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The debugger transport is one noncopyable byte-pump owner shared by serial and network endpoints. Connection acceptance is a verified-debug/exclusive-transport operation that freezes all CPUs before any packet is honored; packet scratch is composition-owned fixed storage, malformed frames are negatively acknowledged without machine access, valid frames are acknowledged before dispatch, and detach resumes exactly once after its reply.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.5 requires the stub over the network or a serial line but does not choose a transport integration. Keeping framing and stop ownership transport-independent lets either endpoint carry the same protocol without allocating in the kernel debugger or duplicating divergent state machines. Negative acknowledgment before machine access prevents checksum or framing corruption from becoming a debugger operation, while detach ordering preserves the protocol reply without leaving CPUs stopped after the connection closes.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 410, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
