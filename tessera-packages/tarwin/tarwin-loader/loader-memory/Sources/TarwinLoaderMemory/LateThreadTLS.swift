import TarwinLoader
import TarwinMM

// A late-loaded image's TLS template in the threads a process already has
// (Tarwin.md section 7.2 step 3; TVISA.md section 19.2). The loader reserves
// the block in the process's `StaticTLSLayout`; before that layout may be
// published, every existing thread's copy of the block must hold the image's
// relocated initializer and zeros to its memory size. The source is the
// process's own copy of the image's data after the loader's writes, as for
// the main thread's area: a relocated or signed word is this process's value.
//
// The destination is user memory. What writes it is behind
// `LateTLSUserWriter`, so the architecture's fault-recoverable user-copy
// path decides how one bounded chunk is written; this state machine never
// dereferences a user address. Validation of the thread list costs
// O(count log count) in caller-pinned order storage. The copy itself is the
// unavoidable sum of the block sizes, in chunks no larger than `scratch`.

/// What the kernel's user-copy path is for one bounded chunk.
public protocol LateTLSUserWriter {
  /// Write `bytes` at `address` of the process being loaded into. False when
  /// the range is not writable user memory or the copy faulted. A true answer
  /// means the write is complete; `bytes` is kernel memory valid for the call
  /// only and is never retained.
  mutating func writeUser(address: UInt64, from bytes: UnsafeRawBufferPointer) -> Bool
}

public enum ProcessLateTLSInitialization: Equatable {
  /// Every existing thread's block is initialized.
  case initialized
  /// The layout has no surplus, the reservation is not inside it, or the
  /// thread-pointer alignment is not the one a thread pointer has.
  case layoutRefused
  /// The template is not in data the process holds written, or the data and
  /// protection extents overlap memory this call writes.
  case imageRefused
  /// The thread list storage is not exact, the thread, order and scratch
  /// extents overlap, a thread pointer is unaligned, control blocks overlap,
  /// or two destination blocks overlap.
  case threadsRefused
  /// The template object could not be read.
  case templateUnreadable
  /// A user-memory chunk could not be written.
  case copyFailed
}

private func lateTLSExtent(_ base: UnsafeRawPointer?, _ bytes: Int) -> Range<UInt>? {
  guard bytes >= 0 else { return nil }
  if bytes == 0 { return 0..<0 }
  guard let base else { return nil }
  let start = UInt(bitPattern: base)
  guard UInt(bytes) <= UInt.max - start else { return nil }
  return start..<(start + UInt(bytes))
}

private func lateTLSTypedExtent<T>(_ buffer: UnsafeBufferPointer<T>) -> Range<UInt>? {
  guard buffer.count <= Int.max / MemoryLayout<T>.stride else { return nil }
  return lateTLSExtent(
    UnsafeRawPointer(buffer.baseAddress), buffer.count * MemoryLayout<T>.stride)
}

private func lateTLSMutableTypedExtent<T>(_ buffer: UnsafeMutableBufferPointer<T>) -> Range<UInt>? {
  lateTLSTypedExtent(UnsafeBufferPointer(buffer))
}

private func lateTLSSeparate(_ left: Range<UInt>?, _ right: Range<UInt>?) -> Bool {
  guard let left, let right else { return false }
  return !left.overlaps(right)
}

private func lateTLSBlockAddress(pointer: UInt64, offset: Int64) -> UInt64? {
  if offset >= 0 {
    let distance = UInt64(offset)
    guard distance <= UInt64.max - pointer else { return nil }
    return pointer + distance
  }
  // Two's-complement magnitude, also defined for Int64.min.
  let distance = ~UInt64(bitPattern: offset) &+ 1
  guard distance <= pointer else { return nil }
  return pointer - distance
}

private func lateTLSControlLess(
  _ left: Int, _ right: Int, threads: UnsafeBufferPointer<UInt64>
) -> Bool {
  if threads[left] != threads[right] { return threads[left] < threads[right] }
  return left < right
}

