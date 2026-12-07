import DocKit

/// DocKit conversion of `EX-039` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-039 — Endpoint Linger is a u32 stream close deadline in seconds, default zero.", path: "tarwin/decisions/ex/ex-039-endpoint-linger-is-a-u32-stream-close-deadline-20e0653c")
enum DecisionEX039EndpointLingerIsAU32Stream20E0653C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Endpoint Linger is a u32 stream close deadline in seconds, default zero. Endpoint object destruction is close: datagram mailboxes and listeners die with the object, while a stream becomes endpoint-independent and starts a graceful write close after already accepted bytes drain. Zero means ordinary TCP timers own that orphan. A positive deadline aborts a still-undrained orphan with one best-effort RST and removes it when the deadline expires; entering FIN-WAIT-2 or TIME-WAIT counts as successful local drain, so neither the peer close nor the quiet interval is aborted. Linger is stream-only and datagram endpoints reject it.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera §15.2/§15.3 fixes only the u32 shape, not units or how close applies to object destruction. Socket convention supplies seconds and graceful-before-abort semantics; because the spec's single u32 cannot carry POSIX's separate enable flag and zero-timeout abort case, the scalar value is a timeout where zero selects the default. Endpoint-independent close is required because destruction cannot block and in-flight TCP state must not keep user-visible object ownership.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 721, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
