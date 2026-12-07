import DocKit

/// DocKit conversion of `OB-059` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-059 — A sample record's frame chain may start with the sampled instruction…", path: "tarwin/decisions/ob/ob-059-a-sample-record-s-frame-chain-may-start-4563f0af")
enum DecisionOB059ASampleRecordSFrameChain4563F0AF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A sample record's frame chain may start with the sampled instruction: `writePerformanceSample` and `writePerformanceSessionSample` take `sampledPC` (zero: none, as before), written first and counted within the chain's bound. `performanceSampleSource` (`TarwinCounterCalls`) gives the writer the backend, the capabilities it is checked against and the leading instruction for one delivered sample: the extension's name and the address it recorded, or, for a sample the counter's interrupt took, the frame-pointer (or shadow-stack) backend and the interrupted instruction.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.3 says records carry call chains; the chain of a sample starts at the sampled instruction, which the frame pointers alone do not give (they give return addresses), and which for a precise sample is not the interrupted one. The record's backend states how that one sample was taken, so a session the extension cannot serve is not written under its name.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 449, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
