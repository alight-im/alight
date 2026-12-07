import DocKit

/// DocKit conversion of `LT-069` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-069 — W|X is never pre-refused in LibTesseraNative: memoryMap and memoryProtect validate only…", path: "tarwin/decisions/lt/lt-069-w-x-is-never-pre-refused-in-libtesseranative-3f751836")
enum DecisionLT069WXIsNeverPreRefused3F751836 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        W|X is never pre-refused in `LibTesseraNative`: `memoryMap` and `memoryProtect` validate only shape facts the caller owns (a nonzero map length) and otherwise enter the kernel with the requested protection. The kernel decides whether the process holds `tessera.jit` and is the only component able to mint the audit reference a `NotEntitled` policy failure carries.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera.md section 6.3 classifies W|X as a `NotEntitled` policy decision, not malformed input, and section 3 requires every policy failure to carry an audit reference. A client-side unconditional `InvalidArgument` both misclassified the failure and wrongly denied a process entitled to JIT memory. Passing the request through preserves one enforcement point and exact error evidence. Test: `UserSideTests.writableExecutableProtectionIsTheKernelsEntitlementDecision`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2931, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
