#ifndef KIRA_MAC_GLASS_H
#define KIRA_MAC_GLASS_H
#include <stdint.h>
void kira_mac_glass_attach(void *window, void *host_view);
int32_t kira_mac_glass_chrome_enable(void *window);
void kira_mac_glass_chrome_geometry(double leadingWidth, double toolbarHeight);
int32_t kira_mac_glass_begin(double height);
int32_t kira_mac_glass_surface(double x, double y, double w, double h, double radius,
                              double bend, double blur, double r, double g, double b, double opacity);
void kira_mac_glass_end(void);
#endif
