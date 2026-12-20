#ifndef CKWIFTLOGCRASH_H
#define CKWIFTLOGCRASH_H

#include <stddef.h>
#include <stdint.h>

/// The spool frame kind of a crash frame (KwiftLog's `LogFrameKind.crash`).
#define KWIFTLOG_CRASH_FRAME_KIND 2

/// The longest fatal message a crash frame keeps, in bytes.
#define KWIFTLOG_CRASH_MESSAGE_LIMIT 4096

/// CRC-32C (Castagnoli) of `length` bytes at `bytes`, continuing `crc`
/// (pass 0 to start). The one implementation spool writers, the crash
/// handler and readers share, so their checksums always agree.
uint32_t kwiftlog_crc32c(uint32_t crc, const void *bytes, size_t length);

/// Installs the crash handler for `SIGSEGV`, `SIGBUS`, `SIGILL`, `SIGTRAP`,
/// `SIGFPE` and `SIGABRT`, writing crash frames to `descriptor` for the
/// process incarnation `incarnation`. Everything the handler needs is
/// reserved here, while the process is healthy. Installing again only
/// updates the descriptor and incarnation. Answers 0, or an `errno` value.
/// Does nothing and answers 0 where the platform has no signals.
int kwiftlog_crash_install(int descriptor, uint64_t incarnation);

/// The spool descriptor crash frames go to from now on (after a rotation).
void kwiftlog_crash_set_descriptor(int descriptor);

/// The sequence number the next record would take, which a crash frame
/// records so its record follows the process's last one.
void kwiftlog_crash_set_next_sequence(uint64_t sequence);

/// Writes a crash frame for `signal` as the handler would, with `message`
/// as the fatal message when it is not NULL (else the Swift runtime's own
/// message buffer). For the crash writer and tests; answers the bytes
/// written or -1.
long kwiftlog_crash_write_frame(int signal, int code, uint64_t address, const char *message);

#endif