private func lateTLSBlockLess(
  _ left: Int, _ right: Int, threads: UnsafeBufferPointer<UInt64>, offset: Int64
) -> Bool {
  let a = lateTLSBlockAddress(pointer: threads[left], offset: offset) ?? 0
  let b = lateTLSBlockAddress(pointer: threads[right], offset: offset) ?? 0
  if a != b { return a < b }
  return left < right
}

private func lateTLSLess(
  _ left: Int, _ right: Int, threads: UnsafeBufferPointer<UInt64>, offset: Int64,
  blocks: Bool
) -> Bool {
  blocks
    ? lateTLSBlockLess(left, right, threads: threads, offset: offset)
    : lateTLSControlLess(left, right, threads: threads)
}

private func lateTLSSiftDown(
  _ order: UnsafeMutableBufferPointer<Int>, root: Int, end: Int,
  threads: UnsafeBufferPointer<UInt64>, offset: Int64, blocks: Bool
) {
  var root = root
  while true {
    let child = root * 2 + 1
    if child >= end { return }
    var largest = root
    if lateTLSLess(order[largest], order[child], threads: threads, offset: offset, blocks: blocks) {
      largest = child
    }
    if child + 1 < end,
      lateTLSLess(order[largest], order[child + 1], threads: threads, offset: offset, blocks: blocks)
    {
      largest = child + 1
    }
    if largest == root { return }
    let value = order[root]
    order[root] = order[largest]
    order[largest] = value
    root = largest
  }
}

/// Heap-sort destination ordinals in caller storage, either by control-block
/// address or by initialized-block address. No allocation and O(count log
/// count) comparisons on already ordered or exactly reversed input.
private func sortLateTLSOrder(
  _ order: UnsafeMutableBufferPointer<Int>, threads: UnsafeBufferPointer<UInt64>,
  offset: Int64, blocks: Bool
) {
  let count = order.count
  var start = count / 2
  while start != 0 {
    start -= 1
    lateTLSSiftDown(order, root: start, end: count, threads: threads, offset: offset, blocks: blocks)
  }
  var end = count
  while end > 1 {
    end -= 1
    let value = order[0]
    order[0] = order[end]
    order[end] = value
    lateTLSSiftDown(order, root: 0, end: end, threads: threads, offset: offset, blocks: blocks)
  }
}

