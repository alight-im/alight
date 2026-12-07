import DocKit

/// DocKit conversion of `IP-095` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-095 — The kernel's registry of the services it starts itself (§6.1) is BootServiceTable…", path: "tarwin/decisions/ip/ip-095-the-kernel-s-registry-of-the-services-it-d9a82ef0")
enum DecisionIP095TheKernelSRegistryOfTheD9A82EF0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The kernel's registry of the services it starts itself (§6.1) is `BootServiceTable` (`tarwin-ipc/services`): bounded fixed storage the composition pins at boot, with three embedded hash chains per slot — by exact service name, by bootstrap peer endpoint koid and by process koid — a free chain, and generation-checked withdrawal tokens. Registration is once per name forever (a restarted service is wired by init through channels it already holds, never through this table); `consumeEndpoint` retires the endpoint reverse lookup exactly once while the process registration stays live.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 6.1 has the kernel start the early processes and section 11.2 gives each a bootstrap channel, but nothing says how one kernel-started service reaches another before any user-space broker exists. Name registration with exact-match lookup is the smallest discovery mechanism that needs no broker; the embedded chains keep every operation constant time in unrelated services (the repository performance rule) with no allocation; consuming the endpoint exactly once is what keeps one bootstrap peer end from ever being written into two startup messages.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2972, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
