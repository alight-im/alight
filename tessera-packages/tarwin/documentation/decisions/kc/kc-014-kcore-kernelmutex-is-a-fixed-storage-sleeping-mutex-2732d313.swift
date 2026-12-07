import DocKit

/// DocKit conversion of `KC-014` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "KC-014 — kcore KernelMutex is a fixed-storage sleeping mutex over an explicit scheduler wait-on-address backend.", path: "tarwin/decisions/kc/kc-014-kcore-kernelmutex-is-a-fixed-storage-sleeping-mutex-2732d313")
enum DecisionKC014KcoreKernelmutexIsAFixedStorage2732D313 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        kcore `KernelMutex` is a fixed-storage sleeping mutex over an explicit scheduler wait-on-address backend. Its 32-bit state word reserves bit 31 as the waiters flag and stores a nonzero scheduler-owned thread token in bits [30:0]; token validity is fail-closed, recursive locking and non-owner unlock are caller bugs. Acquisition spins at most 64 scheduler relaxation steps and only while the backend says the owner can run, then publishes the waiters bit before calling a backend that must atomically queue only while the word still equals that published state and propagate the waiter's scheduling priority to the encoded owner. Wakeups reacquire by racing the same CAS path; there is no forged ownership handoff.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 15.1 requires Mutex to sleep, spin adaptively and support priority inheritance, while section 15.2 fixes the owner-word plus waiters-flag shape but leaves thread identity, runnable evidence and sleep/wake atomicity to the scheduler. Splitting only those scheduler facts behind `KernelSleepLockBackend` lets kcore own the exact atomic state machine without inventing a scheduler or allocating waiter storage. The 64-step cap bounds adaptive spinning in `@AnyContext`-adjacent machinery; sleeping begins immediately when the owner cannot run. Reacquisition after wake avoids encoding ownership in a waiter that could be killed, mis-woken or reprioritized.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1512, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
