// The input test's guest side (tests/TVMMTests/LinuxInput.swift): find the
// machine's input devices, say what each told the kernel it is, then print
// every update the kernel hands on, as it arrives. A press of Caps Lock
// turns the keyboard's Caps Lock light on, a release of Escape ends it.
#include <dirent.h>
#include <fcntl.h>
#include <linux/input.h>
#include <poll.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <sys/sysmacros.h>
#include <unistd.h>

#define DEVICES 8

static char names[DEVICES][64];
static struct pollfd waits[DEVICES];
static char lines[DEVICES][4096];
static int count;

static int has(const unsigned char *bits, int bit) { return bits[bit / 8] >> (bit % 8) & 1; }

int main(void) {
  DIR *all = opendir("/sys/class/input");
  if (!all) return 1;
  struct dirent *entry;
  while ((entry = readdir(all)) && count < DEVICES) {
    if (strncmp(entry->d_name, "event", 5)) continue;
    char path[300], node[300];
    unsigned major, minor;
    snprintf(path, sizeof path, "/sys/class/input/%s/dev", entry->d_name);
    FILE *numbers = fopen(path, "r");
    if (!numbers) continue;
    int read = fscanf(numbers, "%u:%u", &major, &minor);
    fclose(numbers);
    if (read != 2) continue;
    snprintf(node, sizeof node, "/tmp/%s", entry->d_name);
    mknod(node, S_IFCHR | 0600, makedev(major, minor));
    int device = open(node, O_RDWR);
    if (device < 0) continue;
    if (ioctl(device, EVIOCGNAME(sizeof names[count]), names[count]) < 0) continue;
    // "Tessera Keyboard" is the keyboard: the name's second word.
    char *word = strchr(names[count], ' ');
    if (!word || strncmp(names[count], "Tessera ", 8)) {
      close(device);
      continue;
    }
    memmove(names[count], word + 1, strlen(word));
    unsigned char types[4] = {0}, properties[4] = {0}, keys[96] = {0}, axes[8] = {0};
    struct input_absinfo first = {0}, slot = {0};
    struct input_id id = {0};
    ioctl(device, EVIOCGBIT(0, sizeof types), types);
    ioctl(device, EVIOCGPROP(sizeof properties), properties);
    ioctl(device, EVIOCGBIT(EV_KEY, sizeof keys), keys);
    ioctl(device, EVIOCGBIT(EV_ABS, sizeof axes), axes);
    ioctl(device, EVIOCGID, &id);
    if (has(axes, ABS_X)) ioctl(device, EVIOCGABS(ABS_X), &first);
    if (has(axes, ABS_MT_POSITION_X)) ioctl(device, EVIOCGABS(ABS_MT_POSITION_X), &first);
    if (has(axes, ABS_MT_SLOT)) ioctl(device, EVIOCGABS(ABS_MT_SLOT), &slot);
    // kind: which event types: is it a direct device: has it the A key,
    // the left button, the touch button: its coordinate span: its slots
    printf("tvmm-guest-input-device:%s:%s%s%s%s:%d:%d%d%d:%d:%d:%d:\n", names[count],
           has(types, EV_KEY) ? "K" : "", has(types, EV_REL) ? "R" : "",
           has(types, EV_ABS) ? "A" : "", has(types, EV_LED) ? "L" : "",
           has(properties, INPUT_PROP_DIRECT), has(keys, KEY_A), has(keys, BTN_LEFT),
           has(keys, BTN_TOUCH), first.maximum - first.minimum, slot.maximum - slot.minimum + 1,
           id.product);
    waits[count].fd = device;
    waits[count].events = POLLIN;
    count++;
  }
  closedir(all);
  printf("tvmm-guest-input-ready:%d:\n", count);
  fflush(stdout);
  for (;;) {
    if (poll(waits, count, -1) <= 0) return 1;
    for (int index = 0; index < count; index++) {
      if (!(waits[index].revents & POLLIN)) continue;
      struct input_event events[64];
      long size = read(waits[index].fd, events, sizeof events);
      for (long at = 0; at < size / (long)sizeof events[0]; at++) {
        struct input_event *event = &events[at];
        char *line = lines[index];
        if (event->type == EV_SYN) {
          if (!*line) continue;
          printf("tvmm-guest-input:%s:%s:\n", names[index], line + 1);
          fflush(stdout);
          *line = 0;
          continue;
        }
        // What the guest's own input layer adds is not the router's.
        if (event->type == EV_MSC || event->type == EV_LED) continue;
        if (event->type == EV_KEY && event->value == 2) continue;
        size_t used = strlen(line);
        snprintf(line + used, sizeof lines[index] - used, ",%u.%u.%d", event->type, event->code,
                 event->value);
        if (event->type == EV_KEY && event->code == KEY_CAPSLOCK && event->value == 1) {
          struct input_event light[2] = {{.type = EV_LED, .code = LED_CAPSL, .value = 1},
                                         {.type = EV_SYN, .code = SYN_REPORT}};
          if (write(waits[index].fd, light, sizeof light) != sizeof light) return 1;
        }
        if (event->type == EV_KEY && event->code == KEY_ESC && event->value == 0) {
          printf("tvmm-guest-input:%s:%s:\ntvmm-guest-input-done:\n", names[index], line + 1);
          fflush(stdout);
          return 0;
        }
      }
    }
  }
}
