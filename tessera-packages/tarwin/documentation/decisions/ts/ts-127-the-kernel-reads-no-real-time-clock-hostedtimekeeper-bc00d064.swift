import DocKit

/// DocKit conversion of `TS-127` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-127 — The kernel reads no real-time clock.", path: "tarwin/decisions/ts/ts-127-the-kernel-reads-no-real-time-clock-hostedtimekeeper-bc00d064")
enum DecisionTS127TheKernelReadsNoRealTimeBC00D064 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The kernel reads no real-time clock. `HostedTimekeeper` (`tarwin-time/hosted/Sources/TarwinTimeHosted/Timekeeper.swift`) starts `Monotonic` and `Boot` at the calibrated counter with UTC absent; UTC appears when the holder of the `Clock` resource steps it (`update(_:authorizedBy:afterPublish:)`), which is where a time service that read the machine's real-time clock puts its reading. The same call refuses the sleep transitions; those are made only by `sleep(authorizedBy:park:afterWake:)` under the `Power` resource.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 17.1 says UTC is "set only by the time service through the `Clock` resource", stepped "only at boot or by explicit administrative action": a kernel that seeded UTC from a real-time clock would be a second setter, and the real-time clock's driver is a driver (section 19), not kernel code. An absent UTC is already a state `SystemClocks` and the time page have.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2464, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