public enum ProcessLateTLS {
  /// Initialize `image`'s late-reserved block in every thread control block
  /// in `threadPointers`. `threadPointers` is the kernel's trusted list of
  /// every existing thread of the process, stable for the call; the caller
  /// holds the process's thread registry so no thread is created or destroyed,
  /// has quiesced every thread other than the loading thread and keeps the
  /// image unloaded from all of them until this returns true. `orderScratch`
  /// has exactly one element per thread and is undefined afterwards.
  /// `scratch` is nonempty kernel memory used for one copy chunk at a time.
  ///
  /// A false answer means the load must be refused and the layout left
  /// unpublished. Bytes already written then remain only in surplus that the
  /// unpublished layout never names; no thread can observe them as TLS.
  public static func initialize<Writer: LateTLSUserWriter>(
    layout: StaticTLSLayout, image: ProcessTLSImage,
    threadPointers: UnsafeBufferPointer<UInt64>, objects: UnsafePointer<MemoryObjectSpace>,
    scratch: UnsafeMutableRawBufferPointer, orderScratch: UnsafeMutableBufferPointer<Int>,
    writer: inout Writer
  ) -> ProcessLateTLSInitialization {
    guard case .template(let template) = image.reservation.tls else { return .initialized }
    guard layout.hasSurplus, !scratch.isEmpty else { return .layoutRefused }
    guard orderScratch.count == threadPointers.count else { return .threadsRefused }

    // Scratch ownership is part of the thread-list proof: sorting must not
    // overwrite the pointers being sorted, and preparing one copy chunk must
    // not overwrite either the list or the order active over it.
    guard
      let threadsExtent = lateTLSTypedExtent(threadPointers),
      let orderExtent = lateTLSMutableTypedExtent(orderScratch),
      let scratchExtent = lateTLSExtent(scratch.baseAddress, scratch.count),
      lateTLSSeparate(threadsExtent, orderExtent),
      lateTLSSeparate(threadsExtent, scratchExtent),
      lateTLSSeparate(orderExtent, scratchExtent)
    else { return .threadsRefused }

    // The process data record and protection plan are immutable inputs to
    // the copy. They must be exactly separate from every extent this
    // operation writes, even after their evidence has been inspected.
    guard
      let dataExtent = lateTLSExtent(
        UnsafeRawPointer(image.data), MemoryLayout<ImageProcessData>.stride),
      let protectionsExtent = lateTLSTypedExtent(image.protections),
      lateTLSSeparate(dataExtent, scratchExtent),
      lateTLSSeparate(dataExtent, orderExtent),
      lateTLSSeparate(protectionsExtent, scratchExtent),
      lateTLSSeparate(protectionsExtent, orderExtent)
    else { return .imageRefused }

    let offset = image.reservation.blockOffset
    if layout.blocksAboveThreadPointer {
      guard offset >= 0, UInt64(offset) <= layout.bytesAboveThreadPointer,
        template.memoryBytes <= layout.bytesAboveThreadPointer - UInt64(offset)
      else { return .layoutRefused }
    } else {
      guard offset < 0 else { return .layoutRefused }
      let distance = ~UInt64(bitPattern: offset) &+ 1
      guard distance <= layout.bytesBelowThreadPointer, template.memoryBytes <= distance
      else { return .layoutRefused }
    }

    // The template's file-backed bytes must be data pages of the process's
    // written copy, never executable, exactly as the main-thread area reads
    // them. The object itself is the memory manager's evidence.
    let fileBytes = template.fileRange.count
    let pageSize = UInt64(objects.pointee.pageSize)
    guard image.data.pointee.object != nil, image.data.pointee.written,
      image.protections.count == image.data.pointee.pages,
      UInt64(fileBytes) <= template.memoryBytes,
      template.memoryBytes <= UInt64(Int.max), fileBytes <= Int.max,
      template.imageAddress <= UInt64(Int.max),
      UInt64(fileBytes) <= UInt64(Int.max) - template.imageAddress,
      pageSize != 0
    else { return .imageRefused }
    if fileBytes != 0 {
      let pages = UInt64(image.protections.count)
      guard pages != 0, pageSize <= UInt64.max / pages,
        template.imageAddress / pageSize < pages,
        template.imageAddress <= pages * pageSize,
        UInt64(fileBytes) <= pages * pageSize - template.imageAddress
      else { return .imageRefused }
      let first = Int(template.imageAddress / pageSize)
      let last = Int((template.imageAddress + UInt64(fileBytes - 1)) / pageSize)
      for page in first...last {
        let protection = ImagePageProtection(rawValue: image.protections[page])
        guard protection.contains(.present), !protection.contains(.execute) else {
          return .imageRefused
        }
      }
    }
    guard let source = image.data.pointee.object else { return .imageRefused }

    // Fill the order array and prove every thread pointer is aligned before
    // any sorting or copying. Control blocks are 64 bytes by TVISA's layout.
    let alignment = layout.threadPointerAlignment
    let count = threadPointers.count
    for index in 0..<count {
      let pointer = threadPointers[index]
      guard alignment != 0, pointer & (alignment - 1) == 0,
        pointer <= UInt64.max - 64,
        lateTLSBlockAddress(pointer: pointer, offset: offset) != nil
      else { return .threadsRefused }
      orderScratch[index] = index
    }

    // Control blocks are distinct, nonoverlapping 64-byte intervals.
    sortLateTLSOrder(orderScratch, threads: threadPointers, offset: offset, blocks: false)
    var previousEnd: UInt64 = 0
    var havePrevious = false
    for ordinal in orderScratch {
      let control = threadPointers[ordinal]
      if havePrevious, control < previousEnd { return .threadsRefused }
      previousEnd = control + 64
      havePrevious = true
    }

    // A destination block must not cover any thread's control block. The
    // control-sorted order makes each check a binary search, not a scan of
    // every pair of threads.
    let memoryBytes = template.memoryBytes
    for index in 0..<count {
      guard let block = lateTLSBlockAddress(pointer: threadPointers[index], offset: offset),
        memoryBytes <= UInt64.max - block
      else { return .threadsRefused }
      let blockEnd = block + memoryBytes
      var low = 0
      var high = count
      while low < high {
        let middle = (low + high) / 2
        if threadPointers[orderScratch[middle]] < block {
          low = middle + 1
        } else {
          high = middle
        }
      }
      if low < count, threadPointers[orderScratch[low]] < blockEnd { return .threadsRefused }
      if low > 0 {
        let predecessor = threadPointers[orderScratch[low - 1]]
        if predecessor + 64 > block { return .threadsRefused }
      }
    }

    // Destination blocks themselves are disjoint. Sorting by block start
    // makes overlap a greatest-end check in one ordered pass.
    sortLateTLSOrder(orderScratch, threads: threadPointers, offset: offset, blocks: true)
    previousEnd = 0
    havePrevious = false
    for ordinal in orderScratch {
      guard let block = lateTLSBlockAddress(pointer: threadPointers[ordinal], offset: offset),
        memoryBytes <= UInt64.max - block
      else { return .threadsRefused }
      if havePrevious, block < previousEnd { return .threadsRefused }
      previousEnd = max(previousEnd, block + memoryBytes)
      havePrevious = true
    }

    // Copy in bounded chunks. One chunk is prepared once, then written to
    // every destination before the next chunk: the copy-on-write object's
    // read path is paid per chunk, not per thread. Every chunk is zeroed
    // first, then the part of the relocated file-backed initializer falling
    // in it is read over the zeros, so one user write produces initializer
    // and BSS together. `position` never starts inside the initializer
    // except at its current edge, so the initializer's part is always the
    // chunk's prefix.
    var position: UInt64 = 0
    while position < memoryBytes {
      let part = min(UInt64(scratch.count), memoryBytes - position)
      let partCount = Int(part)
      let output = UnsafeMutableRawBufferPointer(rebasing: scratch[0..<partCount])
      output.initializeMemory(as: UInt8.self, repeating: 0)
      if position < UInt64(fileBytes) {
        let readCount = min(part, UInt64(fileBytes) - position)
        guard readCount <= UInt64(Int.max),
          template.imageAddress <= UInt64(Int.max) - position,
          template.imageAddress + position <= UInt64(Int.max) - readCount
        else {
          scratch.initializeMemory(as: UInt8.self, repeating: 0)
          return .imageRefused
        }
        let initializer = UnsafeMutableRawBufferPointer(rebasing: output[0..<Int(readCount)])
        guard objects.pointee.read(
          source, offset: Int(template.imageAddress + position), into: initializer)
        else {
          scratch.initializeMemory(as: UInt8.self, repeating: 0)
          return .templateUnreadable
        }
      }
      for ordinal in orderScratch {
        guard let block = lateTLSBlockAddress(pointer: threadPointers[ordinal], offset: offset)
        else {
          scratch.initializeMemory(as: UInt8.self, repeating: 0)
          return .threadsRefused
        }
        let written = writer.writeUser(
          address: block + position, from: UnsafeRawBufferPointer(output))
        guard written else {
          scratch.initializeMemory(as: UInt8.self, repeating: 0)
          return .copyFailed
        }
      }
      position += part
    }
    scratch.initializeMemory(as: UInt8.self, repeating: 0)
    return .initialized
  }
}
