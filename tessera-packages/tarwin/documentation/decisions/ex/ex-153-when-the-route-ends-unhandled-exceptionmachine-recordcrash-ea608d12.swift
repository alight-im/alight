import DocKit

/// DocKit conversion of `EX-153` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-153 — When the route ends unhandled, ExceptionMachine.recordCrash is called once with the…", path: "tarwin/decisions/ex/ex-153-when-the-route-ends-unhandled-exceptionmachine-recordcrash-ea608d12")
enum DecisionEX153WhenTheRouteEndsUnhandledExceptionmachineEA608D12 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        When the route ends unhandled, `ExceptionMachine.recordCrash` is called once with the message, then the process terminates with `TaskExit(.crashed, code:)`, the code being the message's TIR runtime code or 0 when the fault maps to none. With no `KernelExceptionSpace` bound every exception takes this path.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Rule 3 orders the crash report and the termination but gives no exit code; the runtime code is the one number rule 2 already defines for the fault. A kernel without lanes must still end a faulting process rather than resume it.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 943, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
