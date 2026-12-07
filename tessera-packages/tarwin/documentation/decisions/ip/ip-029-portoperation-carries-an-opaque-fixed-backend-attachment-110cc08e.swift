import DocKit

/// DocKit conversion of `IP-029` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-029 — PortOperation carries an opaque fixed backend attachment chosen at reservation and…", path: "tarwin/decisions/ip/ip-029-portoperation-carries-an-opaque-fixed-backend-attachment-110cc08e")
enum DecisionIP029PortoperationCarriesAnOpaqueFixedBackend110CC08E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `PortOperation` carries an opaque fixed backend attachment chosen at reservation and preserved whenever the port reconstructs the token. `SignalObservers` stores its observer-slot index there and keeps a doubly linked observer FIFO, so rearm, cancellation and port-close callbacks index the slot directly while still requiring exact token and port equality before removal.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Signal callbacks occur on the packet-consumption, cancellation and close hot paths. Searching the object's observer FIFO made each callback cost more as unrelated waits accumulated. The attachment is only a lookup hint inside kernel-owned fixed storage: the immutable index/serial token remains authoritative, so slot reuse or a stale callback cannot remove a newer observer.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1406, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
