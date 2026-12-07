import DocKit

/// DocKit conversion of `TL-005` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TL-005 — LifecycleMachine is the native call-machine adapter for task lifecycle composition.", path: "tarwin/decisions/tl/tl-005-lifecyclemachine-is-the-native-call-machine-adapter-for-c4213b03")
enum DecisionTL005LifecyclemachineIsTheNativeCallMachineC4213B03 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `LifecycleMachine` is the native call-machine adapter for task lifecycle composition. It forwards the architecture, memory, scheduler and object obligations of the machine it wraps, while four edges belong to lifecycle itself: `prepareThread` admits a still-unpublished process before its first thread can be prepared, `kick` only queues level-state standing work and forwards the scheduler kick, `terminated` uses `terminatedReleasingUnadmittedImage` rather than the wrapped machine's hook, and `memoryFootprintChanged` is consumed by the lifecycle footprint ledger. Conditional conformances forward process-launch, thread-control and task-usage obligations when the wrapped machine has them.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin section 11 defines creation, frozen/job-policy propagation, jetsam and teardown but not the kernel-composition type that joins `KernelTaskSpace` to memory pressure and the memory manager. The first thread preparation is the latest creation edge before a process handle can escape and is also the exact point at which failure still terminates an unpublished object, so admission there covers the syscall creation path without editing the call layer across package boundaries. Making lifecycle own termination avoids the double-release shape of an unconditional wrapped hook; its unadmitted-image fallback covers creation rollback.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2938, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
