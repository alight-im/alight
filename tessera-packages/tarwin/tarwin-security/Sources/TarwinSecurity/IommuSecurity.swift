/// The IOMMU implementations Tarwin's platform requirement admits. The
/// architecture or platform driver establishes which of these exact hardware
/// facts applies; device- or driver-supplied bytes never choose a case.
public enum IommuImplementationEvidence: Equatable, Sendable {
  /// Arm SMMUv3.
  case smmuv3
  /// Intel VT-d 3.0 or later operating in scalable mode.
  case intelVTd3OrLaterScalableMode
  /// AMD-Vi using the v2 page-table format.
  case amdViWithV2PageTables
  /// The RISC-V IOMMU.
  case riscvIommu
  /// Anything else, including an unknown, absent or incorrectly programmed unit.
  case unsupported
}

public func iommuImplementationSupported(
  _ implementation: IommuImplementationEvidence
) -> Bool {
  switch implementation {
  case .smmuv3, .intelVTd3OrLaterScalableMode, .amdViWithV2PageTables, .riscvIommu:
    return true
  case .unsupported:
    return false
  }
}

/// Translation evidence for one device immediately before a driver grant.
/// Section 5.2's fail-closed rule is that a device not behind an IOMMU is
/// never given to a driver. There is intentionally no shared-domain case:
/// sharing one translation domain between devices is not the per-device DMA
/// address space represented by an `IommuDomain`.
public enum DeviceIommuCoverage: Equatable, Sendable {
  /// No supported translation covers this device.
  case none
  /// The device is behind a supported IOMMU but has no independent
  /// translation-domain evidence. This is sufficient placement evidence only
  /// for a device incapable of DMA.
  case behindIommu(IommuImplementationEvidence)
  /// This device has its own translation domain on the named implementation.
  /// It is the only coverage that can confine a DMA-capable device.
  case deviceDomain(IommuImplementationEvidence)
}

/// Typed driver-grant admission. This strengthens the boolean coverage form:
/// every device must be interrupt-remapped and behind a supported IOMMU, and
/// a DMA-capable device must additionally have its own translation domain.
/// Non-DMA devices still require supported IOMMU placement because section
/// 5.2 states the driver-grant prohibition without a DMA-capability exception.
public func deviceDriverGrantSecurityPermitted(
  dmaCapable: Bool,
  coverage: DeviceIommuCoverage,
  interruptRemapped: Bool
) -> Bool {
  guard interruptRemapped else { return false }
  switch coverage {
  case .none:
    return false
  case .behindIommu(let implementation):
    // A device that cannot issue DMA still may not be granted when it is not
    // behind an IOMMU; section 5.2 states that prohibition without a device
    // class exception. It needs no translation domain because it cannot use one.
    return !dmaCapable && iommuImplementationSupported(implementation)
  case .deviceDomain(let implementation):
    return iommuImplementationSupported(implementation)
  }
}
