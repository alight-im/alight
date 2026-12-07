import DocKit

/// DocKit conversion of `LD-123` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-123 — On the hosted machine a code page is paged in by HostedProtectedData.pageIn…", path: "tarwin/decisions/ld/ld-123-on-the-hosted-machine-a-code-page-is-74b74355")
enum DecisionLD123OnTheHostedMachineACode74B74355 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        On the hosted machine a code page is paged in by `HostedProtectedData.pageIn` (`tarwin-loader/hosted/TarwinLoaderProtected`): it reads the instance's protected record, verifies the frame on the calling CPU without holding the store lock, and takes the lock only to mark the instance `invalid`. A page-in from a thread that executes for no CPU of the machine is `notExecutable`. A CPU whose good page verified while another CPU was invalidating the instance still returns `prepared` for that page.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 25.3 rule 2 requires every page-in to verify and is silent on ordering between CPUs. Verification is the whole cost of a page-in, so holding the lock across it would serialize every code fault of the machine; the page that verified is genuine, and every later page-in reads the invalid record (test `testPageInsFromSeveralCPUsAgreeOnTheInstance`, benchmark `testPageInCostDoesNotGrowWithTheLoadedImages`).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2437, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
