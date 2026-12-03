// Tarwin §29.2: "Each train records whether its kernel and LibTessera's
// system-call table differ from the previous train's." The table is the
// train's assignment of call numbers to calls; this is the value a train's
// manifest carries for it and a running kernel reports for itself.

/// The digest of a system-call table: SHA-256 over
/// `"Tarwin system-call table v1" || NUL`, then for each call in ascending
/// number order its number (`u64`, little-endian), the length of its name
/// (`u16`, little-endian) and the name's bytes, then the number of calls
/// (`u32`, little-endian).
///
/// Calls are added in strictly ascending number order; a call out of order,
/// a repeated number or a name that is empty or longer than 65,535 bytes
/// spoils the table, and a spoiled or empty table has no digest.
public struct SystemCallTableHasher {
  var hasher: SHA256
  var count: UInt32
  var last: UInt64
  var sound: Bool

  public init() {
    hasher = SHA256()
    count = 0
    last = 0
    sound = true
    let domain: StaticString = "Tarwin system-call table v1"
    // The literal's storage ends with a NUL, which is the terminator hashed.
    hasher.update(
      UnsafeRawBufferPointer(start: domain.utf8Start, count: domain.utf8CodeUnitCount + 1))
  }

  public mutating func add(number: UInt64, name: UnsafeRawBufferPointer) {
    guard sound, !name.isEmpty, name.count <= 0xffff, count == 0 || number > last,
      count < UInt32.max
    else {
      sound = false
      return
    }
    var prefix = InlineArray<10, UInt8>(repeating: 0)
    for i in 0..<8 { prefix[i] = UInt8(truncatingIfNeeded: number >> (UInt64(i) * 8)) }
    prefix[8] = UInt8(truncatingIfNeeded: name.count)
    prefix[9] = UInt8(truncatingIfNeeded: name.count >> 8)
    withUnsafeBytes(of: &prefix) { hasher.update($0) }
    hasher.update(name)
    last = number
    count += 1
  }

  public consuming func finish() -> Digest256? {
    guard sound, count > 0 else { return nil }
    var total = InlineArray<4, UInt8>(repeating: 0)
    for i in 0..<4 { total[i] = UInt8(truncatingIfNeeded: count >> (UInt32(i) * 8)) }
    withUnsafeBytes(of: &total) { hasher.update($0) }
    return hasher.finish()
  }
}
