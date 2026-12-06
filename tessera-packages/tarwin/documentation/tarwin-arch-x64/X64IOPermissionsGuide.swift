import DocKit

/// Conceptual documentation for the x64 task-state I/O permission bitmap.
@DocPage(title: "x64 I/O permissions", path: "tarwin/arch-x64/io-permissions")
enum X64IOPermissionsGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        x64 I/O ports are a separate architectural address space; page permissions cannot express them. In long mode the processor consults the current task-state segment's I/O permission bitmap for a user-mode port access when IOPL does not already permit it. A clear bit permits the port and a set bit refuses it with #GP. Tarwin's architecture package owns exact serialization and mutation of that bitmap. Port ownership, driver entitlements, thread policy and the context-switch decision to publish a different bitmap remain composition work.
        """#)

        DocText("Only complete bitmaps are composed").docHeading(1).tocID("complete-bitmaps")

        DocText(#"""
        The architecture permits partial I/O bitmaps, but their edge behavior is a trap for policy: a two- or four-byte IN or OUT that crosses the end of the bitmap has semantics no driver contract should depend on. Tarwin therefore composes only two shapes. A 104-byte TSS with descriptor limit 103 has no bitmap and permits no user port. A complete TSS has all 8,192 permission bytes immediately after those 104 bytes, followed by the required all-ones terminator byte, for descriptor limit 8,296. Intermediate limits are malformed composition, not a smaller grant.
        """#)

        DocText(#"""
        Initialization is fail-closed: every permission bit and the terminator are set. Composition clears exactly the ports owned by the thread that may run user code on the CPU. The terminator is checked before every read, mutation or copy; if it has been corrupted, the bitmap is malformed evidence and no partial repair is attempted.
        """#)

        DocText("Access width is part of the permission").docHeading(1).tocID("access-width")

        DocText(#"""
        The processor checks every port byte touched by an IN or OUT. A four-byte access is not equivalent to permission on its first port. `x64IOPortAccessAllowed` consequently requires every byte in the contiguous span to be clear, rejects widths other than one, two or four, and rejects a wide access that would wrap beyond port 65,535. This matches the architectural behavior drivers rely on while keeping wraparound machine behavior out of Tarwin's contract.
        """#)

        DocText(#"""
        Range mutation uses the same model. It validates the complete range before changing a bit, writes whole bytes where possible and preserves neighboring permissions in partial bytes. An overflowing or malformed range touches nothing. Copying a bitmap requires two non-overlapping complete images because the architecture layer does not invent memmove ordering semantics for overlapping copies.
        """#)

        DocText("Publication is separate from serialization").docHeading(1).tocID("publication")

        DocText(#"""
        `x64WriteTSSWithIOPermissions` writes the base TSS and the fail-closed bitmap in one contiguous caller-pinned image, but hardware does not use it merely because the bytes exist. Publication requires the matching complete-bitmap descriptor limit in the GDT and a task-register reload owned by CPU or thread composition. That separation keeps byte serialization testable while leaving live CPU state transitions validate-then-write at their real owner.
        """#)

        DocText(#"""
        Host tests cover initial refusal of every port, exact partial-byte range behavior, malformed-range non-mutation, terminator corruption, wide-access edges at the top of the port space, copy overlap refusal, complete TSS placement and a whole-port-space scale walk. They are behavioral evidence for the serialization and permission algebra. A QEMU or hardware probe is still needed for live user-mode delivery once composition publishes the first real port grant.
        """#)
    }
}
