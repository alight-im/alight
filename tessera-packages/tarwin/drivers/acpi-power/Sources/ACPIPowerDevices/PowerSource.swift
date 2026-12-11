// Runtime power-source control objects (ACPI `_PCS` and `_PST`): exact
// firmware evidence for adapters and other power sources, kept separate
// from the static `_PIF` topology scan and the mutable `_PSR` online bit.

import TarwinDeviceKit

/// What `_PCS` returns: the power source's present rated output in
/// milliwatts. `UInt32.max` is ACPI's unavailable marker and is preserved,
/// not rewritten as zero.
public struct PowerSourceCurrentStatus: Equatable, Sendable {
  public static let unavailableOutput: UInt32 = 0xffff_ffff

  public let currentOutputMilliwatts: UInt32

  public init(_ elements: [ACPIObject]) throws(DriverError) {
    guard elements.count == 3, try dword(elements[0], "_PCS") == 1,
      try dword(elements[1], "_PCS") == 0
    else { throw ACPIPowerRefusal.shape("_PCS") }
    currentOutputMilliwatts = try dword(elements[2], "_PCS")
  }

  public var outputIsUnavailable: Bool { currentOutputMilliwatts == Self.unavailableOutput }
}

/// The threshold identifier `_PST` programs.
public enum PowerSourceThreshold: UInt32, Equatable, Sendable {
  /// Clear every power-source threshold trip point. The value must be zero.
  case clearAll = 0
  /// Program the present output-power threshold.
  case currentOutputPower = 1
}

/// Static `_PIF` evidence for one power source. Power values are exact
/// milliwatt DWORDs and `UInt32.max` remains ACPI's unavailable marker.
public struct PowerSourceInformation: Equatable, Sendable {
  public static let unavailablePower: UInt32 = 0xffff_ffff

  public let stateBits: UInt32
  public let maximumOutputMilliwatts: UInt32
  public let maximumInputMilliwatts: UInt32
  public let model: [UInt8]
  public let serial: [UInt8]
  public let oem: [UInt8]

  public init(_ elements: [ACPIObject]) throws(DriverError) {
    guard elements.count == 6 else { throw ACPIPowerRefusal.shape("_PIF") }
    stateBits = try dword(elements[0], "_PIF")
    maximumOutputMilliwatts = try dword(elements[1], "_PIF")
    maximumInputMilliwatts = try dword(elements[2], "_PIF")
    // Only redundancy and sharing across machines are defined.
    guard stateBits & ~UInt32(3) == 0 else { throw ACPIPowerRefusal.shape("_PIF") }
    func identity(_ index: Int) throws(DriverError) -> [UInt8] {
      guard case .text(let bytes) = elements[index], !bytes.contains(0) else {
        throw ACPIPowerRefusal.shape("_PIF")
      }
      return bytes
    }
    model = try identity(3)
    serial = try identity(4)
    oem = try identity(5)
  }

  public var redundant: Bool { stateBits & 1 != 0 }
  public var sharedAcrossMachines: Bool { stateBits & 2 != 0 }
  public var outputIsUnavailable: Bool { maximumOutputMilliwatts == Self.unavailablePower }
  public var inputIsUnavailable: Bool { maximumInputMilliwatts == Self.unavailablePower }
}

/// Exact namespace paths in one power-source reference list (`_PCL` or
/// `_PRL`). The platform namespace scan validates the kind of node each path
/// names; the driver preserves the firmware order and duplicates exactly.
func powerSourceReferencePaths(_ elements: [ACPIObject], _ method: String) throws(DriverError)
  -> [String]
{
  var paths: [String] = []
  paths.reserveCapacity(elements.count)
  for element in elements {
    guard case .reference(let path) = element, !path.isEmpty else {
      throw ACPIPowerRefusal.shape(method)
    }
    paths.append(path)
  }
  return paths
}
