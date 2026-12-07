import DocKit

/// DocKit conversion of `PW-031` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-031 — The suspend-resume cycles of the Power suite are run by the kernel's own runner on the device under test.", path: "tarwin/decisions/pw/pw-031-the-suspend-resume-cycles-of-the-power-suite-c1bc472a")
enum DecisionPW031TheSuspendResumeCyclesOfTheC1BC472A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The suspend-resume cycles of the Power suite are run by the kernel's own runner on the device under test. Each cycle registers a self-wake alarm (one-shot for suspend-to-idle, periodic for connected standby), admits and suspends through the normal path, and counts as successful only if it finished by the wake timer, resumed no earlier than the alarm's deadline and no later than a lab-supplied bound after the alarm's window, the Boot clock did not go backwards, as many devices were resumed as were suspended, and the alarm was still registered and due. Any other cycle counts as failed and the run continues; a recovery that does not finish within the lab-supplied number of attempts stops the run. The sleep interval, tolerance, resume bound and recovery attempts have no kernel default.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §34.1 requires 10,000 suspend-resume cycles per reference device but does not say what makes a cycle count. A cycle that woke for the wrong reason, early, late or with a device left down is not evidence that suspend works, so each is counted against the run; continuing after a failed cycle gives the lab the full failure count, while stopping on a stuck recovery avoids suspending a machine whose devices are not all back. Using the real admission and suspend path makes the suite measure the code that ships.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1815, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
