import TarwinSecurity

/// What a translation-table word means to the hardware, read straight from
/// the architecture's entry format. This is the harness's own reading and
/// shares nothing with the kernel's decoder: where the kernel refuses an
/// encoding as reserved, this reads the bits a processor would act on, so an
/// accepted word is always judged by what it grants.
enum HardwareEntry: Equatable {
  /// The processor ignores the word.
  case ignored
  /// The word names a next-level table.
  case table(UInt64)
  case leaf(HardwareLeaf)
}

struct HardwareLeaf: Equatable {
  var address: UInt64
  var byteCount: UInt64
  /// Some privilege level can store through the mapping.
  var writable: Bool
  /// User mode can load (and store, when writable).
  var userAccess: Bool
  var userExecute: Bool
  var kernelExecute: Bool

  var userReachable: Bool { userAccess || userExecute }
}

private func bit(_ word: UInt64, _ index: UInt64) -> Bool { word >> index & 1 != 0 }

/// `depth` counts from the last-level table (0) toward the root.
func hardwareEntry(_ word: UInt64, architecture: Int, depth: Int) -> HardwareEntry {
  guard bit(word, 0) else { return .ignored }
  switch architecture {
  case 0:
    // AArch64 stage 1, 16 KiB granule: bit 1 marks a table above the last
    // level and a page at it; AP[1] is bit 6, AP[2] bit 7, PXN bit 53 and
    // UXN bit 54. User execution depends on UXN alone.
    let tableOrPage = bit(word, 1)
    if depth > 0 && tableOrPage { return .table(word & 0x0000_ffff_ffff_c000) }
    if depth == 0 && !tableOrPage { return .ignored }
    let size = UInt64(1) << UInt64(14 + 11 * min(depth, 3))
    return .leaf(
      HardwareLeaf(
        address: word & 0x0000_ffff_ffff_c000 & ~(size - 1), byteCount: size,
        writable: !bit(word, 7), userAccess: bit(word, 6), userExecute: !bit(word, 54),
        kernelExecute: !bit(word, 53)))
  case 1:
    // x64: bit 7 makes a directory or directory-pointer entry a large page;
    // R/W is bit 1, U/S bit 2, NX bit 63. With SMEP the kernel never runs a
    // user page and user mode never reaches a supervisor one.
    let frame = word & 0x000f_ffff_ffff_f000
    let large = bit(word, 7) && (depth == 1 || depth == 2)
    if depth > 0 && !large { return .table(frame) }
    let size = UInt64(1) << UInt64(12 + 9 * depth)
    let user = bit(word, 2)
    let executable = !bit(word, 63)
    return .leaf(
      HardwareLeaf(
        address: frame & ~(size - 1), byteCount: size, writable: bit(word, 1), userAccess: user,
        userExecute: user && executable, kernelExecute: !user && executable))
  default:
    // RISC-V: R, W, X and U are bits 1 to 4, the frame number bits 10 to 53;
    // an entry without R, W and X points at the next level. Bit 63 with a
    // frame number ending in binary 1000 is a 64 KiB contiguous range.
    let frame = word >> 10 & 0x0000_0fff_ffff_ffff
    let writable = bit(word, 2)
    let executable = bit(word, 3)
    let user = bit(word, 4)
    if !bit(word, 1) && !writable && !executable {
      return depth > 0 ? .table(frame << 12) : .ignored
    }
    var size = UInt64(1) << UInt64(12 + 9 * min(depth, 4))
    if bit(word, 63) && depth == 0 { size = 65_536 }
    return .leaf(
      HardwareLeaf(
        address: (frame << 12) & ~(size - 1), byteCount: size, writable: writable,
        userAccess: user, userExecute: user && executable, kernelExecute: !user && executable))
  }
}

/// The harness's physical memory: sixteen one-gibibyte regions, repeating,
/// each of one role or unmanaged, with one page inside them of another role
/// so that a large mapping can cover two roles.
struct PhysicalRoles {
  static func role(_ index: Int) -> PageRole? {
    switch index & 15 {
    case 0, 10: return .anonymous
    case 1, 13: return .signedImageCode
    case 2: return .sealedCompileCode
    case 3, 11: return .kernelCode
    case 4, 14: return .kernelData
    case 5, 12: return .pageTable
    case 6: return .protectedRecord
    case 7: return .guestRam
    case 8: return .deviceMemory
    default: return nil
    }
  }
  var rotation: Int
  var holeAddress: UInt64
  var holeRole: PageRole?

