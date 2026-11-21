// Freestanding compiler runtime for the debug guests. Swift's 64-bit
// dividingFullWidth primitive is a 128-bit division on every Tarwin target;
// hardware does not provide one, so the compiler emits calls to these symbols.
// The implementations use bitwise long division and never recurse into a
// division runtime call.
typedef unsigned __int128 u128;

static u128 divide128(u128 numerator, u128 denominator, u128 *remainder) {
  u128 quotient = 0;
  u128 rest = 0;
  for (int bit = 127; bit >= 0; bit -= 1) {
    rest = (rest << 1) | ((numerator >> bit) & 1);
    if (rest >= denominator) {
      rest -= denominator;
      quotient |= (u128)1 << bit;
    }
  }
  if (remainder) *remainder = rest;
  return quotient;
}

// Keep these fallbacks weak: some Embedded Swift targets now emit the same
// compiler-runtime routines into the Swift object when 128-bit division is
// used, while others still expect the freestanding guest to provide them.
__attribute__((weak)) u128 __udivti3(u128 numerator, u128 denominator) {
  return divide128(numerator, denominator, 0);
}

__attribute__((weak)) u128 __umodti3(u128 numerator, u128 denominator) {
  u128 remainder = 0;
  (void)divide128(numerator, denominator, &remainder);
  return remainder;
}
