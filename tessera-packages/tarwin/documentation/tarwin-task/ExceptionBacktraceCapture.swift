import DocKit

/// Conceptual documentation for bounded frame-pointer capture in synchronous
/// exception messages.
@DocPage(title: "Exception backtrace capture", path: "tarwin/task/exception-backtrace-capture")
enum ExceptionBacktraceCaptureGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Tarwin synchronous exception messages carry a backtrace derived from frame pointers. `FramePointerBacktrace` is the kernel-side capture boundary for that requirement: it validates the architectural frame chain, writes only caller-pinned fixed storage and never dereferences process memory directly. The memory owner supplies a fault-safe exact word read, so a damaged or unmapped frame chain cannot become a kernel fault or prevent the exception itself from being delivered.
        """#)

        DocText("Architectural frame records").docHeading(1).tocID("architectural-frame-records")

        DocText(#"""
        The first element of the output is always the interrupted program counter supplied by the trap frame. Subsequent elements are return addresses proved by frame records. aarch64 and x64 store the caller frame pointer and return address in adjacent words at the frame pointer. rv64 stores them below the frame pointer, at `fp - 16` and `fp - 8`. The capture API takes the ISA explicitly; layout is architectural evidence and is never inferred from the host that compiled the kernel code.
        """#)

        DocText(#"""
        Frame pointers must satisfy the ISA alignment, frame-record address arithmetic must not wrap, every return address must be nonzero and every nonempty caller frame pointer must be strictly higher than its callee. Tarwin user stacks grow downward, so strict increase is the valid-chain shape. It is also the fixed-storage cycle proof: a cyclic or corrupted chain ends as `invalidFrameChain` rather than looping forever.
        """#)

        DocText(#"""
        The register payload is the authority for that starting state once trap entry has made it. `ExceptionCapture` validates the canonical per-ISA register shape and requires the separately decoded interrupted program counter and frame-pointer arguments to equal the snapshot's control words before it reads even one frame record. A disagreement is malformed trap evidence, not a merely incomplete backtrace: routing it would combine registers from one transcription with a backtrace from another.
        """#)

        DocText("Bounded evidence, not delivery failure").docHeading(1).tocID("bounded-evidence-not-delivery-failure")

        DocText(#"""
        Kernel backtrace storage is fixed. If that storage fills, capture stops as `outputFull` before reading another frame record. If memory is unreadable, alignment or arithmetic is wrong, or a chain edge is invalid, capture preserves the exact prefix already proved and names the terminator. These outcomes are diagnostic evidence, not reasons to drop the exception. `ExceptionCapture.message` therefore returns both the routable `ExceptionMessage` and the `FrameBacktraceCapture` terminator while borrowing only the written prefix.
        """#)

        DocText(#"""
        The memory owner's read closure is part of the security boundary. It must read one whole user word of the faulting process through the kernel's expected-fault copy mechanism and return nil if any byte is unavailable. The unwinder validates geometry before every read and never assumes that user memory remains stable after the copy; each word is independent evidence copied into kernel execution state.
        """#)

        DocText("Scale boundary").docHeading(1).tocID("scale-boundary")

        DocText(#"""
        Capture cost is proportional only to the number of frames written to the fixed output, never to process memory size, thread population or total stack depth. There is no recursion and no allocation. The deep-chain test drives 512 valid frames while a 256-word output truncates exactly at its capacity and leaves the unread caller records untouched.
        """#)
    }
}
