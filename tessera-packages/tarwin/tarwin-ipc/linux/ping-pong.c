// The Linux side of the IPC round-trip gate (Tarwin sections 16.4 rule 4 and
// 34.2): a 64-byte request and a 64-byte reply between two processes on one
// CPU, over a pair of pipes, a Unix socket pair, or a futex pair beside
// shared memory. It measures as Sources/TarwinIPCRoundTrip does: untimed
// warm-up calls, then one interval over the timed calls, read from
// CLOCK_MONOTONIC; the caller fills each request and checks each reply, and
// the server answers with every body byte incremented.
//
//   ping-pong pipe|unix-socket|futex [--cpu N] [--warmup N] [--rounds N]
//
// Prints the trial as tab-separated lines; `microseconds` is the value, to
// the picosecond, rounded down. Exits nonzero without printing a capture when
// any call failed, the server did not finish cleanly, or the complete capture
// could not be written.
#define _GNU_SOURCE
#include <errno.h>
#include <inttypes.h>
#include <linux/futex.h>
#include <sched.h>
#include <signal.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/prctl.h>
#include <sys/socket.h>
#include <sys/syscall.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

enum { message_bytes = 64, header_bytes = 24 };

enum workload { over_pipe, over_socket, over_futex };

// What the two processes share for the futex workload. Each word is 0 while
// its owner has nothing to take, 1 for a message and 2 for the end.
struct shared {
  _Atomic uint32_t request;
  _Atomic uint32_t reply;
  uint8_t message[message_bytes];
  uint8_t answer[message_bytes];
};

static void fail(const char *what) {
  perror(what);
  exit(2);
}

static uint64_t now(void) {
  struct timespec ts;
  if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) fail("clock_gettime");
  return (uint64_t)ts.tv_sec * 1000000000u + (uint64_t)ts.tv_nsec;
}

static int all(int fd, uint8_t *bytes, int writing) {
  size_t done = 0;
  while (done < message_bytes) {
    ssize_t count = writing ? write(fd, bytes + done, message_bytes - done)
                            : read(fd, bytes + done, message_bytes - done);
    if (count < 0 && errno == EINTR) continue;
    if (count <= 0) return 0;
    done += (size_t)count;
  }
  return 1;
}

static long futex(_Atomic uint32_t *word, int operation, uint32_t value) {
  return syscall(SYS_futex, word, operation, value, NULL, NULL, 0);
}

// Wait until `word` is not 0, take what it holds and leave 0.
static uint32_t take(_Atomic uint32_t *word) {
  for (;;) {
    uint32_t value = atomic_exchange(word, 0);
    if (value != 0) return value;
    futex(word, FUTEX_WAIT, 0);
  }
}

static void give(_Atomic uint32_t *word, uint32_t value) {
  atomic_store(word, value);
  futex(word, FUTEX_WAKE, 1);
}

static void answer(uint8_t *bytes) {
  bytes[16] = 1;
  for (int index = header_bytes; index < message_bytes; index++) bytes[index]++;
}

static void serve(enum workload workload, int in, int out, struct shared *shared) {
  uint8_t bytes[message_bytes];
  if (workload == over_futex) {
    while (take(&shared->request) == 1) {
      memcpy(bytes, shared->message, message_bytes);
      answer(bytes);
      memcpy(shared->answer, bytes, message_bytes);
      give(&shared->reply, 1);
    }
    return;
  }
  while (all(in, bytes, 0)) {
    answer(bytes);
    if (!all(out, bytes, 1)) return;
  }
}

// One call. Returns 1 when the reply is the answer to this request.
static int call(enum workload workload, int in, int out, struct shared *shared, uint8_t seed) {
  uint8_t request[message_bytes], reply[message_bytes];
  memset(request, 0, header_bytes);
  memset(request + header_bytes, seed, message_bytes - header_bytes);
  if (workload == over_futex) {
    memcpy(shared->message, request, message_bytes);
    give(&shared->request, 1);
    if (take(&shared->reply) != 1) return 0;
    memcpy(reply, shared->answer, message_bytes);
  } else {
    if (!all(out, request, 1) || !all(in, reply, 0)) return 0;
  }
  if ((reply[16] & 1) == 0) return 0;
  for (int index = header_bytes; index < message_bytes; index++) {
    if (reply[index] != (uint8_t)(seed + 1)) return 0;
  }
  return 1;
}

static uint64_t number(const char *text) {
  // Measurement options use the same canonical positional decimal spelling
  // as the capture: no sign, whitespace, grouping or empty digit string.
  if (text[0] < '0' || text[0] > '9') {
    fprintf(stderr, "not a number: %s\n", text);
    exit(2);
  }
  uint64_t value = 0;
  for (const char *at = text; *at != 0; at++) {
    if (*at < '0' || *at > '9' || value > (UINT64_MAX - (uint64_t)(*at - '0')) / 10) {
      fprintf(stderr, "not a number: %s\n", text);
      exit(2);
    }
    value = value * 10 + (uint64_t)(*at - '0');
  }
  return value;
}

