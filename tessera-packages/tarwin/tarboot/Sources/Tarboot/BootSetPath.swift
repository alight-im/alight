/// UEFI object names for the three boot-set locations tarboot can select.
///
/// The paths are absolute UTF-16LE file paths and include one terminating
/// nul in the count returned by `writeBootSetPath`. A and B are read from the
/// volume that launched tarboot; recovery uses the same absolute spelling on
/// the separate recovery file-system volume. They name complete slot objects,
/// not a directory search or fallback pattern: tarboot reads exactly the
/// object selected through protected state, then authenticates the immutable
/// bytes before interpreting them.
public enum BootSetObjectPath {
  case slotA
  case slotB
  case recovery

  var ascii: StaticString {
    switch self {
    case .slotA: return "\\EFI\\TARWIN\\BOOT-A.TIR"
    case .slotB: return "\\EFI\\TARWIN\\BOOT-B.TIR"
    case .recovery: return "\\EFI\\TARWIN\\BOOT-RECOVERY.TIR"
    }
  }
}

/// The largest returned UTF-16 count, including the terminating nul.
public let maximumBootSetPathUTF16Count = 30


/// Whether the object selected through protected state lives on the separate
/// recovery file-system volume rather than the volume that launched tarboot.
/// Persistence uncertainty has no readable object at all.
public func bootSetUsesRecoveryVolume(_ selection: ProtectedBootSelection) -> Bool? {
  switch selection {
  case .slot: return false
  case .recovery: return true
  case .persistenceUncertain: return nil
  }
}

/// Write the object path selected through protected boot state.
///
/// The selection itself must already have been made durable; this helper only
/// names the input object for the next step. Persistence uncertainty has no
/// object path and fails closed. The destination is caller-owned fixed storage
/// and is never allocated or retained here. On success the return value is the
/// count to pass as a `UnsafeBufferPointer<UInt16>` to `readBootFile`; it
/// includes the terminating nul that protocol wrapper requires.
public func writeBootSetPath(
  _ selection: ProtectedBootSelection,
  into output: UnsafeMutableBufferPointer<UInt16>
) -> Int? {
  let object: BootSetObjectPath
  switch selection {
  case .slot(.a): object = .slotA
  case .slot(.b): object = .slotB
  case .recovery: object = .recovery
  case .persistenceUncertain: return nil
  }
  let ascii = object.ascii
  let count = ascii.utf8CodeUnitCount
  guard count + 1 <= output.count, count + 1 <= maximumBootSetPathUTF16Count else { return nil }
  for index in 0..<count {
    let byte = ascii.utf8Start[index]
    // The fixed paths are ASCII. Rejecting every non-ASCII byte here keeps a
    // corrupted literal from becoming a lossy UTF-16 conversion.
    guard byte < 128 else { return nil }
    output[index] = UInt16(byte)
  }
  output[count] = 0
  return count + 1
}
