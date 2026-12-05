// Boot-time logger. Keep RAM committed across failed archival attempts; the
// archive key must be idempotent (a reboot may occur between archive and clear).
// Collection itself copies exactly the validated record bytes. The archive
// transaction must not publish a partial copy when begin, any byte or finish
// fails; the RAM record is cleared only after finish accepts complete evidence.
public func collectPanic(
  _ capacity: UInt64, _ get: (UInt64) -> UInt8,
  beginArchive: (UInt64) -> Bool,
  archiveByte: (UInt64, UInt8) -> Bool,
  finishArchive: () -> Bool,
  _ put: (UInt64, UInt8) -> Void,
  _ persist: () -> Void
) -> Bool {
  guard let validation = validatePanicRecordEvidence(capacity, get),
    beginArchive(validation.length)
  else { return false }
  let size = validation.length
  var index: UInt64 = 0
  while index < size {
    if !archiveByte(index, get(index)) { return false }
    index += 1
  }
  if !finishArchive() { return false }
  put(0, 0)
  persist()
  return true
}
