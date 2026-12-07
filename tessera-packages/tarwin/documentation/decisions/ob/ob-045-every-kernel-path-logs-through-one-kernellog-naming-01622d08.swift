import DocKit

/// DocKit conversion of `OB-045` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-045 — Every kernel path logs through one KernelLog, naming its CPU.", path: "tarwin/decisions/ob/ob-045-every-kernel-path-logs-through-one-kernellog-naming-01622d08")
enum DecisionOB045EveryKernelPathLogsThroughOne01622D08 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Every kernel path logs through one `KernelLog`, naming its CPU. There is one log ring for the machine, written by one CPU at a time through an atomic word that holds the writing CPU. An entry the log list disables is refused by one load and bit test of a published per-category-and-level word, before the clock is read, the message is built or the writer word is touched. A write that finds its own CPU already writing (an interrupt or a panic taken inside a write) is lost at once; a write that finds another CPU writing retries a bounded number of times and is then lost. Lost entries, like entries that find the ring full, are counted in the ring's lost-entry word. Installing a log list happens under the same writer word. `KernelLog.tailBytes` and `tailByte` read the newest records, oldest first, for the panic record's log tail whether or not the service took them.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.1 orders entries in one ring but kernel paths log from every CPU and from interrupt context. One ring keeps entries in the order they were written, which per-CPU rings would leave to the reader; a held writer word is at most one 288-byte copy long, so the bounded wait is short, and neither an interrupt nor a stopped CPU can make a logging path wait forever. The published word keeps the disabled site at the one comparison section 28.1 requires while the list itself changes under the writer.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 435, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
