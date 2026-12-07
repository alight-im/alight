import DocKit

/// Conceptual guide to power state and wake locks in LibTessera.
@DocPage(title: "LibTessera power and wake locks", path: "tarwin/libtessera/power-wake-locks")
enum LibTesseraPowerAndWakeLocksGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Power information and wake-lock state have deliberately different read paths. Machine power state is a publication: the power service owns the truth and republishes a fixed `PowerInfo` record in a shared page, so readers normally do not enter the kernel. A wake lock is a capability object whose acquisition, expiry, revocation and release are kernel-owned events, so its state is read through `Object.info` on the handle.
        """#)

        DocText("Power publications").docHeading(1).tocID("power-publications")

        DocText(#"""
        `Power.read` through the kernel is the correctness reference, but a process that has the power page can use `powerRead(page:)` without a trap. The page carries the 64-byte record followed by a sequence word. Zero means no publication yet, odd means the writer is inside an update and an even nonzero value brackets one complete payload. LibTessera retries only a bounded number of times and then reports `ShouldWait`; it never treats a partially written battery, thermal or throttle record as fact.
        """#)

        DocText(#"""
        A consistent publication still has a validity boundary. Battery percentage, battery and external-power states, thermal level and throttle percentages have version-1 ranges. Bytes outside those ranges are not a new interpretation invented by the client; they are evidence of a bad publisher and become `BadState`. The fast path therefore removes the trap, not the contract.
        """#)

        DocText("Acquiring a wake lock").docHeading(1).tocID("acquiring")

        DocText(#"""
        `wakeLockAcquire` is asynchronous by design. The reason bytes are copied at entry and are bounded at 64 bytes of valid UTF-8, the zero timeout means the system's default and the new lock handle is returned as result0 of a completion on the caller's port. The synchronous return means only that the request was accepted for completion processing; it is not itself ownership of a lock.
        """#)

        DocText(#"""
        Closing the lock handle is the release edge. The client library does not synthesize a second release call or infer that a process's death has closed anything. Those lifetime facts belong to the handle table and the power object owner. This is also why a caller must keep the completion key meaningful to itself: the completion, not the entry order in an unrelated ring, is the evidence that a particular acquisition produced a handle.
        """#)

        DocText("WakeLock object information").docHeading(1).tocID("wake-lock-object-information")

        DocText(#"""
        Version 1 of `WakeLockInfo` is the fixed 96-byte `Object.info` record: state, kind, acquiring-process identifier, Boot-clock deadline, reason length and the inline reason bytes. The typed `wakeLockInfo` method is only schema selection over the generic object-property call. Inspect rights, object validity, version rejection and short-buffer sizing remain the kernel's exact behavior.
        """#)

        DocText(#"""
        The state is live. Active can later become expired or revoked even though the handle remains valid; revocation is not a reason to throw away the object before its last handle closes. This lets a waiter observe `PEER_CLOSED` or the terminal state in the record instead of losing the evidence with the assertion. A query is one snapshot and does not make a second query consistent with the first.
        """#)

        DocText(#"""
        The reason never allocates or borrows kernel memory in LibTessera. It is copied into 64 bytes of inline value storage, with `reasonCount` selecting the significant prefix. `withReasonBytes` lends only that prefix inside a closure. Unknown version-1 states or kinds and an overlong length are rejected as malformed producer state rather than truncated into plausible text. Capacity after the significant reason has no meaning in version 1 and is not interpreted as padding.
        """#)

        DocText("Power-service listings are separate").docHeading(1).tocID("service-listings")

        DocText(#"""
        The train-private power-service wake-lock listing is not the same contract as `WakeLockInfo`. The listing is a paged administrative view with scope and cursor state; the object record is the fixed capability-topic view available to an Inspect holder. LibTessera keeps those decoders separate so a service-only field such as device scope does not become public object state by accident.
        """#)

        DocText("Scale rule").docHeading(1).tocID("scale-rule")

        DocText(#"""
        Reading the power page is constant-time user memory access with a bounded retry count. Decoding a wake-lock record copies at most 64 reason bytes. Neither operation scans locks, processes, devices or history, and neither may become slower because the machine has more wake locks. Any population iteration belongs to the power service's explicitly cursor-based administrative listing, not to the fixed object record.
        """#)
    }
}
