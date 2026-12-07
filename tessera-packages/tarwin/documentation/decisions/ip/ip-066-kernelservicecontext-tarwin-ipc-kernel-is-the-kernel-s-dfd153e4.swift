import DocKit

/// DocKit conversion of `IP-066` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-066 — KernelServiceContext (tarwin-ipc/kernel) is the kernel's context for blocking…", path: "tarwin/decisions/ip/ip-066-kernelservicecontext-tarwin-ipc-kernel-is-the-kernel-s-dfd153e4")
enum DecisionIP066KernelservicecontextTarwinIpcKernelIsTheDFD153E4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `KernelServiceContext` (`tarwin-ipc/kernel`) is the kernel's context for blocking `Channel.call`, `Service.receive` and `Service.reply` over `KernelServiceSpace`, and also the context a kernel with synchronous calls gives the channel create/write/receive and handle providers: its settling passes `KernelServiceSpace.endpointClosed` as the `closed:` callback, so closing an end by any call tears down the services bound to it (§16.5). `KernelChannelContext` alone remains for a kernel without services. The context never locks a second process's table (IP-065).
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The two contexts settle the same closed channels; if the channel context settled first the service teardown would be lost. One context that settles everything makes that impossible to compose wrongly.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1796, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
