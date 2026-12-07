import DocKit

/// DocKit conversion of `AH-005` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-005 — A waiting remote call (remoteCall(wait: true)) keeps running remote calls and…", path: "tarwin/decisions/ah/ah-005-a-waiting-remote-call-remotecall-wait-true-keeps-c31fd448")
enum DecisionAH005AWaitingRemoteCallRemotecallWaitC31FD448 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A waiting remote call (`remoteCall(wait: true)`) keeps running remote calls and non-maskable interrupts sent to the waiting CPU. Offline and stopped CPUs are skipped; a CPU going offline or being stopped first runs the calls already queued on it.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Two CPUs calling each other with interrupts masked would otherwise deadlock, and a CPU waiting on a call could not be stopped. A skipped CPU executes nothing the call could affect, and hosted translation caches are flushed when a CPU comes online or resumes from a stop.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2013, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
