import DocKit

/// DocKit conversion of `AC-040` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AC-040 — The conformance guest's System calls cases (syscall.valid-index, syscall.invalid-index)…", path: "tarwin/decisions/ac/ac-040-the-conformance-guest-s-system-calls-cases-syscall-9eb050c0")
enum DecisionAC040TheConformanceGuestSSystemCalls9EB050C0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The conformance guest's System calls cases (`syscall.valid-index`, `syscall.invalid-index`) report a call that no provider of the image serves as `not-composed`, a failing outcome, so the suite is FAIL and not NOT VERIFIED while the composition is partial; `conformance/check-syscalls-guest.sh` scores the captures against the recorded set `conformance/syscall-boundary.tsv` (fails on a regression, a misbehaving composed call or an out-of-date record). A call that takes no arguments is exercised for `invalid-index` with a full handle table, the one request it must refuse. The cases enter the dispatcher directly in a privileged, untranslated image with a range-checked copy primitive; the trap path and the unprivileged accessors stay with `tarwin-syscall/tests/UserTrapProbe`. The acceptance inventory `syscallCallDefinitions` follows the generated table, which now has `processCreate` and `processStart`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §34.1 asks for every call with valid and invalid arguments; a capture that left out the unserved calls would not be a record the controller accepts, and one that marked them passed would be a hardcoded success (§1.4). A recorded boundary makes the partial state a gate against regressions instead of a permanently red check nobody reads. A zero-argument call has no argument to make invalid, and the spec names no other refusal for it.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2241, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
