import DocKit

/// DocKit conversion of `SY-036` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SY-036 — TranslationShootdown is built over caller-pinned target-index scratch beside its CPU reference table.", path: "tarwin/decisions/sy/sy-036-translationshootdown-is-built-over-caller-pinned-target-efcbda55")
enum DecisionSY036TranslationshootdownIsBuiltOverCallerPinnedEFCBDA55 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `TranslationShootdown` is built over caller-pinned target-index scratch beside its CPU reference table. An explicit target-list start is the scale form; the predicate start remains for owners that do not already carry a CPU set. Preparation uses a ticket reservation separate from the active state, publishes the active ticket only after every target mailbox and architecture operation is accepted, and completion scans only the captured target list under the coordinator gate. Duplicate entries in an explicit list are redundant targets, not distinct evidence.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A shootdown generation must never become visible empty: a poller racing target capture otherwise completes it before any mailbox is requested, and backing can be reused while required invalidations are still in flight. Completion polling that scanned the machine-wide CPU table also violated the scale rule for a sparse ASID/PCID target set on a 4,096-CPU machine. The separate reservation keeps starts mutually exclusive without exposing half-published state, and caller-pinned scratch preserves exact target evidence without allocation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3114, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
