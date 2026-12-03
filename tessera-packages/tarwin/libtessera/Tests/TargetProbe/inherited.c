// What the process is started with beyond its first handle. The boot code
// hands over one handle name in a register; the kernel half leaves the name
// of the process's job handle in the image header's verdict word, where it
// stays until the process reports.
extern const volatile unsigned long long probe_image_header[];

unsigned long long probe_inherited_job(void) { return probe_image_header[3]; }

// Where the image is mapped. The kernel half publishes the time page at a
// distance from it that both halves know.
unsigned long long probe_image_address(void) { return (unsigned long long)probe_image_header; }
