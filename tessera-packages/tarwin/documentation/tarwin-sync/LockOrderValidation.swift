import DocKit

/// Conceptual contract for Tarwin's debug-image lock-order validation: class
/// spaces, recorded nesting edges, cycle witnesses and why validation is a
/// debug-image property rather than a validator unit test.
@DocPage(title: "Tarwin lock-order validation", path: "tarwin/sync/lock-order-validation")
enum LockOrderValidationDocumentation {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Section 15.1 requires that debug images build the kernel with lock-order validation: the order in which lock classes are taken is recorded, and taking locks in an order that closes a cycle is a panic rather than a rare deadlock discovered in production. The mechanism lives in three parts. `LockOrderValidator` is the fixed-storage witness machine. `LockClass` is the shared numbering every package draws its classes from. `LockOrderDebug.install` is the composition edge that binds the two into the classed locks of a debug image.
        """#)

        DocText("Classes, not locks").docHeading(1).tocID("classes")

        DocText(#"""
        Validation is over classes because the ordering contract is semantic: every lock that plays the same part in the kernel has the same class, and the order in which classes nest must never form a cycle. Class zero is unclassified and deliberately not validated, because a class only means something when its owner documented the nesting contract it participates in. Class numbers are one space shared by the whole kernel image. `TarwinSync` owns 1 to 15 and has exhausted that range; every other package takes a documented range of its own rather than reusing these values, so two packages can never mean different things by the same number.
        """#)

        DocText(#"""
        A class is chosen by what a critical section owns, not by the primitive type that implements it. A once primitive's execution-generation gate is its own class rather than the generic wait-queue leaf, because folding it into the leaf class would make a legitimate composition indistinguishable from direct use of the leaf and could invent a cycle or hide a real one. Conversely, classes that never nest may share one number when no edge between them can exist, as the epoch publication writer gate shares the reclaimer's class.
        """#)

        DocText("Recording is fixed-storage witness work").docHeading(1).tocID("witness")

        DocText(#"""
        The validator records the first observed nesting of one class inside another as a directed edge. Every new edge is checked immediately: if the nested class can already reach the outer class through recorded edges, the acquisition that would close the cycle is refused as a panic witness. The reachability scan is breadth-first over the class matrix in caller-pinned queue and mark storage, so validation itself never allocates inside a lock path — allocating inside the machine that watches every lock would make the debug image's lock behavior depend on the allocator it is trying to validate.
        """#)

        DocText(#"""
        Per-context stacks record the exact nesting depth of each execution context, so reacquiring a class a context already holds is witness evidence of its own rather than silently accepted recursion. Successful try acquisition is validated after its atomic success and before the critical section: it did not wait, so a violation cannot already be a deadlock, but once held it is real nesting order and must constrain every later blocking acquisition. Failed tries record nothing. The one module-internal exception is not a try lock: requeue can hold two distinct wait-address buckets whose ordering is proved by bucket index, so the second records depth without a meaningless same-class edge. Depth is bounded by the caller's storage and the bound is exact evidence, not an approximation. The advanced package's depth and witness analysis reads the public edge surface of the same matrix: it audits live depth, walks witness chains for diagnostics and answers questions about the recorded order without becoming a second validation authority.
        """#)

        DocText("Validation is a property of the image").docHeading(1).tocID("image-property")

        DocText(#"""
        The compile condition `TARWIN_LOCK_ORDER` changes the stored layout and the inlined acquisition paths of a classed `KernelSpinLock`: validation is not a wrapper that can be bolted onto a finished module, because the check must happen before the wait inside the real acquisition edge. SwiftPM debug builds of the package define the flag, and the package's embedded gate compiles the object, synchronization and advanced modules together with it for every target, because compiling one module flagged against an unflagged dependency would prove nothing about the debug image's actual ABI composition.
        """#)

        DocText(#"""
        Installing the validator is the composing kernel's obligation: `LockOrderDebug.install` binds one validator, a context function answering the executing thread slot or interrupt level and a report function that writes the `TARWIN-P0004` panic record. Until a composition performs that installation the machinery is inert, which is why validation status is audited at the image boundary rather than inside the package. The release image pays nothing: without the flag the locks keep their uninstrumented layout and no edge is ever recorded.
        """#)

        DocText("Validation evidence").docHeading(1).tocID("validation")

        DocText(#"""
        The host tests exercise the behavioral contract: a legitimate nesting order is recorded once and accepted thereafter, an acquisition that would close a recorded cycle is refused with exact witness evidence before the wait begins, reacquisition depth is exact per context, and the depth analysis agrees with the validator's own edge surface. The cross-target compile gate proves the flagged composition for the package stack. The standing integration question — which linked kernel images install the validator — belongs to the image compositions rather than to this package.
        """#)
    }
}
