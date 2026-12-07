// §23.6 confidential guest physical-memory geometry. This small value is
// independent of the confidential lifecycle so ordinary stage-two address
// spaces can enforce the same architectural private/shared boundary without
// depending on donation, measurement or attestation machinery.

/// The private-memory geometry of one confidential virtual machine.
///
/// Guest physical addresses below `privateLimit` name confidential private
/// memory. Addresses at and above it are shared memory owned by the ordinary
/// stage-two mapping machinery and are never inserted into this lifecycle.
/// The split is architectural machine input: confusing the two would either
/// let host memory become private without donation or make shared device
/// memory subject to confidential-memory reclaim rules.
public struct ConfidentialGuestGeometry: Equatable, Sendable {
  public let pageBytes: UInt64
  public let pageShift: UInt64
  public let privateLimit: UInt64
  public let addressBits: UInt64

  /// Create validated geometry. Tarwin's kernel page sizes are 4 KiB and
  /// 16 KiB; confidential frame alignment is the machine page size. The
  /// private/shared split is architectural and fixed at one half of the
  /// admitted address width, matching the hosted confidential-machine model:
  /// there is no guest-side conversion protocol and no VMM-chosen boundary.
  /// Zero private or shared memory is not a confidential guest.
  public init?(pageBytes: UInt64, privateLimit: UInt64, addressBits: UInt64) {
    guard pageBytes == 4096 || pageBytes == 16384,
      addressBits >= 32 && addressBits <= 52,
      privateLimit == UInt64(1) << (addressBits - 1),
      privateLimit & (pageBytes - 1) == 0
    else { return nil }
    self.pageBytes = pageBytes
    pageShift = pageBytes == 4096 ? 12 : 14
    self.privateLimit = privateLimit
    self.addressBits = addressBits
  }

  /// Whether `address` is the naturally aligned base of one private page.
  public func isPrivatePageBase(_ address: UInt64) -> Bool {
    address & (pageBytes - 1) == 0 && address < privateLimit
  }

  /// Whether the half-open byte range is wholly inside private memory,
  /// without overflowing the address arithmetic.
  public func isPrivateRange(base: UInt64, length: UInt64) -> Bool {
    length != 0 && base < privateLimit && length <= privateLimit - base
  }

  /// The first guest physical address outside this machine's admitted width.
  /// It cannot overflow because geometry validation caps the width at 52.
  public var addressLimit: UInt64 { UInt64(1) << addressBits }

  /// Whether the half-open byte range is wholly inside shared memory and the
  /// admitted guest address width. Ordinary stage-two mappings of a
  /// confidential machine must satisfy this predicate: a mapping below
  /// `privateLimit` would bypass donation, measurement, tombstones and
  /// private-frame ownership, while a range straddling the boundary would be
  /// half confidential and half host memory rather than one coherent object.
  public func isSharedRange(base: UInt64, length: UInt64) -> Bool {
    length != 0 && base >= privateLimit && base < addressLimit
      && length <= addressLimit - base
  }
}

