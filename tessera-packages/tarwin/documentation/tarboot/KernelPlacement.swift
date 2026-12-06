import DocKit

/// Conceptual contract for tarboot's randomized kernel placement, including
/// the difference between firmware descriptors and physical position weight.
@DocPage(title: "tarboot kernel placement", path: "tarwin/tarboot/kernel-placement")
enum TarbootKernelPlacementGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Kernel placement is a security boundary, not an allocation convenience. Tarwin chooses the kernel's virtual position and physical reservation independently after the exact measured image geometry is known. The virtual position is uniform over the architecture's fixed position set. The physical position is uniform over every aligned position that can hold the complete measured extent in memory tarboot can own, independent of how firmware happened to describe that memory.
        """#)

        DocText("Measure first, reserve second").docHeading(1).tocID("measure-first")

        DocText(#"""
        The loader never chooses an address and then looks for an image that fits it. Authentication, native-image admission, rollback admission and PCR or DICE measurement all complete before geometry is admitted. Only the measured kernel member is inspected for reservation geometry. That geometry carries the exact byte count, strictest alignment and proof that the complete image can occupy one contiguous reservation.
        """#)

        DocText(#"""
        The platform callback receives only that proof-carrying geometry. It cannot substitute a caller-preferred address, reuse the address of a failed boot or round the extent up into memory the kernel did not measure. On UEFI the callback uses boot-services allocation while boot services are live; on the raw payload it selects memory directly from the validated device-tree inventory. In both cases the exact result is pinned in the memory map before any image byte is written.
        """#)

        DocText("Virtual and physical randomness are independent").docHeading(1).tocID("independent-randomness")

        DocText(#"""
        A virtual draw does not reveal or constrain the physical draw. The virtual base is one of 2^18 positions in the kernel's architecture-specific upper-half position set. Because that set is a power of two, the low bits of one conditioned entropy word are already an unbiased index. Physical placement uses separate fresh words and unbiased rejection sampling; a word in the rejection tail is discarded rather than rounded or reused. At most eight physical words are consumed before the boot fails closed.
        """#)

        DocText(#"""
        Raw platform entropy is not used directly as a placement word. tarboot conditions a fresh hardware sample with a domain-separated BLAKE3 derivation and a ratcheting ChaCha stream. This keeps the draw independent of firmware-specific random-number interfaces and prevents the boot-information seed from doubling as placement entropy.
        """#)

        DocText("Descriptors are evidence, not weight").docHeading(1).tocID("descriptor-weight")

        DocText(#"""
        A memory descriptor is only a reporting boundary. Firmware may split one contiguous piece of unallocated conventional memory into adjacent descriptors, while a device tree may split one physical bank into adjacent nodes. Treating each descriptor as an independent candidate pool would omit placements crossing a purely descriptive edge and would overweight memory inside small descriptors. tarboot therefore coalesces adjacent usable memory before counting positions.
        """#)

        DocText(#"""
        The same rule applies in reverse to ownership boundaries. Allocated loader memory, reserved memory, the boot set, trust material, the copied device tree, the measurement log, panic-record storage and the tarboot image itself are exclusions, not placement candidates. A boot-services memory map already represents allocations as non-conventional descriptors; the raw payload carries explicit normalized reservation and pin inventories. Neither form may place the kernel across memory whose ownership is ambiguous.
        """#)

        DocText("Failure and scale behavior").docHeading(1).tocID("failure-scale")

        DocText(#"""
        Placement failure is terminal for the boot attempt. tarboot does not retry with a weaker alignment, reuse a rejected random word, fall back to the beginning of memory or select a smaller kernel extent. Failure after measurement is not a route around randomness; it stops the composition before any kernel byte is staged.
        """#)

        DocText(#"""
        The placement walk is proportional to the memory evidence it reads. Large firmware maps and fragmented device-tree inventories may cost more because there is more evidence, but unrelated boot history, previous attempts and descriptor ordering must not change the distribution or make the operation quadratic. Scale tests exercise thousands of descriptors because boot-time evidence must remain snappy even on machines with highly fragmented firmware maps.
        """#)
    }
}
