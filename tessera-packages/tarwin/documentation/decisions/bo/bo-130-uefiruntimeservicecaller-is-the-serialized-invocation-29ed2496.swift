import DocKit

/// DocKit conversion of `BO-130` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-130 — UEFIRuntimeServiceCaller is the serialized invocation boundary of one admitted…", path: "tarwin/decisions/bo/bo-130-uefiruntimeservicecaller-is-the-serialized-invocation-29ed2496")
enum DecisionBO130UefiruntimeservicecallerIsTheSerializedInvocation29ED2496 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `UEFIRuntimeServiceCaller` is the serialized invocation boundary of one admitted physical-mode runtime-service table, vended exactly once by the composition's one-shot admission as a noncopyable machine object rather than merely documented as a singleton. The architecture primitive receives the validated physical entry point followed by the service's five logical argument words and returns the raw 64-bit `EFI_STATUS` as machine evidence rather than an invocation-layer failure, because statuses such as buffer-too-small are part of the variable sizing protocol. Every wrapper validates the entry point and the pointer/count shape it can prove before the serialization bit is taken, so malformed calls never reach firmware. The busy word implements the UEFI 2.10 §8.1 reentry table exactly — each time service conflicts only with itself, the variable/capsule/monotonic-count services conflict as one group, reset is refused while a mutating service is active and independent calls may overlap — with conflicts exact nonblocking `runtimeServiceBusy` evidence rather than spinning. `setVirtualAddressMap` and `convertPointer` are explicit `forbiddenService` refusals in every state.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin uses physical-mode runtime services only, so the virtual-mode transition pair can never be legitimate, and spinning in an interrupted context can deadlock against the firmware call it interrupted. A documented-but-unenforced singleton would let two concurrent firmware calls corrupt machine state with neither serialized; vending the caller exactly once as a noncopyable object makes the UEFI §8.1 serialization contract structural (UEFI 2.10 §8.1, with BO-106).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 128, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
