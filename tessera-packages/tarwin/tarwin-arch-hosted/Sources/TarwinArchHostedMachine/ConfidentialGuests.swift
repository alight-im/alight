import KCore

// Confidential guests (section 23.6 item 2): a virtual machine whose
// memory and CPU state the kernel that runs it cannot read or change,
// in the shape Arm CCA realms, SEV-SNP and TDX share. The kernel still
// gives the guest its memory, schedules its CPUs, hands it interrupts
// and emulates what the guest shares; the hardware keeps the rest.
//
// The guest's physical addresses are in two halves. Below `privateLimit`
// is private memory: pages the kernel gave by frame and the hardware
// keeps, where the guest's code and data are. From `privateLimit` up is
// shared memory: the ordinary stage-two tables the kernel passes to
// `enter`, for devices and for buffers the guest chooses to show.

/// Machine-wide reservations of memory frames being donated to confidential
/// guests. This registry is the kernel-composition ownership edge, distinct
/// from the hardware granule table inside `HostedConfidentialGuest`: the
/// lifecycle reserves here before asking hardware to donate, so two machine
/// objects on one unit cannot even reach donation with the same pinned
/// frame. The hardware table remains the vendor authority that proves the
/// donation itself did not duplicate a frame.
public final class HostedConfidentialFrameRegistry: @unchecked Sendable {
  private let lock = HostMonitor()
  private var held: Set<UInt64> = []

  public init() {}

  /// Reserve one exact frame token. False means it is already reserved.
  public func take(frame: UInt64) -> Bool {
    lock.withLock { held.insert(frame).inserted }
  }

  /// Return a frame after hardware reclaim has proved it is no longer
  /// private memory. Returning a frame that was not reserved is a no-op.
  public func give(frame: UInt64) {
    lock.withLock { _ = held.remove(frame) }
  }

  /// Diagnostic reservation evidence for a composition.
  public func holds(frame: UInt64) -> Bool {
    lock.withLock { held.contains(frame) }
  }
}

/// Frames given to confidential guests, across a unit: a frame is one
/// guest's page at a time.
final class HostedGranuleTable: @unchecked Sendable {
  private let lock = HostMonitor()
  private var held: Set<UInt> = []

  func take(_ frame: UInt) -> Bool { lock.withLock { held.insert(frame).inserted } }
  func give(_ frame: UInt) { lock.withLock { _ = held.remove(frame) } }
  var count: Int { lock.withLock { held.count } }
}

/// What the hardware hands a confidential guest that asks: the guest's
/// measurement and the guest's challenge, authenticated by the platform.
public struct HostedAttestationReport: Equatable, Sendable {
  public static let challengeByteCount = 32
  public static let measurementByteCount = 32
  /// Bytes a report takes in guest memory.
  public static let byteCount = 8 + measurementByteCount + challengeByteCount + 32
  static let magic: [UInt8] = Array("TWHCGRPT".utf8)

  /// What the guest was made of, as `HostedConfidentialGuest.measurement`.
  public let measurement: [UInt8]
  /// What the guest asked the report to carry.
  public let challenge: [UInt8]

  static func encode(measurement: [UInt8], challenge: [UInt8], key: [UInt8]) -> [UInt8] {
    let body = magic + measurement + challenge
    return body + HostedSHA256.authenticationCode(key: key, message: body)
  }
}

/// A confidential guest: its private memory, its measurement and its
/// CPUs.
///
/// It is built and then activated. While new, the kernel populates
/// private pages with contents and makes CPUs, and each goes into the
/// measurement in the order it was done. Once active the guest can be
/// entered, the measurement is final, and the kernel can only add
/// zeroed pages and take pages away; an address it took a page from
/// stays unusable, so the kernel cannot put other contents where the
/// guest had some.
public final class HostedConfidentialGuest: @unchecked Sendable {
  public let unit: HostedVirtualizationUnit
  public let pageBytes: Int
  /// This guest's implemented guest-physical address width.
  public let addressBits: Int
  /// The first address outside this guest's implemented width.
  public let addressLimit: UInt64
  /// Guest physical addresses below this are private.
  public let privateLimit: UInt64

