import DocKit

/// DocKit conversion of `EX-131` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-131 — The system-call layer's kernel modules (TarwinABI, TarwinSyscall, TarwinObjectCalls…", path: "tarwin/decisions/ex/ex-131-the-system-call-layer-s-kernel-modules-tarwinabi-f59dfbb1")
enum DecisionEX131TheSystemCallLayerSKernelF59DFBB1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The system-call layer's kernel modules (`TarwinABI`, `TarwinSyscall`, `TarwinObjectCalls`, `TarwinSyncCalls`, `TarwinKernelCalls`) are compiled with strict memory safety, and `tests/check-kernel-profile.sh` holds each, compiled for Embedded Swift on the three ISAs, to the section 8.1 profile: no unmarked unsafe construct, an `Invariant:` comment on every `unsafe` (`TARWIN-K0003`), the context rule (`TARWIN-K0001`), the floating-point rule, the recursion bound, and objects with no unwind tables and, on aarch64, no floating-point or vector register. Trap dispatch, user copies and providers keep the default `@Sleepable` context. The requirements a wait queue or handle table calls back under its lock are declared `@AnyContext` (decision KC-020's spelling): `HandleRetirement.retire` and `invalidate`, `PinnedWaitWord.load`, and `WaitQueueContext.change`, `liveOwner32` and `currentOwner32`. The fuzzer, the call index and the hosted gate are host tools and are not held to the profile.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 8.1 rule 1 requires every unsafe use to be marked and to state its invariant, and rule 3 makes `@Sleepable` the default: a system call runs on its thread's kernel stack and may fault on user memory or park, so `@Sleepable` is the true context of the dispatch path. The callbacks named run inside the object and synchronization layers' `@AnyContext` critical sections, so a conforming kernel context must not sleep in them; declaring that on the requirement makes the checker refuse a provider that would.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 921, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
