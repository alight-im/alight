import DocKit

/// DocKit conversion of `IP-012` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-012 — Service objects are minted and indexed by fixed ServiceBindingTable storage: one…", path: "tarwin/decisions/ip/ip-012-service-objects-are-minted-and-indexed-by-fixed-b33afb00")
enum DecisionIP012ServiceObjectsAreMintedAndIndexedB33AFB00 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Service objects are minted and indexed by fixed `ServiceBindingTable` storage: one zero-right private object per channel endpoint, created lazily by composition when the endpoint first needs Service.receive or the Channel.call fast path. The table owns the sole kernel reference; lookup is by the boot-unique endpoint koid and exact pair/end, independent services may occupy opposite ends of a duplex channel, and unbinding is allowed only after waiters and active donations are withdrawn at channel-pair teardown.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 16.4 requires a Service object bound to the server end but does not specify creation or lifetime. Lazy private binding avoids a new user capability or public syscall; fixed storage preserves bounded kernel memory, and sole-reference destruction after cancellation keeps borrowed ServiceEnd witnesses from outliving the transport binding.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 688, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
