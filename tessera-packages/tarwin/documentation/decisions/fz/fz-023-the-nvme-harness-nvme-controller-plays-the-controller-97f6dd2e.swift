import DocKit

/// DocKit conversion of `FZ-023` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "FZ-023 — The NVMe harness (nvme-controller) plays the controller against NVMeDriver with a model…", path: "tarwin/decisions/fz/fz-023-the-nvme-harness-nvme-controller-plays-the-controller-97f6dd2e")
enum DecisionFZ023TheNvmeHarnessNvmeControllerPlays97F6DD2E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The NVMe harness (`nvme-controller`) plays the controller against `NVMeDriver` with a model written from NVM Express Base 2.0 (registers 3.1.3, queues 3.3, PRPs 4.1.1, Identify 5.17) and the NVM Command Set 1.0, which is also the judge of every register, memory access and command the driver makes. A controller shape gets one of three verdicts. Unusable (must not be started): no NVM command set, a minimum page above 4 KiB, a queue of one entry or over `CAP.MQES`, doorbells outside the BAR, fatal status, never ready, entry sizes that exclude 64 and 16 bytes, no namespace, a namespace list that is not ascending or holds FFFFFFFFh, a selection the list does not hold, a capacity of zero or above the size, a format index above the format count, blocks under 512 bytes. Left to the driver (either answer accepted, an accepted one is held to every property): a version below 1.1, a controller found enabled, a queue above the driver's own limit, blocks above 4 KiB, metadata, protection information and extended LBA formats. Everything else is sound and must start. Requests are judged the same way: a record with a zero or outstanding identifier, another epoch, a range outside the capacity, a write to a read-only namespace, an operation not offered, or vectors that are empty, of another total size, outside the grants, read-only for a read or inside driver pages must never reach the device; a request over the transfer, discard, queue or list-page limits, with a misaligned first vector, vectors that meet inside a page or name a page twice, may be refused. A record with one flipped bit is the request it then states where the bit is in the identifier, epoch, block address or block count, and is left to the driver elsewhere, where the command is still held to the namespace and the grants. Lies are placed at completions by ordinal; once the controller has lied, lost requests and refusals are not counted, but a completion no controller can post (unknown identifier, other queue, head outside the queue, past the tail or behind the last report, a second completion of one command) must end what the client is given
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 25.2 and 30 put a device and a driver's client outside what the driver may trust, and section 34 asks for negative coverage; a driver that follows a controller's head or identifier without checking completes the wrong request or frees a list page a live command still uses, and one that trusts a client's vectors gives the device DMA into its own queues. A judge sharing the driver's reading would repeat its errors, and one stricter than the texts would report the driver's stated limits (`drivers/nvme/README.md`) as defects
        """#)

        DocText("Evidence references").docHeading(1).tocID("evidence-references-1")

        DocMarkdown(#"""
        `tarwin/conformance/fuzz/Sources/NvmeFuzz/`
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2425, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
