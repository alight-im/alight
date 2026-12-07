import DocKit

/// DocKit conversion of `EX-155` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-155 — Object.waitAsync is a five-register synchronous submission (object, signals, options, port, key).", path: "tarwin/decisions/ex/ex-155-object-waitasync-is-a-five-register-synchronous-submission-02159d95")
enum DecisionEX155ObjectWaitasyncIsAFiveRegister02159D95 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `Object.waitAsync` is a five-register synchronous submission `(object, signals, options, port, key)`. Zero masks and unknown option values are InvalidArgument before the composition boundary; fixed observer or port reservation exhaustion is OutOfMemory. The composition resolves source Wait and destination-port Write authority and arms or rolls back the object-resident observer atomically, while an immediately satisfied level-triggered wait is still a successful submission.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera marks the call asynchronous because readiness arrives as a completion, but arming is bounded and its direct result is submission success or failure. The specification does not assign errors for a zero mask, unknown wait option or fixed-capacity exhaustion, nor the race boundary between handle resolution and observer publication. Failing malformed input before arming and making capacity exhaustion explicit avoid a wait that can never fire or a half-registered observer; atomic composition is required for the cancellation and peer-death rules to be exact.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 945, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