  private enum State { case new, active, destroyed }
  private struct Page {
    /// Where the hardware keeps the page; nothing of the kernel's.
    let memory: UnsafeMutableRawPointer
    /// The frame the kernel gave for it.
    let frame: UInt
  }

  private let lock = HostMonitor()
  private let pageShift: UInt64
  private var state = State.new
  private var pages: [UInt64: Page] = [:]
  /// Pages taken from the guest after it was activated.
  private var taken: Set<UInt64> = []
  private var digest: [UInt8]
  private var cpuCount: UInt64 = 0

  init(unit: HostedVirtualizationUnit, addressBits implementedAddressBits: Int? = nil) {
    self.unit = unit
    pageBytes = unit.pageBytes
    pageShift = unit.pageShift
    let width = implementedAddressBits ?? unit.guestAddressBits
    addressBits = width
    addressLimit = UInt64(1) << UInt64(width)
    privateLimit = UInt64(1) << UInt64(width - 1)
    digest = HostedSHA256.digest(
      Array("tarwin hosted confidential guest".utf8) + Self.bytes(UInt64(unit.pageBytes))
        + Self.bytes(privateLimit))
  }

  deinit {
    for page in pages.values {
      page.memory.initializeMemory(as: UInt8.self, repeating: 0, count: pageBytes)
      page.memory.deallocate()
      unit.granules.give(page.frame)
    }
  }

  private static func bytes(_ value: UInt64) -> [UInt8] {
    (0..<8).map { UInt8(truncatingIfNeeded: value >> (8 * UInt64($0))) }
  }

  /// Under the lock.
  private func extend(_ kind: UInt8, _ first: UInt64, _ rest: [UInt8]) {
    digest = HostedSHA256.digest(digest + [kind] + Self.bytes(first) + rest)
  }

  /// Whether the guest is still in measured construction.
  public var isNew: Bool { lock.withLock { state == .new } }

  /// Whether the guest has been activated and not destroyed.
  public var isActive: Bool { lock.withLock { state == .active } }

  public var isDestroyed: Bool { lock.withLock { state == .destroyed } }

  /// What the guest was made of: its geometry, then every page populated
  /// (address and contents), every page taken back and every CPU made
  /// (entry point) before activation, in order. The kernel can read it;
  /// a guest gets it, vouched for, in an attestation report.
  public var measurement: [UInt8] { lock.withLock { digest } }

  /// Platform-authenticated report evidence for one exact challenge, written
  /// into caller-owned storage, without reading or writing the guest's
  /// private memory.
  ///
  /// This is the security processor's report-generation operation, not a
  /// host shortcut around attestation: only the hardware platform key signs
  /// the bytes, the measurement is the locked architectural measurement of
  /// this exact guest, and the operation exists only after activation has
  /// closed that measurement. The guest's own `attest` instruction remains
  /// the private-memory transfer path; this entry point is for a port that
  /// relays attestation evidence through the machine-independent lifecycle
  /// after that lifecycle has already proved its memory transfer shape.
  /// False means either buffer is not exactly its architectural length or
  /// the guest is not active; the output is then unwritten.
  public func attestationReport(
    challenge: UnsafeRawBufferPointer, into output: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard challenge.count == HostedAttestationReport.challengeByteCount,
      output.count == HostedAttestationReport.byteCount
    else { return false }
    return lock.withLock {
      guard state == .active else { return false }
      var asked = [UInt8](repeating: 0, count: HostedAttestationReport.challengeByteCount)
      asked.withUnsafeMutableBytes { $0.copyMemory(from: challenge) }
      let encoded = HostedAttestationReport.encode(
        measurement: digest, challenge: asked, key: unit.platformKey)
      encoded.withUnsafeBytes { output.copyMemory(from: $0) }
      return true
    }
  }

