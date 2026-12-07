import DocKit

/// DocKit conversion of `EX-133` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-133 — WaitQueueContext.monotonic is an @AnyContext requirement, and the wait providers hand…", path: "tarwin/decisions/ex/ex-133-waitqueuecontext-monotonic-is-an-anycontext-requirement-8f65d19a")
enum DecisionEX133WaitqueuecontextMonotonicIsAnAnycontextRequirement8F65D19A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `WaitQueueContext.monotonic` is an `@AnyContext` requirement, and the wait providers hand the queue its clock and word reads as closure literals, never as method references.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The wait queue reads the clock inside its critical section to decide a passed deadline, so EX-131's rule for callbacks under a queue lock applies to it. A method reference passed as a function value is a partial application: it hid the call from the context checker, and once the provider was specialized for a concrete context under `-no-allocations` it needed a heap box and failed to compile. The user-trap probe compiles the composed providers that way on the three ISAs, which is what showed it.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 923, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
