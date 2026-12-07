import DocKit

/// DocKit conversion of `PW-145` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-145 — KernelWakeSourceSpace.armForSleep(token:through:) is the composition boundary for a…", path: "tarwin/decisions/pw/pw-145-kernelwakesourcespace-armforsleep-token-through-is-the-2b396635")
enum DecisionPW145KernelwakesourcespaceArmforsleepTokenThroughIsThe2B396635 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `KernelWakeSourceSpace.armForSleep(token:through:)` is the composition boundary for a whole-registry sleep dispatcher. It runs one caller operation under the wake-source lock with the pinned registry and the pinned rollback scratch together; the ordinary per-source `armForSleep` is implemented through it. A packet-wake routing table can therefore perform its one registry arming pass without owning or copying either the registry or a second scratch buffer, while resume routing uses the already public serialized `withRegistry` borrow because no scratch is involved. The operation must not retain the scratch, sleep or reenter the space.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        PW-143 gave kernel-matched packet wake a correct whole-registry dispatcher, but the kernel space kept the only correct rollback scratch private behind a per-source callback API. A composition could either duplicate pinned scratch and risk disagreeing about capacity/lifetime, or bypass the space's serialization to reach the dispatcher; both defeat the ownership the space exists to provide. Lending the pair for exactly one serialized pass preserves fixed ownership and makes the correct integration the direct one. Exposing the scratch as mutable public state (rejected: callers could use it outside the lock or after arming). Making power-kernel depend on the network wake package (rejected: tarwin-net is above the Embedded kernel power layer and would invert the package boundary). Copying scratch for each dispatcher (rejected: duplicated fixed storage can diverge and wastes kernel memory for every device table).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 149, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