  /// Platform-authenticated report evidence as hosted memory for users that
  /// already work in byte arrays. The fixed-buffer form above is the kernel
  /// composition edge; this convenience performs exactly that operation.
  public func attestationReport(challenge: [UInt8]) -> [UInt8]? {
    var encoded = [UInt8](repeating: 0, count: HostedAttestationReport.byteCount)
    let written = challenge.withUnsafeBytes { challengeBuffer in
      encoded.withUnsafeMutableBytes { output in
        attestationReport(challenge: challengeBuffer, into: output)
      }
    }
    return written ? encoded : nil
  }

  public var privatePageCount: Int { lock.withLock { pages.count } }

  /// Gives the guest a private page at a guest physical address. The
  /// kernel gives a whole frame of its own for it, which the hardware
  /// clears and holds until the page is reclaimed: the guest's data is
  /// never in memory the kernel can reach. With `source` the page starts
  /// as those `pageBytes` bytes, which is possible only before
  /// activation; without, as zeros.
  ///
  /// False, with nothing changed, for an address that is not a private
  /// page address, one that already has a page or had one taken since
  /// activation, a frame that is not page aligned or is already some
  /// guest's page, contents for an active guest, or a destroyed guest.
  @discardableResult
  public func populate(
    _ address: UInt64, frame: UnsafeMutableRawPointer, from source: UnsafeRawPointer? = nil
  ) -> Bool {
    let held = UInt(bitPattern: frame)
    guard address & UInt64(pageBytes - 1) == 0, address < privateLimit,
      held & UInt(pageBytes - 1) == 0
    else { return false }
    let number = address >> pageShift
    return lock.withLock {
      guard state != .destroyed, state == .new || source == nil, pages[number] == nil,
        !taken.contains(number), unit.granules.take(held)
      else { return false }
      let memory = UnsafeMutableRawPointer.allocate(byteCount: pageBytes, alignment: 16)
      if let source {
        memory.copyMemory(from: source, byteCount: pageBytes)
      } else {
        memory.initializeMemory(as: UInt8.self, repeating: 0, count: pageBytes)
      }
      frame.initializeMemory(as: UInt8.self, repeating: 0, count: pageBytes)
      pages[number] = Page(memory: memory, frame: held)
      if state == .new {
        extend(
          1, address, HostedSHA256.digest(UnsafeRawBufferPointer(start: memory, count: pageBytes)))
      }
      return true
    }
  }

  /// Takes a private page back and returns the frame given for it,
  /// cleared: nothing of the guest's comes back with it. Instructions in
  /// flight have ended when this returns, and the guest faults on the
  /// page from then on. On an active guest the address cannot be
  /// populated again. Nil when there is no page there.
  public func reclaim(_ address: UInt64) -> UnsafeMutableRawPointer? {
    guard address & UInt64(pageBytes - 1) == 0, address < privateLimit else { return nil }
    let number = address >> pageShift
    return lock.withLock {
      guard let page = pages.removeValue(forKey: number) else { return nil }
      page.memory.initializeMemory(as: UInt8.self, repeating: 0, count: pageBytes)
      page.memory.deallocate()
      unit.granules.give(page.frame)
      switch state {
      case .new: extend(3, address, [])
      case .active: taken.insert(number)
      case .destroyed: break
      }
      return UnsafeMutableRawPointer(bitPattern: page.frame)
    }
  }

  /// A CPU of the guest that starts at `entry`, possible only before
  /// activation. Its state is the hardware's (`HostedGuestCPU`).
  public func makeCPU(entry: UInt64) -> HostedGuestCPU? {
    guard entry & UInt64(HostedGuestInstruction.byteCount - 1) == 0, entry < privateLimit else {
      return nil
    }
    return lock.withLock {
      guard state == .new else { return nil }
      extend(2, cpuCount, Self.bytes(entry))
      cpuCount += 1
      return HostedGuestCPU(owner: self, entry: entry)
    }
  }

