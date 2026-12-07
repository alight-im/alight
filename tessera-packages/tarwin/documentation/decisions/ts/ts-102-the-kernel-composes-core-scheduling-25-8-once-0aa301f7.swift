import DocKit

/// DocKit conversion of `TS-102` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-102 — The kernel composes core scheduling (§25.8) once, before any thread runs, with SchedulerCoreTopology.build.", path: "tarwin/decisions/ts/ts-102-the-kernel-composes-core-scheduling-25-8-once-0aa301f7")
enum DecisionTS102TheKernelComposesCoreScheduling250AA301F7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The kernel composes core scheduling (§25.8) once, before any thread runs, with `SchedulerCoreTopology.build`. Its inputs are the scheduler's own: per logical CPU the compact physical-core identifier from firmware and whether that CPU's processor model leaks between hardware threads, plus one flag saying the hardening decision requires core scheduling. A core is isolated when the flag is set, the core has two or more hardware threads, and at least one of them is on a leaking model; a core with a single hardware thread or only sound models is left alone, and a core mixing sound and leaking threads is isolated whole. Firmware that names an unknown core, puts more hardware threads on a core than an isolated core carries, or supplies one run queue twice is refused, as is a sibling queue that is not idle; a refusal leaves every queue unattached. Afterwards the topology answers, per CPU, the sibling job for wake placement and settles the core after each scheduler operation on one of its hardware threads; both touch one core only.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §25.8 requires core scheduling "on processors where simultaneous multithreading leaks across threads" but does not say how the per-model flag and the firmware topology become attached run queues. `tarwin-sched` depends only on `tarwin-time`, so the boundary takes plain values the composition copies from the security table's `vulnerableToSiblingLeak` and required `coreScheduling` mitigation rather than importing them. Isolating a mixed core whole is the conservative reading: the leak crosses the core, not one thread. Refusing instead of partly attaching keeps a malformed topology from booting with some cores unprotected, and attaching only while idle is the precondition TS-101 already places on a queue. Per-core cost keeps every dispatch independent of the machine's CPU count.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1613, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
