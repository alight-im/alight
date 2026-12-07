import DocKit

/// DocKit conversion of `KC-020` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "KC-020 — Section 8.1's function attributes are spelled with @_semantics…", path: "tarwin/decisions/kc/kc-020-section-8-1-s-function-attributes-are-spelled-e4941f0d")
enum DecisionKC020Section81SFunctionAttributesE4941F0D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Section 8.1's function attributes are spelled with `@_semantics`: `@_semantics("tarwin.context.any")` is `@AnyContext`, `@_semantics("tarwin.context.sleepable")` is `@Sleepable` (also the default for a function that states nothing), `@_semantics("tarwin.context.any.asserted")` is `@AnyContext` on a function whose body the check does not read (a wrapper over a stored function pointer or an assembly routine, with the reason in a comment), `@_semantics("tarwin.floatingpoint")` is `@KernelFloatingPoint` and `@_semantics("tarwin.recursion.bound.<N>")` states a direct recursion of at most N activations. The check is `tarwin-kernel-check` (kcore package), a build step that reads the compiler's own SIL (`-emit-silgen -Xllvm -sil-print-debuginfo`) for every kernel module.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Swift lets a program define a new function attribute only as a macro, and a macro is a compiler plugin built on swift-syntax: every kernel package would depend on it and the kernel's direct `swiftc` Embedded builds could not load it. `@_semantics` is the one attribute the compiler accepts with any string, on functions, initializers, accessors, local functions and protocol requirements, and prints on every SIL function, on a definition and on a declaration imported from another module alike, so the contexts of one module are visible when another is checked. Reading SIL rather than source means the check sees what the compiler resolved: overloads, generics, closures, witness tables.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1676, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
