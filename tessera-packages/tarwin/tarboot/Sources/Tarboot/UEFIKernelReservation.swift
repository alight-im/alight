#if arch(arm64) || arch(riscv64) || (arch(x86_64) && (os(Windows) || TARBOOT_EFI_PE_COFF))

  /// A measured-kernel reservation owned through UEFI boot services.
  ///
  /// The placement token must remain alive until control transfers to the
  /// kernel. It is deliberately noncopyable: duplicating the token would make
  /// the ownership of the physical extent ambiguous. There is intentionally no
  /// release operation on the boot path. Once kernel preparation has started,
  /// failure is terminal rather than a return to a boot menu with memory whose
  /// contents and measurement provenance are uncertain.
  public struct UEFIKernelReservation: ~Copyable {
    /// Firmware proof of the randomized virtual choice and physical allocation.
    public let placement: FirmwareBootServices.Placement
    /// The exact-size view `prepareMeasuredKernelBoot` may install into.
    public let reservation: KernelReservation

    fileprivate init(placement: consuming FirmwareBootServices.Placement, bytes: UInt64) {
      let base = placement.pages.base
      self.placement = placement
      // `reserveUEFIKernel` admits the geometry only when this extent is exact
      // and representable. Firmware identity-maps loader memory before exit.
      self.reservation = KernelReservation(
        memory: UnsafeMutableRawBufferPointer(
          start: UnsafeMutableRawPointer(bitPattern: UInt(base)), count: Int(bytes)),
        virtualBase: self.placement.virtual,
        physicalBase: base)
    }
  }

  /// Reserve exactly the measured kernel geometry through UEFI.
  ///
  /// This is the firmware reservation callback for `prepareMeasuredKernelBoot`.
  /// It performs no image inspection itself: the proof-carrying geometry has
  /// already been derived from the authenticated and measured kernel member.
  /// The byte count must be a nonzero whole number of UEFI 4 KiB pages and the
  /// strictest image alignment must be a power of two no smaller than 4 KiB.
  /// `reserveImage` then makes independent fresh-RNG virtual and physical
  /// choices; accepting or substituting a caller-provided address here would
  /// violate §7.6.
  @unsafe public func reserveUEFIKernel(
    geometry: MeasuredKernelGeometry,
    firmware: borrowing FirmwareBootServices,
    virtualRegion: Range<UInt64>,
    map: UnsafeMutableRawBufferPointer,
    into regions: inout UnsafeMutableBufferPointer<FirmwareRegion>
  ) -> UEFIKernelReservation? {
    guard geometry.bytes > 0, geometry.bytes & 4095 == 0,
      geometry.bytes <= UInt64(Int.max), geometry.bytes >> 12 <= UInt64(UInt.max),
      geometry.alignment >= 4096, geometry.alignment & (geometry.alignment - 1) == 0
    else { return nil }
    let pages = UInt(geometry.bytes >> 12)
    guard let placement = firmware.reserveImage(
      count: pages, alignment: geometry.alignment,
      virtualRegion: virtualRegion, map: map, into: &regions),
      placement.pages.length == geometry.bytes,
      placement.pages.base & (geometry.alignment - 1) == 0,
      placement.virtual & (geometry.alignment - 1) == 0
    else { return nil }
    return UEFIKernelReservation(placement: placement, bytes: geometry.bytes)
  }
#endif
