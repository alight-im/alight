/// In-place heap sort over caller storage: no allocation, no recursion, and
/// a worst case of n log n however the input is ordered — a device cannot
/// choose an ordering that makes the kernel slow or deep.
@inline(__always)
func sortInPlace<T>(_ items: UnsafeMutableBufferPointer<T>, _ precedes: (T, T) -> Bool) {
  let count = items.count
  func sift(_ start: Int, _ end: Int) {
    var root = start
    while true {
      var child = root * 2 + 1
      if child >= end { return }
      if child + 1 < end, precedes(items[child], items[child + 1]) { child += 1 }
      if !precedes(items[root], items[child]) { return }
      items.swapAt(root, child)
      root = child
    }
  }
  var start = count / 2
  while start > 0 {
    start -= 1
    sift(start, count)
  }
  var end = count
  while end > 1 {
    end -= 1
    items.swapAt(0, end)
    sift(0, end)
  }
}
