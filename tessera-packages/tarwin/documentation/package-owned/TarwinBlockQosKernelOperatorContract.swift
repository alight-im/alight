import DocKit

/// Package-owned operator, validation and architecture contract converted from `tessera-packages/tarwin/tarwin-block/qos/kernel/README.md`.
///
/// The conversion preserves the source prose, tables, links and command blocks as DocKit
/// markdown nodes, represents lower-level headings as typed DocKit headings and represents
/// the first markdown heading by the page title. No source statement is intentionally
/// summarised or dropped. The markdown original remains in the tree pending the
/// coordinated markdown-retirement migration; do not delete it in a conversion request.
@DocPage(title: "tarwin-block/qos/kernel — TarwinBlockQosKernel", path: "tarwin/block/qos/kernel/operator-contract")
enum TarwinBlockQosKernelOperatorContract {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        Kernel integration of block I/O QoS enforcement (Tarwin section 20.2).

        `BlockQosKernelExecution` is the production execution-context adapter over
        `KernelScheduler`: it reads the running thread's effective class under the
        scheduler lock, with deadline accounting, donation and work-interval boost
        applied, and translates the scheduler's internal class numbering into the
        six-class ABI scale used by job I/O ceilings and block commands. The process
        KOID is supplied by the composition at the boundary that authenticated the
        submitting thread.

        The `BlockQosProcessThreading` standing extensions are the lifecycle side of
        the integration. A job-tree standing's `ioRank` is published under the process
        object's KOID; a terminating gate unauthenticates new mediated client work at
        once, while exact removal remains the lifecycle owner's teardown operation.
        `applyStanding(of:tasks:)` is intended for the queued work a `CallMachine.kick`
        implementation runs outside the job-tree lock. Its fixed-capacity refusal also
        sets the projection's `didOverflow` evidence, so the refusal remains visible
        when publication is composed through lifecycle's resultless consumer edge.

        Run filtered package tests on the host. These tests compose the native
        scheduler on a single host processor model, use a real job tree for the
        standing publication and create real processes in a real kernel task space
        for the kick-consumer reread; they do not boot a Tarwin kernel. The block kernel
        embedded check at `../../kernel-ports/check-embedded.sh` compiles this module
        with the kernel completion-port provider as allocation-free freestanding
        objects for the three kernel targets.
        """#)

        // tarwin-operator-conversion-source-end
    }
}