int main(int argc, char **argv) {
  const char *name = argc > 1 ? argv[1] : "";
  enum workload workload;
  if (strcmp(name, "pipe") == 0) workload = over_pipe;
  else if (strcmp(name, "unix-socket") == 0) workload = over_socket;
  else if (strcmp(name, "futex") == 0) workload = over_futex;
  else {
    fprintf(stderr, "usage: ping-pong pipe|unix-socket|futex [--cpu N] [--warmup N] [--rounds N]\n");
    return 2;
  }
  int cpu = sched_getcpu();
  uint64_t warmup = 10000, rounds = 200000;
  for (int index = 2; index + 1 < argc; index += 2) {
    if (strcmp(argv[index], "--cpu") == 0) {
      uint64_t named = number(argv[index + 1]);
      if (named >= CPU_SETSIZE) {
        fprintf(stderr, "cpu outside the affinity mask: %s\n", argv[index + 1]);
        return 2;
      }
      cpu = (int)named;
    }
    else if (strcmp(argv[index], "--warmup") == 0) warmup = number(argv[index + 1]);
    else if (strcmp(argv[index], "--rounds") == 0) rounds = number(argv[index + 1]);
    else {
      fprintf(stderr, "unknown option: %s\n", argv[index]);
      return 2;
    }
  }
  if ((argc - 2) % 2 != 0 || rounds == 0) {
    fprintf(stderr, "an option needs a value, and --rounds at least 1\n");
    return 2;
  }

  if (cpu < 0 || cpu >= CPU_SETSIZE) {
    fprintf(stderr, "cpu outside the affinity mask: %d\n", cpu);
    return 2;
  }

  // Both processes on the one CPU, set before the fork so the child starts there.
  cpu_set_t set;
  CPU_ZERO(&set);
  CPU_SET(cpu, &set);
  if (sched_setaffinity(0, sizeof set, &set) != 0) fail("sched_setaffinity");

  int toServer[2] = {-1, -1}, toClient[2] = {-1, -1};
  struct shared *shared = NULL;
  switch (workload) {
  case over_pipe:
    if (pipe(toServer) != 0 || pipe(toClient) != 0) fail("pipe");
    break;
  case over_socket: {
    int pair[2];
    if (socketpair(AF_UNIX, SOCK_STREAM, 0, pair) != 0) fail("socketpair");
    toServer[0] = toClient[1] = pair[0];
    toClient[0] = toServer[1] = pair[1];
    break;
  }
  case over_futex:
    shared = mmap(NULL, sizeof *shared, PROT_READ | PROT_WRITE, MAP_SHARED | MAP_ANONYMOUS, -1, 0);
    if (shared == MAP_FAILED) fail("mmap");
    break;
  }

  pid_t server = fork();
  if (server < 0) fail("fork");
  if (server == 0) {
    prctl(PR_SET_PDEATHSIG, SIGKILL);
    if (workload == over_pipe) {
      close(toServer[1]);
      close(toClient[0]);
    }
    serve(workload, toServer[0], toClient[1], shared);
    _exit(0);
  }
  if (workload == over_pipe) {
    close(toServer[0]);
    close(toClient[1]);
  }

  uint64_t failures = 0;
  uint8_t seed = 0;
  for (uint64_t round = 0; round < warmup; round++) {
    failures += !call(workload, toClient[0], toServer[1], shared, ++seed);
  }
  uint64_t start = now();
  for (uint64_t round = 0; round < rounds; round++) {
    failures += !call(workload, toClient[0], toServer[1], shared, ++seed);
  }
  uint64_t nanoseconds = now() - start;

  if (workload == over_futex) give(&shared->request, 2);
  else if (workload == over_socket) shutdown(toServer[1], SHUT_RDWR);
  else close(toServer[1]);
  int status = 0;
  pid_t waited = -1;
  while ((waited = waitpid(server, &status, 0)) < 0 && errno == EINTR) {}
  if (waited != server || failures != 0 || nanoseconds == 0 || !WIFEXITED(status) ||
      WEXITSTATUS(status) != 0)
    return 1;
  unsigned __int128 picoseconds = (unsigned __int128)nanoseconds * 1000 / rounds;
  if (picoseconds > UINT64_MAX) return 1;

  // The capture is evidence only when it is complete and durable. Validate
  // every condition before the first output byte, then make a stdio or
  // backing-store error a failed trial rather than silently trusting a
  // truncated canonical record.
  printf("tarwin-ipc-round-trip\tv1\n");
  printf("system\tlinux\nworkload\t%s\ncpu\t%d\nbytes\t%d\n", name, cpu, message_bytes);
  printf("warmup\t%" PRIu64 "\nrounds\t%" PRIu64 "\n", warmup, rounds);
  printf("nanoseconds\t%" PRIu64 "\nfailures\t%" PRIu64 "\n", nanoseconds, failures);
  printf("microseconds\t%" PRIu64 ".%06" PRIu64 "\n", (uint64_t)(picoseconds / 1000000),
         (uint64_t)(picoseconds % 1000000));
  if (fflush(stdout) != 0 || ferror(stdout)) {
    fprintf(stderr, "could not write the complete capture\n");
    return 1;
  }
  return 0;
}
