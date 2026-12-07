import DocKit

/// DocKit conversion of `PW-110` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-110 — The calls the power service makes with its Power resource (Tarwin §9.4) that neither…", path: "tarwin/decisions/pw/pw-110-the-calls-the-power-service-makes-with-its-bf57c784")
enum DecisionPW110TheCallsThePowerServiceMakesBF57C784 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The calls the power service makes with its `Power` resource (Tarwin §9.4) that neither §10 nor 16-libtessera.md section 23 numbers (spec-audit open question 9) are a bank of the train-private call index at `0x10600` (`tarwin-syscall/extensions.txt`), as the `Clock` resource's calls are bank `0x10400`. Its first two calls are §26.2's: `Power.wakeLocks(power, version, cursor, address, bytes)` writes one page of PW-109's view to the caller's buffer and answers the number of records written and the next cursor; `Power.revokeWakeLock(power, lock)` is the service's revocation "under thermal or battery policy" of the lock a record names. Version 1 of a record is 112 little-endian bytes: lock identifier and process koid (`UInt64`), kind and scope (`UInt32`; scope 0 the system, 1 one device), the device, the Boot-clock deadline (zero for none) and the reason's length (`UInt64`), then the reason in 64 bytes. A call writes whole records only, as many as the buffer holds and at most 16: the page is built in kernel scratch with the power state held and copied to user memory after it is released, so a fault in the buffer is never taken under that lock and the time the state is held is bounded. The handle must be the registered `Power` resource and carry `Inspect`, the one right a resource handle has besides `Transfer`: a handle that is not a `Resource` is `WrongType`, decided before rights (§9.3.2), and another resource or a handle without `Inspect` is `AccessDenied`. Other errors: `InvalidArgument` for a version the kernel does not write, a buffer outside user memory or a zero lock; `BufferTooSmall` with a record's size in the detail for a buffer that holds none; `BadState` for a stale cursor; `NotFound` for a lock that does not hold power. The decoder is `PowerServiceCalls` and the native context `KernelPowerServiceContext`, both in `tarwin-power/power-kernel`. The remaining operations of open question 9 take numbers in banks that follow it (`0x10610` the thermal calls, PW-111); sleep and shutdown, the frequency ceiling, polling CPUs, wake sources and energy accounts have none yet.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The kernel side of these operations existed with no way for a user-space power service to reach it; §9.4 gives the resource as the authority and names no call. The private index is where the train keeps calls LibTessera's public contract does not number, so nothing in the public ABI changes.
        """#)

        DocText("Rejected alternatives").docHeading(1).tocID("rejected-alternatives-1")

        DocMarkdown(#"""
        Operations of `Object.info` on the resource handle (rejected: a paged list with a cursor and a revocation are not a fixed-size topic). New public call numbers (rejected: the numbering is LibTessera's contract and 16-libtessera.md section 23 is closed for this train). Gating on an entitlement instead of the resource (rejected: §9.4 says the resource authorizes power policy).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1894, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
