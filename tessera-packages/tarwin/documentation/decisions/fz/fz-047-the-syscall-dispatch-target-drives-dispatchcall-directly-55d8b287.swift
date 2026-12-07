import DocKit

/// DocKit conversion of `FZ-047` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "FZ-047 — The syscall-dispatch target drives dispatchCall directly rather than through one…", path: "tarwin/decisions/fz/fz-047-the-syscall-dispatch-target-drives-dispatchcall-directly-55d8b287")
enum DecisionFZ047TheSyscallDispatchTargetDrivesDispatchcall55D8B287 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The `syscall-dispatch` target drives `dispatchCall` directly rather than through one architecture entry, with the three ISAs selecting only their register capacity and saved-PC rule. The provider and observer are hostile test doubles that record every query, copy, invocation and report; inputs choose assigned and unassigned numbers, missing and oversized arities, scratch capacities, register-only and tail argument shapes, tail addresses at range and alignment boundaries, clean and partial copy failure, and either the number-aware or legacy copy hook. The oracle independently applies section 10.2's gathering rule and sections 27.3/28.2's entry-then-exit observer rule, then compares events and result words exactly.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 34.1 requires every system call with valid and invalid arguments and continuous fuzzing of the system-call interface. The architecture entries already prove register decoding, but the dispatcher is the point where authority-independent refusal, argument-tail copying, probe observability and process-exit stopping compose. Testing it directly keeps one malformed input from being masked by an architecture-specific gate and lets the harness prove that even a refused call is observed with exactly the words gathered before refusal. Copy failure is modeled as able to leave a partial prefix because the architecture primitive has that contract; the dispatcher must still refuse and must never invoke the handler. Tests `SyscallDispatchFuzzTests`; target `tarwin-fuzz --target syscall-dispatch`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3069, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
