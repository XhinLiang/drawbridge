#ifndef TUN_SHIM_H
#define TUN_SHIM_H
#include <stddef.h>
// Create a utun interface (PF_SYSTEM, no NetworkExtension; needs root).
// Writes the assigned name (e.g. "utun8") into name_out. Returns the fd or -1.
int tun_open(char *name_out, size_t name_len);
#endif
