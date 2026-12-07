import DocKit

/// DocKit conversion of `KC-022` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "KC-022 — \"Allocates with sleeping allocation flags\" is the construction of…", path: "tarwin/decisions/kc/kc-022-allocates-with-sleeping-allocation-flags-is-the-3e9cbdd1")
enum DecisionKC022AllocatesWithSleepingAllocationFlagsIs3E9CBDD1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        "Allocates with sleeping allocation flags" is the construction of `KernelAllocationContext.sleepable` in `@AnyContext` code, whatever is then done with the value; matching on the case or passing on a flags parameter received from a caller is allowed. An `unsafe` expression's invariant comment (`TARWIN-K0003`) is a comment containing `Invariant:` on the expression's line, on the first line of its statement, directly above that statement, or directly above an enclosing block up to and including the enclosing function, initializer, subscript or property; a comment on a type covers nothing. A floating-point or vector type in a function without `@KernelFloatingPoint` and a recursion without a stated bound are build errors of the same tool; the first has no code in section 35 and is printed without one, the second is `TARWIN-K0002` because an unbounded recursion has no stack depth. A call cycle through more than one function is refused whatever it states.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The flags are a value, so the only place a sleeping allocation can originate is where the sleeping value is made; forbidding that in `@AnyContext` code catches the allocation without a list of allocator entry points, and code that forwards its caller's flags stays usable from both contexts. The invariant has to sit next to the code that relies on it to be read with it, and one statement for a function whose every access rests on the same invariant is clearer than the same line repeated. kcore's stack analysis bounds direct recursion only, so a longer cycle has no bound it could use.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1678, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
