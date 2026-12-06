import DocKit

/// Kernel Node, File, Watch, lock and file-memory behaviour over TRFS.
@DocPage(title: "TRFS kernel objects and memory", path: "tarwin/trfs/kernel-objects")
enum TrfsKernelObjectsGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        The kernel object layer turns TRFS volume facts into capabilities. Applications do not receive paths or volume-global lookups. A Node object is authority over one file or directory; a File object is open byte-range state derived from a Node; a Watch object reports only what its originating Node was allowed to observe. The format supplies immutability and atomic publication, while the namespace layer supplies confinement and rights.
        """#)

        DocText("Object ownership").docHeading(1).tocID("object-ownership")

        DocText(#"""
        `KernelFileSpace` stores object headers and their payload records in composition-pinned memory. Creation first gives the object a creator reference; publishing installs a handle and drops that reference. Destruction runs when the last reference goes away: File locks are released, waiting lock requests end as cancelled and Watch queues are returned. Reclaim waits for the object space's read-epoch grace period so lock-free readers never inspect reused payload storage.
        """#)

        DocText(#"""
        Only the registered Namespace resource may mint the root Node of a mount. All other handles arise from operations on an existing handle. Duplicating or transferring a handle copies only the stated rights; a File remains nameless and cannot be widened back into traversal authority.
        """#)

        DocText("Confined lookup").docHeading(1).tocID("confined-lookup")

        DocText(#"""
        Lookup starts at the authorized Node named by the caller. Requested rights are intersected with the starting rights. Every directory descent requires Traverse, symlink targets are resolved inside the same snapshot and starting scope, dot-dot cannot climb above the start and absolute targets are escapes rather than alternate roots. A single-component lookup without Traverse does not silently follow a link.
        """#)

        DocText(#"""
        The byte-level implementation avoids materializing a path array. `TrfsWalkStorage` supplies fixed parent stack, current path and symlink expansion storage. Borrowed-byte spellings are the primary API; array forms are compatibility wrappers. This is not an optimization detail: kernel-profile code must not allocate or recurse while interpreting user input.
        """#)

        DocText("Files and positional I/O").docHeading(1).tocID("files-positional-io")

        DocText(#"""
        File reads are short only at true end of file. Media or integrity failure is an error, never a zero-filled page, EOF or a successful prefix of the failing page. Writes grow sparse files beyond EOF, merge unaligned edge pages through private pinned storage and publish the complete contiguous or scatter/gather range as one anchor transaction. Append uses the serialized EOF as the atomic position reservation.
        """#)

        DocText(#"""
        Resize, clone and positional writes receive the composing system's file-size ceiling explicitly. The whole range is preflighted before publication, including concatenated scatter buffers, so crossing the ceiling cannot commit a prefix. Allocation without length change is one transaction however many holes it covers. Punch-hole in v1 is logical zeroing rather than sector reclamation because committed sectors are never recycled.
        """#)

        DocText("Byte-range locks").docHeading(1).tocID("byte-range-locks")

        DocText(#"""
        Advisory byte-range locks are owned by the individual File handle. Duplicated handles conflict because they are distinct open authority; the inode and process identity are irrelevant. Length zero means through EOF. A shared lock conflicts with an exclusive lock, while a lock by the same owner overlays and canonically splits or replaces its existing coverage.
        """#)

        DocText(#"""
        Waiting requests are private completion reservations. Cancellation works before acquisition only; polling consumes a successful acquisition without deleting byte-range ownership. Close drops the owner's acquired and waiting state. Fixed caller-owned slabs mean exhaustion fails atomically rather than partially changing coverage, and waiters are promoted in ticket order as far as the remaining conflict graph allows.
        """#)

        DocText("Watches").docHeading(1).tocID("watches")

        DocText(#"""
        A Watch is minted under the rights of its Node. File watches require Read; directory watches require Enumerate; recursive watches additionally require Traverse and are invalid on files or links. Events are fixed binary records in caller-pinned queue storage. A short read returns whole records only. Overflow is explicit and never coalesced into a false precise event.
        """#)

        DocText(#"""
        Changes made through the kernel post precise events with rename cookies. Server-originated changes that cannot prove ancestry ask recursive watches to rescan. That distinction is semantic: precision is reported only when the implementation can prove the exact node and name under the watcher's authority.
        """#)

        DocText("File memory versions").docHeading(1).tocID("file-memory-versions")

        DocText(#"""
        `acquireFileMemory` binds a mapping to the file version visible when the mapping is made. Mappings of an unchanged file share the version and its cached pages. A File call that changes the file ends that version for new mappings; existing writable mappings write back into the live file subject to the version rules. File calls flush written mappings first, and a resize or truncating open below a mapped version's size answers Busy.
        """#)

        DocText(#"""
        Writeback must commit before dirty state is cleared. Mutable mappings bind to mount incarnation and anchor generation, not merely a digest, so republishing an old snapshot or reopening after uncertain flush cannot revive an old writer. Whole cached pages are last-writer-wins, but every byte written through either path reaches the file; the implementation does not claim byte-granular coherence the format does not provide.
        """#)

        DocText("Failure composition").docHeading(1).tocID("failure-composition")

        DocText(#"""
        A call reserves its completion before mutation. If the port has no room, the operation is refused before anything changes. Media failure, integrity damage and namespace denial have distinct completion codes. The mount lock does not nest: a user buffer that faults on an unfaulted mapping of the same mount cannot recursively take it, so the copy fails rather than deadlocking. Composition must account for that boundary when choosing file-memory use.
        """#)
    }
}
