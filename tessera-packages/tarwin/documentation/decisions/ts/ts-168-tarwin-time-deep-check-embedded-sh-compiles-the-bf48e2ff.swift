import DocKit

/// DocKit conversion of `TS-168` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-168 — tarwin-time/deep/check-embedded.sh compiles the deep-timekeeping composition as…", path: "tarwin/decisions/ts/ts-168-tarwin-time-deep-check-embedded-sh-compiles-the-bf48e2ff")
enum DecisionTS168TarwinTimeDeepCheckEmbeddedShBF48E2FF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `tarwin-time/deep/check-embedded.sh` compiles the deep-timekeeping composition as freestanding Embedded Swift on all three kernel targets and instantiates every architecture-gated comparator veneer in `check/Instance.swift`. Host tests prove the portable compare rules, while this target compile is the conformance boundary for instruction veneers that cannot execute on the host. The scheduler kernel check likewise instantiates `applyThermalReaction`, because generic kernel operations are not fully allocation-checked until instantiated.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Architecture-gated kernel code otherwise has no host execution coverage, and generic Embedded Swift can hide allocation or memory-safety diagnostics behind uninstantiated operations. Compile-time instantiation is not a substitute for target probes, but it is the exact portable boundary available before booting each machine.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 265, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
