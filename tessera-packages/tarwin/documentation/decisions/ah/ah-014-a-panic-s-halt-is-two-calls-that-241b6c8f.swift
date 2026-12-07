import DocKit

/// DocKit conversion of `AH-014` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-014 — A panic's halt is two calls that never wait: requestStop(excluding:) posts the stop as…", path: "tarwin/decisions/ah/ah-014-a-panic-s-halt-is-two-calls-that-241b6c8f")
enum DecisionAH014APanicSHaltIsTwo241B6C8F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A panic's halt is two calls that never wait: `requestStop(excluding:)` posts the stop as an ordinary interrupt to every other online CPU, `forceStop(_:)` posts it non-maskably to one. A CPU that has both pending stops once. The caller of `requestStop` becomes the machine's stopper exactly as with `stopOthers` (one stopper at a time, only it may force or release), and `releaseStopped` exists for the host test to continue after a halt that on hardware ends in a reset.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 30.1 only says a panic stops the other CPUs; the panic sequence escalates from a maskable stop to an NMI and polls in between, so the port must not block as `stopOthers` does.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2022, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
