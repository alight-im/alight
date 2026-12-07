import DocKit

/// Package-owned operator, validation and architecture contract converted from `tessera-packages/tarwin/tarwin-block/qos/lifecycle-consumer/README.md`.
///
/// The conversion preserves the source prose, tables, links and command blocks as DocKit
/// markdown nodes, represents lower-level headings as typed DocKit headings and represents
/// the first markdown heading by the page title. No source statement is intentionally
/// summarised or dropped. The markdown original remains in the tree pending the
/// coordinated markdown-retirement migration; do not delete it in a conversion request.
@DocPage(title: "tarwin-block/qos/lifecycle-consumer — TarwinBlockQosLifecycle", path: "tarwin/block/qos/lifecycle-consumer/operator-contract")
enum TarwinBlockQosLifecycleConsumerOperatorContract {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        Lifecycle-worker integration of block I/O QoS enforcement (Tarwin sections
        11.1 and 20.2).

        Task lifecycle publishes one level-state `LifecycleProcessPolicy` stream at
        its bounded worker edge: standing publications carry the inherited job I/O
        rank and the terminating bit, while teardown drain carries exact process-removal
        publications. Block QoS owns the fixed process-ceiling projection those facts
        must reach before a mediated block command can be authenticated. This package
        is the narrow leaf that joins the two boundaries without making the allocation-free
        QoS module depend on lifecycle composition or lifecycle depend on block storage.
        """#)

        DocText("What the integration guarantees").docHeading(1).tocID("what-the-integration-guarantees")

        DocMarkdown(#"""
        - `BlockQosLifecycleConsumer` is the `LifecyclePolicyConsumer` at the worker
          edge. Applying a lifecycle policy publishes exactly its `ioRank` and
          `terminating` bit into the block ceiling projection; unrelated scheduler
          policy fields are not reinterpreted by block QoS. A terminating publication
          unauthenticates new mediated client work immediately and remains one-way
          until exact removal.
        - The existing exact-generation removal operation of `BlockQosProcessThreading`
          is the consumer's teardown edge. Removal erases only the process KOID
          generation lifecycle names; a later process admitted into the same fixed slot
          starts without the old ceiling or condemned bit.
        - Because the lifecycle consumer protocol has no failure result, fixed-capacity
          overflow is level state on the QoS projection (`didOverflow`) rather than a
          silently dropped Boolean. As with the lifecycle scheduler/I/O projection, a
          true value means composition capacity was inconsistent; unrelated entries are
          never displaced to hide it.
        - The consumer is also the production fanout for the worker's single consumer
          edge. It publishes the same policy/removal to block QoS and then to a
          downstream lifecycle consumer, normally the shared scheduler/I/O policy
          projection. Neither consumer is conditioned on the other: fixed projections
          fail closed independently and never corrupt or evict each other's state.

        The ordering inside the fanout is block QoS first, downstream second, within
        the lifecycle worker's one serialized publication call. This ordering does not
        make the two projections one transaction; compositions still size both fixed
        tables for every admitted process and inspect their overflow state. The atomic
        submission requirement remains the one documented by `TarwinBlockQos`: the same
        serialized owner publishes lifecycle policy and reads execution/ceiling state
        for submission, so enforcement never joins values from unrelated moments.

        Run filtered package tests on the host. The tests exercise the consumer protocol,
        terminating gate, exact removal, overflow visibility and fanout behavior with real
        fixed projection storage; they do not boot a Tarwin kernel. The block kernel-port
        embedded check at `../../kernel-ports/check-embedded.sh` compiles this module with
        the QoS and kernel completion-port integration as allocation-free freestanding
        objects for the kernel targets.
        """#)

        // tarwin-operator-conversion-source-end
    }
}
