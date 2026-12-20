// KwiftLog's crash handler: the one piece of KwiftLog that runs inside a
// signal handler, so it is C and does only async-signal-safe work: no
// allocation, no locks, no Swift runtime calls. Everything it touches is
// reserved by `kwiftlog_crash_install` while the process is healthy.
//
// Crash frame payload, little-endian (docs: Logging, Spool and shipper):
//   u32 layout (1) | i32 signal | i32 code | i32 pid | u64 address |
//   i64 time in nanoseconds since 1970 | u64 incarnation | u64 sequence |
//   u32 message length | message bytes
// framed like every spool frame:
//   u32 payload length | u32 CRC-32C of kind and payload | u8 kind | payload

#include "CKwiftLogCrash.h"

#include <stdatomic.h>
#include <string.h>

static uint32_t crc_table[256];
static atomic_int crc_table_ready = 0;

static void build_crc_table(void) {
  for (uint32_t index = 0; index < 256; index++) {
    uint32_t value = index;
    for (int bit = 0; bit < 8; bit++) {
      value = (value & 1) ? (value >> 1) ^ 0x82F63B78u : value >> 1;
    }
    crc_table[index] = value;
  }
  atomic_store(&crc_table_ready, 1);
}

uint32_t kwiftlog_crc32c(uint32_t crc, const void *bytes, size_t length) {
  if (!atomic_load(&crc_table_ready)) build_crc_table();
  const uint8_t *cursor = (const uint8_t *)bytes;
  crc = ~crc;
  for (size_t index = 0; index < length; index++) {
    crc = crc_table[(crc ^ cursor[index]) & 0xFF] ^ (crc >> 8);
  }
  return ~crc;
}

#if defined(_WIN32) || defined(__wasi__)

int kwiftlog_crash_install(int descriptor, uint64_t incarnation) {
  (void)descriptor;
  (void)incarnation;
  return 0;
}

void kwiftlog_crash_set_descriptor(int descriptor) { (void)descriptor; }

void kwiftlog_crash_set_next_sequence(uint64_t sequence) { (void)sequence; }

long kwiftlog_crash_write_frame(int signal, int code, uint64_t address, const char *message) {
  (void)signal;
  (void)code;
  (void)address;
  (void)message;
  return -1;
}

#else

#include <dlfcn.h>
#include <errno.h>
#include <signal.h>
#include <stdlib.h>
#include <time.h>
#include <unistd.h>

#if defined(__linux__)
// The Swift runtime keeps the last fatal error message it printed here on
// Linux, for its backtracer. Weak, so a runtime without it leaves it NULL.
extern char *swift_getFatalErrorMessageBuffer(void) __attribute__((weak));
#endif

#define HEADER_BYTES 9
#define FIXED_PAYLOAD_BYTES 52
#define FRAME_LIMIT (HEADER_BYTES + FIXED_PAYLOAD_BYTES + KWIFTLOG_CRASH_MESSAGE_LIMIT)

static const int handled_signals[] = {SIGSEGV, SIGBUS, SIGILL, SIGTRAP, SIGFPE, SIGABRT};
#define HANDLED_COUNT (sizeof(handled_signals) / sizeof(handled_signals[0]))

static atomic_int spool_descriptor = -1;
static _Atomic uint64_t process_incarnation = 0;
static _Atomic uint64_t next_sequence = 1;
static atomic_int installed = 0;
static atomic_int handling = 0;
static struct sigaction previous_actions[HANDLED_COUNT];
static char *(*message_source)(void) = NULL;
static uint8_t frame[FRAME_LIMIT];

static void put32(uint8_t *at, uint32_t value) {
  at[0] = (uint8_t)value;
  at[1] = (uint8_t)(value >> 8);
  at[2] = (uint8_t)(value >> 16);
  at[3] = (uint8_t)(value >> 24);
}

static void put64(uint8_t *at, uint64_t value) {
  put32(at, (uint32_t)value);
  put32(at + 4, (uint32_t)(value >> 32));
}

