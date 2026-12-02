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

  var archiveASCII: StaticString {
    switch self {
    case .slotA: return "\\EFI\\TARWIN\\BOOT-A.TIR"
    case .slotB: return "\\EFI\\TARWIN\\BOOT-B.TIR"
    case .recovery: return "\\EFI\\TARWIN\\BOOT-RECOVERY.TIR"
    }
  }

  var signatureASCII: StaticString {
    switch self {
    case .slotA: return "\\EFI\\TARWIN\\BOOT-A.SIG"
    case .slotB: return "\\EFI\\TARWIN\\BOOT-B.SIG"
    case .recovery: return "\\EFI\\TARWIN\\BOOT-RECOVERY.SIG"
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
private func writeSelectedBootObjectPath(
  _ selection: ProtectedBootSelection,
  asciiFor object: (BootSetObjectPath) -> StaticString,
  into output: UnsafeMutableBufferPointer<UInt16>
) -> Int? {
  let objectPath: BootSetObjectPath
  switch selection {
  case .slot(.a): objectPath = .slotA
  case .slot(.b): objectPath = .slotB
  case .recovery: objectPath = .recovery
  case .persistenceUncertain: return nil
  }
  let ascii = object(objectPath)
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

public func writeBootSetPath(
  _ selection: ProtectedBootSelection,
  into output: UnsafeMutableBufferPointer<UInt16>
) -> Int? {
  writeSelectedBootObjectPath(selection, asciiFor: { $0.archiveASCII }, into: output)
}

/// Write the detached-signature path beside the selected boot-set object.
/// A and B signatures are on the launching volume; the recovery signature is
/// valid only on the same singleton recovery volume as its archive.
public func writeBootSetSignaturePath(
  _ selection: ProtectedBootSelection,
  into output: UnsafeMutableBufferPointer<UInt16>
) -> Int? {
  writeSelectedBootObjectPath(selection, asciiFor: { $0.signatureASCII }, into: output)
}
