import DocKit

/// DocKit conversion of `AX-015` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-015 — x64 machine-context dispatch resumes through the architectural top-of-stack RET…", path: "tarwin/decisions/ax/ax-015-x64-machine-context-dispatch-resumes-through-the-4a3e9c2f")
enum DecisionAX015X64MachineContextDispatchResumesThrough4A3E9C2F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        x64 machine-context dispatch resumes through the architectural top-of-stack RET continuation, never a NOTRACK indirect jump. A first context seeds the word below its ordinary stack top with `tarwin_x64_thread_entry`; resumptions preserve the original call continuation. The first supervisor shadow stack has the restore token at the token address and the same thread-entry continuation in the following qword, so RSTORSSP/SAVEPREVSSP leaves SSP exactly on the RET word. IA32_S_CET and IA32_U_CET enable shadow stacks and IBT with legacy interworking and NOTRACK clear.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        An indirect jump to a saved continuation either violates IBT because continuation interiors have no ENDBR or requires NOTRACK, which would create an architectural forward-edge bypass. RET is the correct backward-edge transfer and is authenticated by the mandatory shadow stack. Seeding ordinary and shadow stacks in matching positions makes first dispatch and later resumption use one control-transfer shape. Keeping the bypass bits clear follows Tarwin's mandatory-IBT hardware rule; Tarwin images are compiled with ENDBR coverage rather than carrying legacy interworking exceptions.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1340, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
