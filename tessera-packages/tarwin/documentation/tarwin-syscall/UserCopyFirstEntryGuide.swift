import DocKit

/// Conceptual guide to the two machine boundaries of the system-call layer:
/// how the kernel touches user memory during a call, and how the first user
/// thread of a process is entered with exact architectural state.
@DocPage(title: "Tarwin user copy and first entry", path: "tarwin/syscall/user-copy-first-entry")
enum UserCopyFirstEntryGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Two moments decide whether the system-call boundary means anything: the moment kernel code dereferences an address a user thread chose, and the moment a thread first crosses from kernel authority into user execution. The first is where memory safety is usually lost; the second is where architectural state — control-flow enforcement, shadow stacks, key material — is usually misconfigured. Both are composition machinery rather than policy, and both are held to the same standard as the dispatcher itself: exact validation before authority, no inferred state afterwards.
        """#)

        DocText("User memory is never a pointer").docHeading(1).tocID("user-memory")

        DocText(#"""
        A system call reaches user memory exclusively through the architecture port's fault-recoverable unprivileged routines — unprivileged load and store instructions whose access is expected to be able to fault. No system-call path ever constructs a Swift pointer directly from a user integer address. Every span is validated against the calling process's user range before it is touched, and the validation is of the whole span, so a range check cannot be split from the access it guards by time or by thread.
        """#)

        DocText(#"""
        The fault-recoverable half of the contract lives in the trap composition. When an access instruction faults, the architecture fault handler redirects the faulting program counter to the routine's own fixup, and the copy reports failure. Any other kernel fault stays fatal — a kernel that resumes arbitrary faulting instructions has no memory safety at all. This is why the copy primitive and the fault handler are one mechanism distributed across two packages: the join is exact only when the set of instructions the handler will resume is precisely the set the copy routines contain.
        """#)

        DocText(#"""
        Copying is also where time-of-check attacks are closed. Argument tail blocks are copied once into private kernel scratch before a provider runs, so what is validated is what is used. Payload copies that carry handles or authority are validated in the caller's table before the copy, and objects move by kernel reference rather than by name wherever the wire allows it. A user thread that mutates its memory concurrently can therefore change only what the contract explicitly says is user data, never the authority decision itself.
        """#)

        DocText("First entry").docHeading(1).tocID("first-entry")

        DocText(#"""
        A process's first user thread is entered exactly once, with architectural state constructed entirely by the kernel. The entry frame's program counter is the loaded image's validated entry inside the process executable range — never an address supplied by the child or derived from user-writable memory. The ordinary user stack, the thread control block and, on machines with control-flow enforcement, the shadow control stack are each validated as pinned, correctly sized evidence before the frame is constructed.
        """#)

        DocText(#"""
        Control-stack evidence is bound, not merely present. The proof that a shadow mapping is valid must be proof for the exact stack being entered and the exact unpublished translation root of this process — evidence constructed for another stack of the same layout, or another root, is no evidence at all. Where the machine does not admit the control-flow feature the evidence is absent; where it does, entering without it would silently strip the thread's enforcement, so admission and validation are decided together rather than in separate layers that could disagree.
        """#)

        DocText(#"""
        The bootstrap channel is part of the same construction. A process begins able to speak to exactly the channel its creator arranged, named through the channel machinery's own entry derivation rather than through a handle number the child could guess. Nothing in the first-entry path allocates, grants authority beyond the construction inputs or publishes anything before the whole frame validates: a process either enters with complete exact state or its creation fails before any user instruction runs.
        """#)

        DocText("Cost shape and composition").docHeading(1).tocID("composition")

        DocText(#"""
        Both boundaries are fixed work per event: span validation is a constant number of comparisons, the copy cost is the bytes copied, and first entry happens once per process. The composition responsibility is wiring alone. The trap handler must route copy faults to the fixup and nothing else; the loader and process creation must supply validated entry, stack and control-stack evidence; the architecture port supplies the unprivileged routines. A composition that revalidates less has not chosen a cheaper policy — it has removed the boundary, because these checks are the only thing separating a system call from a kernel-memory oracle.
        """#)
    }
}