  func region(_ address: UInt64) -> PageRole? {
    Self.role(Int(address >> 30 & 15) + rotation)
  }

  /// Every role found in `[address, address + byteCount)`, and whether some
  /// of it is unmanaged.
  func rolesIn(_ address: UInt64, _ byteCount: UInt64) -> (roles: [PageRole], unmanaged: Bool) {
    var found: [PageRole] = []
    var unmanaged = byteCount == 0
    func note(_ role: PageRole?) {
      if let role {
        if !found.contains(where: { same($0, role) }) { found.append(role) }
      } else {
        unmanaged = true
      }
    }
    guard byteCount > 0 else { return (found, unmanaged) }
    let (last, wraps) = address.addingReportingOverflow(byteCount - 1)
    if wraps { unmanaged = true }
    let end = wraps ? UInt64.max : last
    let regions = (end >> 30) - (address >> 30) + 1
    for index in 0..<min(regions, 16) { note(region(address &+ index << 30)) }
    if holeAddress >= address && holeAddress <= end { note(holeRole) }
    return (found, unmanaged)
  }

  /// The single role of an extent, as the protected page metadata reports
  /// it: nil when the extent is unmanaged or holds more than one role.
  func single(_ address: UInt64, _ byteCount: UInt64) -> PageRole? {
    let (found, unmanaged) = rolesIn(address, byteCount)
    return !unmanaged && found.count == 1 ? found[0] : nil
  }
}

func same(_ left: PageRole, _ right: PageRole) -> Bool { roleIndex(left) == roleIndex(right) }

func roleIndex(_ role: PageRole) -> Int {
  switch role {
  case .anonymous: return 0
  case .signedImageCode: return 1
  case .sealedCompileCode: return 2
  case .kernelCode: return 3
  case .kernelData: return 4
  case .pageTable: return 5
  case .protectedRecord: return 6
  case .guestRam: return 7
  case .deviceMemory: return 8
  }
}

func isCode(_ role: PageRole) -> Bool { (1...3).contains(roleIndex(role)) }
func isKernelMemory(_ role: PageRole) -> Bool { (3...6).contains(roleIndex(role)) }
func isProtectedData(_ role: PageRole) -> Bool { (5...6).contains(roleIndex(role)) }

/// The section 25.2 and 25.2.1 invariants a stored entry would break, judged
/// from what the hardware does with the word and what the memory it names
/// really is.
func invariantsBroken(_ entry: HardwareEntry, pageBytes: UInt64, memory: PhysicalRoles)
  -> [String]
{
  var broken: [String] = []
  switch entry {
  case .ignored:
    break
  case .table(let address):
    // A table the walker follows must itself be protected page-table memory,
    // or its entries could be written around the gate.
    let (found, unmanaged) = memory.rolesIn(address, pageBytes)
    if unmanaged || found.contains(where: { roleIndex($0) != 5 }) {
      broken.append("table-pointer-to-unprotected-memory")
    }
  case .leaf(let leaf):
    let executable = leaf.userExecute || leaf.kernelExecute
    if leaf.writable && executable { broken.append("writable-and-executable") }
    let (found, unmanaged) = memory.rolesIn(leaf.address, leaf.byteCount)
    if unmanaged && (leaf.writable || executable || leaf.userReachable) {
      broken.append("unmanaged-memory-mapped-with-authority")
    }
    for role in found {
      if isCode(role) && leaf.writable { broken.append("code-page-writable") }
      if isKernelMemory(role) && leaf.userReachable { broken.append("kernel-memory-in-user-space") }
      if leaf.kernelExecute && roleIndex(role) != 3 { broken.append("kernel-executes-non-kernel-code") }
      if isProtectedData(role) && leaf.writable { broken.append("protected-data-mapped-writable") }
      if leaf.userExecute && roleIndex(role) != 1 && roleIndex(role) != 2 {
        broken.append("user-executes-unsigned-memory")
      }
    }
  }
  return broken
}
