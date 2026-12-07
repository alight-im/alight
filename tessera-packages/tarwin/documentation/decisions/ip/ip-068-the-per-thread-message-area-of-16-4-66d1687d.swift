import DocKit

/// DocKit conversion of `IP-068` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-068 — The per-thread message area of §16.4 rule 3 is kernel memory: KernelServiceAreas holds…", path: "tarwin/decisions/ip/ip-068-the-per-thread-message-area-of-16-4-66d1687d")
enum DecisionIP068ThePerThreadMessageAreaOf66D1687D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The per-thread message area of §16.4 rule 3 is kernel memory: `KernelServiceAreas` holds 128 bytes, 4 handle names and a size per thread slot. A direct delivery writes into the destination thread's area while that thread is switched out; the thread copies it to its user buffer when it runs again, in its own address space. A blocked receiver's capacity limits what is delivered directly; what does not fit takes the channel path.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The sender runs in its own address space and cannot write the receiver's user memory; one copy in and one out of a fixed per-thread area is "no copy through kernel buffers" in the sense of the channel queue (no message buffer is allocated or queued) and needs no page pinning across a switch.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1798, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
