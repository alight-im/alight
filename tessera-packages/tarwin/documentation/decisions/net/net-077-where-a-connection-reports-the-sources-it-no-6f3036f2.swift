import DocKit

/// DocKit conversion of `NET-077` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-077 — Where a connection reports the sources it no longer needs is a closure of its owner…", path: "tarwin/decisions/net/net-077-where-a-connection-reports-the-sources-it-no-6f3036f2")
enum DecisionNET077WhereAConnectionReportsTheSources6F3036F2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Where a connection reports the sources it no longer needs is a closure of its owner, given with the first range of a send (`enqueueReferencedOutput`, `writeReferenced`): the connection calls it with the source and whether every byte was acknowledged, once per source, when an acknowledgment finishes the source, when the stream gives its holds up, when a withdrawn source is adopted and when the connection itself ends with sources still held. The connection file names no sink object: the class `TcpReferenceSink` is the hosted form, owned by the worker and answered through the closure the worker passes, and the pump's array-taking surface is unchanged.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The sink was the one class left the connection stored, and a class cannot exist in the kernel profile (NET-036). A closure of the owner is how the listener already takes its cookie keys, its MPTCP key source and its session lookups: what reports belong to is decided by the composition, and the call carries exactly the one fact a release is. The report cannot be a value returned from the mutation, because releases happen inside acknowledgment and abandonment deep in the connection's input and close paths.
        """#)

        DocText("Rejected alternatives").docHeading(1).tocID("rejected-alternatives")

        DocMarkdown(#"""
        Keeping the class (not expressible in the profile). Returning released sources from each mutation (every caller would have to gather them through a dozen paths, and the deinit has no caller to return to). A ring the connection writes in place (the records of a finished source must outlive the hold, which the holds storage does not yet admit; converting the reporting path whole is the smaller first step and the ring can follow without a surface change).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1980, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
