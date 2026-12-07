import DocKit

/// DocKit conversion of `AC-002` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AC-002 — Collection plans carry a controller-generated <serial>.definitions.tsv beside the triple plan.", path: "tarwin/decisions/ac/ac-002-collection-plans-carry-a-controller-generated-serial-d0a7754b")
enum DecisionAC002CollectionPlansCarryAControllerGeneratedD0A7754B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Collection plans carry a controller-generated `<serial>.definitions.tsv` beside the triple plan. It names every case, every object type (including reserved-code rejection), generic right and signal, every train-matched syscall number/symbol pair with its valid-and-invalid-argument requirement, both relocation kinds with their architecture-exact outcome rows, every diagnostic code with its required response, every section 32 boundary in exact decimal text with its rule and unit, every continuous-fuzzing surface contract, and, for physical performance inventories, every comparator with direction, unit and ten-trial rule. The v5 receipt embeds those exact bytes before the capture hashes; the definition header carries the fresh collection UUID as a challenge, and scoring regenerates the definitions from the controller rather than trusting the archive.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 32 gives numeric limits and section 34 gives suites and budgets but not a lab-adapter encoding; section 9 makes the object type/right/signal population normative, and section 10 makes the train-generated call index the normative syscall population. A machine-readable sidecar prevents each lab adapter from transcribing its own slightly different table, while binding the input definitions into the receipt closes the otherwise unobserved possibility that an adapter ran a weakened plan even though every output file was preserved.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 481, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
