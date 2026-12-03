// The guest's socket tool of the socket test (tests/TVMMTests/LinuxSockets.swift),
// which busybox has no applet for. Over AF_VSOCK streams:
//   vsock send <port> <bytes>   connect to the host's port, send that many
//                               patterned bytes, say there are no more, and
//                               read what comes back to its end: prints
//                               "<sent>:<received>:<differing>"
//   vsock serve <port>          listen on the port, print "listening", and
//                               send the one connection that comes what it
//                               sent, once it has said there is no more
//   vsock hold <port>           connect to the host's port and wait for the
//                               connection's end: prints "connected", then
//                               the error number the wait ended with (0: an
//                               orderly end)
// A connection that cannot be made prints "refused:<error number>".
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

#ifndef AF_VSOCK
#define AF_VSOCK 40
#endif
struct address {
  unsigned short family, reserved;
  unsigned int port, cid;
  unsigned char zero[4];
};

static unsigned char pattern(size_t at) { return (unsigned char)(at * 131 + (at >> 9)); }

static int dial(const char *port) {
  struct address to = {AF_VSOCK, 0, (unsigned)strtoul(port, 0, 10), 2, {0}};
  int fd = socket(AF_VSOCK, SOCK_STREAM, 0);
  if (fd < 0 || connect(fd, (struct sockaddr *)&to, sizeof to) != 0) {
    printf("refused:%d\n", errno);
    exit(1);
  }
  return fd;
}

static int all(int fd, const unsigned char *bytes, size_t count) {
  while (count > 0) {
    ssize_t done = send(fd, bytes, count, MSG_NOSIGNAL);
    if (done < 0 && errno == EINTR) continue;
    if (done <= 0) return 0;
    bytes += done;
    count -= (size_t)done;
  }
  return 1;
}

int main(int argc, char **argv) {
  static unsigned char buffer[65536];
  setvbuf(stdout, 0, _IONBF, 0);
  if (argc == 4 && strcmp(argv[1], "send") == 0) {
    size_t total = strtoul(argv[3], 0, 10), sent = 0, received = 0, differing = 0;
    int fd = dial(argv[2]);
    while (sent < total) {
      size_t count = total - sent < sizeof buffer ? total - sent : sizeof buffer;
      for (size_t i = 0; i < count; i++) buffer[i] = pattern(sent + i);
      if (!all(fd, buffer, count)) break;
      sent += count;
    }
    shutdown(fd, SHUT_WR);
    for (;;) {
      ssize_t count = recv(fd, buffer, sizeof buffer, 0);
      if (count < 0 && errno == EINTR) continue;
      if (count <= 0) break;
      for (ssize_t i = 0; i < count; i++)
        if (buffer[i] != pattern(received + (size_t)i)) differing++;
      received += (size_t)count;
    }
    printf("%zu:%zu:%zu\n", sent, received, differing);
    return 0;
  }
  if (argc == 3 && strcmp(argv[1], "serve") == 0) {
    struct address at = {AF_VSOCK, 0, (unsigned)strtoul(argv[2], 0, 10), 0xffffffffu, {0}};
    int fd = socket(AF_VSOCK, SOCK_STREAM, 0);
    if (fd < 0 || bind(fd, (struct sockaddr *)&at, sizeof at) != 0 || listen(fd, 1) != 0) return 1;
    printf("listening\n");
    int peer = accept(fd, 0, 0);
    if (peer < 0) return 1;
    size_t held = 0, capacity = 1 << 20;
    unsigned char *whole = malloc(capacity);
    for (;;) {
      if (held == capacity) whole = realloc(whole, capacity *= 2);
      ssize_t count = recv(peer, whole + held, capacity - held, 0);
      if (count < 0 && errno == EINTR) continue;
      if (count <= 0) break;
      held += (size_t)count;
    }
    all(peer, whole, held);
    close(peer);
    return 0;
  }
  if (argc == 3 && strcmp(argv[1], "hold") == 0) {
    int fd = dial(argv[2]);
    printf("connected\n");
    ssize_t count;
    do count = recv(fd, buffer, sizeof buffer, 0); while (count > 0 || (count < 0 && errno == EINTR));
    printf("%d\n", count < 0 ? errno : 0);
    return 0;
  }
  return 2;
}
