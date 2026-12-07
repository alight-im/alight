import DocKit

/// DocKit conversion of `KC-021` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "KC-021 — Under TARWIN-K0001 an @AnyContext function may call: an @AnyContext function; a Swift…", path: "tarwin/decisions/kc/kc-021-under-tarwin-k0001-an-anycontext-function-may-call-d926041b")
enum DecisionKC021UnderTarwinK0001AnAnycontextFunctionD926041B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Under `TARWIN-K0001` an `@AnyContext` function may call: an `@AnyContext` function; a Swift core library function; a C or assembly symbol that an annotation file line `anycontext <symbol>` names; a protocol requirement declared `@AnyContext`; a function value that is one of its own parameters. A closure, a `defer` body, a default argument, a stored property's accessor, a witness thunk and any function the compiler synthesized have no context of their own and are checked as part of each function that reaches them. A non-escaping closure passed to an `@AnyContext` function is checked as `@AnyContext` code whatever its caller's context. Every witness of an `@AnyContext` requirement is checked as `@AnyContext` code. A call through any other function value (a stored closure or function pointer) is refused. A requirement of a protocol declared outside the analysed modules is allowed when every witness of it in the analysed modules is.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The rule has to hold for every way Swift reaches code, not only for direct calls, or a sleeping call hides behind a closure or a generic parameter. A parameter's context is the caller's to supply, so it is checked where the closure is written; that is what lets `withLock`-style functions be `@AnyContext`. A protocol requirement is the only boundary a generic function sees, so the requirement carries the context and each conformance is held to it, which keeps the check modular (kcore is checked without the scheduler that will implement its backends). A stored function value has no declaration to carry a context, so it is refused (safest) unless wrapped in an asserted function that says why it cannot block. The Embedded Swift core library has no blocking primitive.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1677, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