/// Fills `frame` and writes it with one `write`, then synchronizes it.
static long write_crash_frame(int signal_number, int code, uint64_t address, const char *message) {
  int descriptor = atomic_load(&spool_descriptor);
  if (descriptor < 0) return -1;
  const char *text = message;
  if (text == NULL && message_source != NULL) text = message_source();
  uint32_t message_length = 0;
  if (text != NULL) {
    while (message_length < KWIFTLOG_CRASH_MESSAGE_LIMIT && text[message_length] != 0) message_length++;
  }
  struct timespec now = {0, 0};
  clock_gettime(CLOCK_REALTIME, &now);
  uint8_t *payload = frame + HEADER_BYTES;
  put32(payload + 0, 1);
  put32(payload + 4, (uint32_t)signal_number);
  put32(payload + 8, (uint32_t)code);
  put32(payload + 12, (uint32_t)getpid());
  put64(payload + 16, address);
  put64(payload + 24, (uint64_t)((int64_t)now.tv_sec * 1000000000 + (int64_t)now.tv_nsec));
  put64(payload + 32, atomic_load(&process_incarnation));
  put64(payload + 40, atomic_load(&next_sequence));
  put32(payload + 48, message_length);
  if (message_length > 0) memcpy(payload + FIXED_PAYLOAD_BYTES, text, message_length);
  uint32_t payload_length = FIXED_PAYLOAD_BYTES + message_length;
  frame[8] = KWIFTLOG_CRASH_FRAME_KIND;
  put32(frame, payload_length);
  put32(frame + 4, kwiftlog_crc32c(0, frame + 8, 1 + payload_length));
  size_t total = HEADER_BYTES + payload_length;
  size_t written = 0;
  while (written < total) {
    ssize_t result = write(descriptor, frame + written, total - written);
    if (result < 0) {
      if (errno == EINTR) continue;
      return -1;
    }
    written += (size_t)result;
  }
  fsync(descriptor);
  return (long)written;
}

static int handled_index(int signal_number) {
  for (size_t index = 0; index < HANDLED_COUNT; index++) {
    if (handled_signals[index] == signal_number) return (int)index;
  }
  return -1;
}

/// Whether the signal was sent (by `kill`, `raise`, `abort`) rather than raised
/// by a faulting instruction, which faults again when the handler returns.
static int sent_by_process(const siginfo_t *info) {
  if (info == NULL) return 1;
#if defined(__APPLE__)
  return info->si_code == 0 || info->si_code == SI_USER || info->si_code == SI_QUEUE;
#else
  return info->si_code <= 0;
#endif
}

static void crash_handler(int signal_number, siginfo_t *info, void *context) {
  (void)context;
  int index = handled_index(signal_number);
  if (atomic_exchange(&handling, 1) == 0) {
    uint64_t address = info != NULL ? (uint64_t)(uintptr_t)info->si_addr : 0;
    write_crash_frame(signal_number, info != NULL ? info->si_code : 0, address, NULL);
  }
  // Hand the signal to whoever had it before (the Swift backtracer, or the
  // default action and its core dump). A fault re-executes its instruction
  // when the handler returns and faults again into the restored handler,
  // with the real context; a signal sent by `kill`, `raise` or `abort` is
  // raised again and arrives once this handler returns.
  if (index >= 0) sigaction(signal_number, &previous_actions[index], NULL);
  if (signal_number == SIGABRT || sent_by_process(info)) raise(signal_number);
}

int kwiftlog_crash_install(int descriptor, uint64_t incarnation) {
  atomic_store(&spool_descriptor, descriptor);
  atomic_store(&process_incarnation, incarnation);
  if (!atomic_load(&crc_table_ready)) build_crc_table();
  if (atomic_exchange(&installed, 1) == 1) return 0;
#if defined(__linux__)
  if (swift_getFatalErrorMessageBuffer != NULL) message_source = swift_getFatalErrorMessageBuffer;
#else
  message_source = (char *(*)(void))dlsym(RTLD_DEFAULT, "swift_getFatalErrorMessageBuffer");
#endif
  // The handler runs on its own stack so that it still runs when the
  // crashing thread's stack is exhausted (on the installing thread).
  size_t stack_size = 64 * 1024;
  stack_t stack;
  stack.ss_sp = malloc(stack_size);
  stack.ss_size = stack_size;
  stack.ss_flags = 0;
  if (stack.ss_sp != NULL) sigaltstack(&stack, NULL);
  struct sigaction action;
  memset(&action, 0, sizeof(action));
  action.sa_sigaction = crash_handler;
  action.sa_flags = SA_SIGINFO | SA_ONSTACK;
  sigemptyset(&action.sa_mask);
  for (size_t index = 0; index < HANDLED_COUNT; index++) {
    if (sigaction(handled_signals[index], &action, &previous_actions[index]) != 0) return errno;
  }
  return 0;
}

void kwiftlog_crash_set_descriptor(int descriptor) { atomic_store(&spool_descriptor, descriptor); }

void kwiftlog_crash_set_next_sequence(uint64_t sequence) { atomic_store(&next_sequence, sequence); }

long kwiftlog_crash_write_frame(int signal_number, int code, uint64_t address, const char *message) {
  return write_crash_frame(signal_number, code, address, message);
}

#endif
