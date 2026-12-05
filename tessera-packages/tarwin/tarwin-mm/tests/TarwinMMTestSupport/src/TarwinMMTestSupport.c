#include "TarwinMMTestSupport.h"

#include <errno.h>
#include <signal.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <unistd.h>

int tarwinMMStoreFaults(uintptr_t address) {
  volatile unsigned char *byte = (volatile unsigned char *)address;
  pid_t child = fork();
  if (child == 0) {
    // The fault is the answer; the test runner's crash reporter stays out.
    signal(SIGSEGV, SIG_DFL);
    signal(SIGBUS, SIG_DFL);
    *byte = 1;
    _exit(0);
  }
  if (child < 0) { return -1; }

  int status = 0;
  while (waitpid(child, &status, 0) < 0) {
    if (errno != EINTR) { return -1; }
  }
  if (WIFEXITED(status) && WEXITSTATUS(status) == 0) { return 0; }
  if (WIFSIGNALED(status)) {
    int termination = WTERMSIG(status);
    if (termination == SIGSEGV || termination == SIGBUS) { return 1; }
  }
  return -1;
}
