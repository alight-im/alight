import TarwinObject

/// Parent-supplied StartupEntry after the fixed little-endian wire layout is
/// copied out of user memory. Rights is the low-32 narrowing mask; zero means
/// pass the source rights unchanged.
struct StartupEntryWire: Equatable {
  let tag: UInt32
  let rights: UInt32
  let handle: UInt64

  static func parse(_ bytes: UnsafeRawBufferPointer, count: UInt32) -> [StartupEntryWire]? {
    guard count <= 256, bytes.count == Int(count) * 16 else { return nil }
    var entries: [StartupEntryWire] = []
    for i in 0..<Int(count) {
      let at = i * 16
      let tag = UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: at, as: UInt32.self))
      let rights = UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: at + 4, as: UInt32.self))
      let handle = UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: at + 8, as: UInt64.self))
      entries.append(StartupEntryWire(tag: tag, rights: rights, handle: handle))
    }
    return entries
  }
}

enum StartupStagingError: Error, Equatable {
  case invalidArgument, invalidHandle, wrongType, accessDenied, quotaExceeded
}

private struct StartupEntryPlan {
  let tag: UInt32
  let source: UInt64
  let rights: UInt64
  let passAsIs: Bool
}

/// The Launcher may supply StdIn/StdOut/StdErr only as Channel or File; tags
/// 4096 and above carry app-defined helper protocol objects. Every other fixed
/// tag names launcher-minted authority (containers, bundle, entitlements,
/// launch memory, the private parent channel, job or executable), while
/// 15...4095 is reserved. Accepting those from the parent would let it forge
/// the startup contract rather than merely pass resources.
private func parentMaySupplyStartupTag(_ tag: UInt32) -> Bool {
  (9...11).contains(tag) || tag >= 4096
}

private func startupTagKindValid(_ tag: UInt32, kind: UInt32) -> Bool {
  if tag >= 4096 { return objectKindAllocated(kind) }
  return (9...11).contains(tag) && (kind == TarwinKind.channel || kind == TarwinKind.file)
}

/// Validate and consume the complete parent list atomically with respect to
/// the parent table, stage narrowed grants in a private table, then invoke the
/// launch assembler while that table is alive. Once validation succeeds the
/// wire entries are consumed even when later launch assembly fails, exactly as
/// Process.launch specifies. Any grants not accepted by the assembler are
/// drained before the temporary cells are released.
func withStartupEntryStaging<R>(
  entries wire: [StartupEntryWire], parent: inout HandleTable, salt: UInt8,
  invalidate: (UInt64) -> Void,
  retire: (UnsafePointer<ObjectHeader>) -> Void,
  body: (UnsafeBufferPointer<UInt32>, UnsafeBufferPointer<UInt64>, inout HandleTable) -> R
) -> Result<R, StartupStagingError> {
  guard wire.count <= 64 else { return .failure(.invalidArgument) }
  var plans: [StartupEntryPlan] = []
  var names: [UInt64] = []
  for i in wire.indices {
    let entry = wire[i]
    guard entry.handle != 0, parentMaySupplyStartupTag(entry.tag) else {
      return .failure(.invalidArgument)
    }
    for j in 0..<i where wire[j].tag == entry.tag || wire[j].handle == entry.handle {
      return .failure(.invalidArgument)
    }
    switch parent.reader.pinWithinEpoch(entry.handle, kind: 0, need: TarwinRights.transfer) {
    case .invalidHandle: return .failure(.invalidHandle)
    case .wrongType: return .failure(.wrongType)
    case .accessDenied: return .failure(.accessDenied)
    case .found(let grant):
      guard startupTagKindValid(entry.tag, kind: grant.header.pointee.kind) else {
        grant.drop(retire: retire)
        return .failure(.wrongType)
      }
      let passAsIs = entry.rights == 0
      let rights = passAsIs ? grant.rights : UInt64(entry.rights)
      guard rights != 0, rights & grant.rights == rights,
        rights & grant.header.pointee.maximumRights == rights
      else {
        grant.drop(retire: retire)
        return .failure(.accessDenied)
      }
      plans.append(StartupEntryPlan(
        tag: entry.tag, source: entry.handle, rights: rights, passAsIs: passAsIs))
      names.append(entry.handle)
      grant.drop(retire: retire)
    }
  }

  // The assembler mints its own launcher entries (parent channel, job,
  // executable) into this same table, so the cells must cover both.
  // Parent entries plus every launcher-minted entry: the private channel
  // end, job, executable (12/13/14), the Entitlements and Launch memory
  // objects (7/8), and the container/bundle nodes (3-6).
  let capacity = max(1, wire.count) + 16
  let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: capacity)
  guard var staging = HandleTable(storage: cells, salt: salt) else {
    cells.deallocate()
    return .failure(.invalidArgument)
  }
  var stagedNames = [UInt64](repeating: 0, count: wire.count)
  var stageIndex = 0
  var stagingFailed = false
  let check = names.withUnsafeBufferPointer { sourceNames in
    parent.moveForChannel(sourceNames, invalidate: invalidate) { grant in
      let index = stageIndex
      stageIndex += 1
      let plan = plans[index]
      if plan.passAsIs {
        switch staging.installMoved(grant) {
        case .installed(let name): stagedNames[index] = name
        case .limit(let returned):
          returned.drop(retire: retire)
          stagingFailed = true
        }
      } else {
        let installed = staging.install(grant.header, rights: plan.rights)
        grant.drop(retire: retire)
        if case .installed(let name) = installed {
          stagedNames[index] = name
        } else {
          stagingFailed = true
        }
      }
    }
  }
  switch check {
  case .invalidHandle: drainStaging(&staging, cells: cells, retire: retire); return .failure(.invalidHandle)
  case .wrongType: drainStaging(&staging, cells: cells, retire: retire); return .failure(.wrongType)
  case .accessDenied: drainStaging(&staging, cells: cells, retire: retire); return .failure(.accessDenied)
  case .allowed: break
  }
  guard !stagingFailed, stagedNames.allSatisfy({ $0 != 0 }) else {
    drainStaging(&staging, cells: cells, retire: retire)
    return .failure(.quotaExceeded)
  }

  let tags = plans.map(\.tag)
  let value = tags.withUnsafeBufferPointer { tagBuffer in
    stagedNames.withUnsafeBufferPointer { nameBuffer in
      body(tagBuffer, nameBuffer, &staging)
    }
  }
  drainStaging(&staging, cells: cells, retire: retire)
  return .success(value)
}

private func drainStaging(
  _ staging: inout HandleTable,
  cells: UnsafeMutableBufferPointer<HandleCell>,
  retire: (UnsafePointer<ObjectHeader>) -> Void
) {
  staging.drain(retire: retire)
  withExtendedLifetime(staging) {}
  cells.deinitialize()
  cells.deallocate()
}
