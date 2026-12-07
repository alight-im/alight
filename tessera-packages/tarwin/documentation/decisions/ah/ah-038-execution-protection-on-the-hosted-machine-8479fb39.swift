import DocKit

/// DocKit conversion of `AH-038` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-038 — Execution protection on the hosted machine (ExecutionProtection.swift), for sections 6.7, 7.4, 10.3 and 25.2.", path: "tarwin/decisions/ah/ah-038-execution-protection-on-the-hosted-machine-8479fb39")
enum DecisionAH038ExecutionProtectionOnTheHostedMachine8479FB39 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Execution protection on the hosted machine (`ExecutionProtection.swift`), for sections 6.7, 7.4, 10.3 and 25.2. Pages carry `.execute`; the translation hardware maps a page writable and executable when told to and reports `writableExecutablePageCount` per address space and per translation table, so the rule is the memory manager's to keep and a test's to check. A CPU comes online with no execution controls and enables its own (`setExecutionControls`: never execute user memory, never access user memory outside the copy routines, branch targets, pointer signing); with a control off the hardware lets the access through and the machine counts it, so a kernel test asserts the counts stay zero. Kernel code is host memory the kernel declares (`declareKernelCode`); a declared range takes precedence over the user half when a kernel fetch address is classified, and kernel memory that is not declared is never executable. A landing pad is one fixed 4-byte instruction at a 4-byte-aligned address, the same for user and kernel code; only indirect branches are checked. User branch tracking and the four pointer keys are per-thread state on the CPU, reset when the CPU comes online. A signature is a keyed 16-bit code over address, modifier and key in bits 48 to 63, so a pointer that already uses those bits (an allocation tag) cannot be signed; a failed authentication is the `.controlFlow` exception rather than a poisoned pointer that faults on use.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The specification names the mitigations and requires each CPU to enable them, but not what a hosted machine without real privilege levels does; modelling the hardware's permissiveness and counting what gets through lets the kernel's own enabling and discipline be what the tests prove.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2046, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
