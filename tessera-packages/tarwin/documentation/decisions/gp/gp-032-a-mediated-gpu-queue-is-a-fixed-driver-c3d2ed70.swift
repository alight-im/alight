import DocKit

/// DocKit conversion of `GP-032` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-032 — A mediated GPU queue is a fixed driver-private slot ring, not a shared-memory ring with…", path: "tarwin/decisions/gp/gp-032-a-mediated-gpu-queue-is-a-fixed-driver-c3d2ed70")
enum DecisionGP032AMediatedGpuQueueIsAC3D2ED70 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A mediated GPU queue is a fixed driver-private slot ring, not a shared-memory ring with a kernel copy added afterward. Its capacity is a power of two through 4,096 slots and its fixed slot width is a multiple of 64 bytes through 4,096 bytes; parallel exact-length metadata is caller-owned. Slot storage must be exactly one charged system-memory `GpuAllocation` owned by the context process before publication, while the small fixed control metadata and queue object overhead remain kernel object storage accounted by the surrounding object/process limits. Submission zeroes one slot, copies the complete input, rejects overlap with private storage, validates only the private copy through the family callback, and only then publishes a nonzero monotonic sequence in FIFO order. A full ring or validation failure consumes no sequence. Retirement releases command bytes after execution no longer needs them but is deliberately not completion evidence; reset drain callbacks own exact timeline failure/completion composition.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Ember.md section 13 requires mediated submission to copy commands into driver-private memory before validation and section 16 requires bytes allocated for a process to be charged, but neither defines the mediated ring shape, the representation of length metadata, nor how queue storage charging composes with kernel object overhead. Fixed slots are necessary in the kernel's no-implicit-allocation profile and make fullness definite non-submission rather than unbounded driver growth. Power-of-two modulo indexing gives constant-time admission independent of retired history; the width bounds are family-independent transport limits, not a claim that every family command is 64 or 128 bytes. Requiring the payload bytes to be a charged allocation closes the shared-pool accounting bypass, while exact pointer backing and object-overhead accounting cannot be proven by this portable type and remain composition obligations. Copying before validation is the security-defining order, so zeroing the bounded slot also prevents bytes from a rejected prior generation from becoming evidence.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1305, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
