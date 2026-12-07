import DocKit

/// DocKit conversion of `AC-013` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AC-013 — Object and syscall population cases use strict collection-bound coverage prefixes whose…", path: "tarwin/decisions/ac/ac-013-object-and-syscall-population-cases-use-strict-collection-ce78edab")
enum DecisionAC013ObjectAndSyscallPopulationCasesUseCE78EDAB {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Object and syscall population cases use strict collection-bound coverage prefixes whose exact header and outcome contracts are sealed in the definitions archive. Object evidence has exactly one row for every controller-defined type, generic right and signal with outcomes `defined-pass`/`reserved-rejected`, `enforced` and `observed`. Valid-index evidence has exactly one `valid-executed` row per train-numbered call, and invalid-index evidence exactly one `invalid-rejected` row per call, each carrying the generated symbol. Every machine-readable health terminator is an exact LF-terminated line; suffix bytes or a missing newline make the capture unverifiable. A complete explicit wrong outcome fails, while missing, duplicate, extra or malformed structure is not verified.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 34.1 requires every object type/right/signal and every system call with valid and invalid arguments, but does not define how an adapter accounts for that population. Exact rows close the gap between a suite-wide prose pass and the normative population, while the strict terminator prevents trailing transcript bytes from being hidden inside a supposedly machine-checked prefix.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 492, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