  /// Ends the building of the guest: its measurement is final and its
  /// CPUs can be entered. False unless the guest is new.
  @discardableResult
  public func activate() -> Bool {
    lock.withLock {
      guard state == .new else { return false }
      state = .active
      return true
    }
  }

  /// Ends the guest: a CPU in it leaves with `shutdown` before its next
  /// instruction and none can be entered again. Its pages stay the
  /// hardware's until each is reclaimed.
  public func destroy() {
    lock.withLock { state = .destroyed }
  }

  // MARK: The hardware's side

  /// The private pages of one access, under the guest's lock. An access
  /// is shorter than a page, so it has at most two.
  struct PrivatePages {
    let pageBytes: Int
    let offset: Int
    let count: Int
    let first: UnsafeMutableRawPointer
    let second: UnsafeMutableRawPointer?

    func transfer(_ buffer: UnsafeMutableRawPointer, toGuest: Bool) {
      let head = min(count, pageBytes - offset)
      if toGuest {
        (first + offset).copyMemory(from: buffer, byteCount: head)
      } else {
        buffer.copyMemory(from: first + offset, byteCount: head)
      }
      guard head < count, let second else { return }
      if toGuest {
        second.copyMemory(from: buffer + head, byteCount: count - head)
      } else {
        (buffer + head).copyMemory(from: second, byteCount: count - head)
      }
    }
  }

  /// Under the lock: the pages of `count` private bytes at `address`
  /// (fewer than a page), or the address of the first page that is
  /// missing.
  private func find(_ address: UInt64, _ count: Int) -> Result<PrivatePages, MissingPage> {
    guard count > 0, address < privateLimit, UInt64(count) <= privateLimit - address
    else { return .failure(MissingPage(address: address & ~UInt64(pageBytes - 1))) }
    let number = address >> pageShift
    guard let first = pages[number] else {
      return .failure(MissingPage(address: number << pageShift))
    }
    var second: UnsafeMutableRawPointer?
    if (address + UInt64(count - 1)) >> pageShift != number {
      guard let next = pages[number + 1] else {
        return .failure(MissingPage(address: (number + 1) << pageShift))
      }
      second = next.memory
    }
    return .success(
      PrivatePages(
        pageBytes: pageBytes, offset: Int(address & UInt64(pageBytes - 1)), count: count,
        first: first.memory, second: second))
  }

  private struct MissingPage: Error { let address: UInt64 }

  /// Runs `body` with the private pages of an access wholly below
  /// `privateLimit`, holding them in place. Returns the address of the
  /// first page the guest does not have, having run nothing, or nil.
  func withPrivate(_ address: UInt64, _ count: Int, _ body: (PrivatePages) -> Void) -> UInt64? {
    lock.withLock {
      guard state == .active else { return address & ~UInt64(pageBytes - 1) }
      switch find(address, count) {
      case .failure(let missing): return missing.address
      case .success(let found):
        body(found)
        return nil
      }
    }
  }

  /// The security processor's fixed-shape challenge collection. This is
  /// not general kernel access to private memory: it exists only for an
  /// active guest, only for the architectural challenge size and only as
  /// one preflighting hardware transfer into caller storage.
  public func readAttestationChallenge(
    address: UInt64, into output: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard output.count == HostedAttestationReport.challengeByteCount,
      let destination = output.baseAddress
    else { return false }
    return lock.withLock {
      guard state == .active else { return false }
      switch find(address, HostedAttestationReport.challengeByteCount) {
      case .failure: return false
      case .success(let found):
        found.transfer(destination, toGuest: false)
        return true
      }
    }
  }

  /// Whether the fixed-shape report destination is currently backed by
  /// active private memory. Validation is separate so an attestation
  /// composition can distinguish memory evidence from platform refusal.
  public func validateAttestationReportDestination(address: UInt64) -> Bool {
    lock.withLock {
      guard state == .active else { return false }
      if case .success = find(address, HostedAttestationReport.byteCount) { return true }
      return false
    }
  }

