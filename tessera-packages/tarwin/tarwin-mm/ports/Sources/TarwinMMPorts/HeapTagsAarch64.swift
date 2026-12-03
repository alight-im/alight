#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  import TarwinArchAarch64
  import TarwinMM

  // The tagged kernel heap on aarch64 (Tarwin section 14.3): "On CPUs with
  // MTE, the kernel heap is tagged with random tags, retagged on free, and
  // checked synchronously."
  //
  // The heap asks its `MemoryTagPlatform` for two things. A random tag comes
  // from IRG, whose generator `armStartKernelHeapTagging` seeds on each
  // processor. A tag is stored on memory with STG, one granule at a time,
  // through the untagged address the heap gives: kernel-half addresses carry
  // the match-all tag of TCMA1 (AR-036), so the store itself, like the
  // heap's zero fill, is never checked.

  /// The tag the kernel half's untagged addresses carry. IRG is told never
  /// to produce it, so a draw is always a checked tag.
  private let kernelMatchAllTag: UInt16 = 15

  /// Any canonical kernel address: IRG reads only the generator and the
  /// exclusion mask, and returns its operand with the tag inserted.
  private let drawOperand: UInt64 = 0xffff_8000_0000_0000

  /// Turn the calling processor's kernel tag checking on and seed its tag
  /// generator. Every processor runs this before it uses the tagged heap,
  /// after the composition has proved memory tagging machine-wide, programmed
  /// the tagged memory attributes and translation control
  /// (`ArmEL2TranslationConfiguration` with `.mte2`) and mapped the heap's
  /// memory tagged. `seed` is 16 bits of the kernel's entropy, a different
  /// draw for each processor, and not zero.
  ///
  /// False, with checking off, when the machine has no memory tagging or a
  /// register did not take its value; the heap policy is then the quarantine.
  @_semantics("tarwin.context.any")
  public func armStartKernelHeapTagging(
    machineWideFeatures: ArmOptionalProcessorFeatures, seed: UInt16
  ) -> Bool {
    guard machineWideFeatures.contains(.mte2), seed != 0,
      armMTEWriteRandomTagState(
        tag: 0, seed: seed, excludedTagMask: UInt16(1) << kernelMatchAllTag, random: false),
      armMTEWriteKernelTagCheckMode(.synchronous, machineWideFeatures: machineWideFeatures)
    else { return false }
    armMTEWriteTagCheckOverride(suppressed: false)
    return true
  }

  /// The tagging the heap is constructed with (`HeapArena`,
  /// `LargeObjectAllocator`, `TarwinKernelAllocator`, as `tags:`) once
  /// `armStartKernelHeapTagging` has returned true on the boot processor.
  @_semantics("tarwin.context.any")
  public func armHeapTagPlatform() -> MemoryTagPlatform {
    // Invariant: Neither callback uses its context pointer, which stays nil.
    unsafe MemoryTagPlatform(
      draw: { _ in
        guard let tagged = armMTEGenerateTaggedAddress(drawOperand) else { return 0 }
        return armMTETagOf(tagged)
      },
      store: { _, address, length, tag in
        var granule = UInt64(address)
        let end = granule &+ UInt64(length)
        while granule < end {
          // The heap gives whole granules of its own tagged memory and a
          // four-bit tag, so the store is never refused.
          _ = armMTEStoreTagGranule(at: granule, tag: tag)
          granule &+= armMTEGranuleBytes
        }
      })
  }
#endif
