import DocKit

/// DocKit conversion of `IM-043` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IM-043 — x64 joins the remote-function-call composition before its secondary-processor start exists.", path: "tarwin/decisions/im/im-043-x64-joins-the-remote-function-call-composition-before-f364df2e")
enum DecisionIM043X64JoinsTheRemoteFunctionCallF364DF2E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        x64 joins the remote-function-call composition before its secondary-processor start exists. Reschedule and remote-call requests are the architecture package's fixed x2APIC vectors 0xfd and 0xfc, named by the target processor's hardware identifier; dispatch drains the kcore queue or asks the scheduler and ends the interrupt at the local APIC. A kernel-half translation withdrawal is an `X64Shootdown` with no address-space record: every CPU invalidates the kernel-half translations directly, so no per-processor PCID ledger is needed. The large range uses INVLPGB and TLBSYNC when CPUID states them; otherwise it pins one request and runs it on every processor through the common remote-call sender. Each CPU detects INVPCID for itself when it serves the request.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §18.3 requires broadcast invalidation where x64 has it and IPIs otherwise. The spec does not say how kernel-half invalidation relates to PCIDs; because those translations are shared by every address space, a CPU must invalidate them even though no user address space is named. Using the architecture package's fixed vectors keeps device-vector allocation below them, and feature detection on the serving CPU avoids assuming every processor has identical optional features before the machine-wide feature intersection exists. This amends IM-042's transitional statement that x64 runs one processor: it still starts only the boot processor, but its IPI and shootdown paths are now the same composition a started CPU joins.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2286, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