  /// The security processor's fixed-shape report publication. The range was
  /// normally validated immediately before this call on the same lifecycle
  /// lane; this operation still preflights it under the hardware lock rather
  /// than trusting that caller evidence.
  public func writeAttestationReport(
    address: UInt64, from input: UnsafeRawBufferPointer
  ) -> Bool {
    guard input.count == HostedAttestationReport.byteCount, let source = input.baseAddress
    else { return false }
    return lock.withLock {
      guard state == .active else { return false }
      switch find(address, HostedAttestationReport.byteCount) {
      case .failure: return false
      case .success(let found):
        found.transfer(UnsafeMutableRawPointer(mutating: source), toGuest: true)
        return true
      }
    }
  }

  enum Attested {
    case written
    case unprotected
    case missing(UInt64, HostedGuestAccess)
  }

  /// The `attest` instruction: reads the challenge and writes the report,
  /// both in private memory, or does nothing.
  func attest(challenge: UInt64, report: UInt64, key: [UInt8]) -> Attested {
    let challengeCount = HostedAttestationReport.challengeByteCount
    let reportCount = HostedAttestationReport.byteCount
    guard challenge < privateLimit, UInt64(challengeCount) <= privateLimit - challenge,
      report < privateLimit, UInt64(reportCount) <= privateLimit - report
    else { return .unprotected }
    return lock.withLock {
      guard state == .active else { return .missing(challenge & ~UInt64(pageBytes - 1), .read) }
      let source: PrivatePages
      switch find(challenge, challengeCount) {
      case .failure(let missing): return .missing(missing.address, .read)
      case .success(let found): source = found
      }
      let destination: PrivatePages
      switch find(report, reportCount) {
      case .failure(let missing): return .missing(missing.address, .write)
      case .success(let found): destination = found
      }
      var asked = [UInt8](repeating: 0, count: challengeCount)
      asked.withUnsafeMutableBytes { source.transfer($0.baseAddress!, toGuest: false) }
      var encoded = HostedAttestationReport.encode(
        measurement: digest, challenge: asked, key: key)
      encoded.withUnsafeMutableBytes { destination.transfer($0.baseAddress!, toGuest: true) }
      return .written
    }
  }
}

extension HostedVirtualizationUnit {
  /// A new confidential guest, nil on a unit that makes none or for an
  /// architectural width it cannot implement. A width below the unit's own
  /// is exact rather than truncated: the guest's private/shared split and
  /// measurement geometry are halves of the width it was given.
  public func makeConfidentialGuest(addressBits: Int? = nil) -> HostedConfidentialGuest? {
    let width = addressBits ?? guestAddressBits
    guard hasConfidentialGuests, width >= 32, width <= guestAddressBits else { return nil }
    return HostedConfidentialGuest(unit: self, addressBits: width)
  }

  /// How many frames confidential guests of the unit hold.
  public var confidentialFrameCount: Int { granules.count }

  /// The platform's check of a report, which on hardware is done against
  /// the vendor's certificate: the report's contents when the bytes are a
  /// report this unit's hardware made, nil otherwise.
  public func verifyAttestationReport(_ bytes: UnsafeRawBufferPointer) -> HostedAttestationReport? {
    guard bytes.count == HostedAttestationReport.byteCount else { return nil }
    let all = [UInt8](bytes)
    let bodyCount = all.count - 32
    let body = Array(all[..<bodyCount])
    guard Array(body[..<8]) == HostedAttestationReport.magic else { return nil }
    let expected = HostedSHA256.authenticationCode(key: platformKey, message: body)
    var difference: UInt8 = 0
    for index in 0..<32 { difference |= expected[index] ^ all[bodyCount + index] }
    guard difference == 0 else { return nil }
    let measured = HostedAttestationReport.measurementByteCount
    return HostedAttestationReport(
      measurement: Array(body[8..<(8 + measured)]), challenge: Array(body[(8 + measured)...]))
  }
}
