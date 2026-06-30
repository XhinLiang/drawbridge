#ifndef PF_SHIM_H
#define PF_SHIM_H
#include <stdint.h>

// Recover the original (pre-rdr) destination for a redirected connection.
// Addresses/ports are in network byte order. Returns 0 on success, -1 on error.
int pf_original_dst_v4(int pf_fd,
                       uint32_t saddr_be, uint16_t sport_be,
                       uint32_t daddr_be, uint16_t dport_be,
                       uint32_t *out_addr_be, uint16_t *out_port_be);

int pf_original_dst_v6(int pf_fd,
                       const uint8_t saddr16[16], uint16_t sport_be,
                       const uint8_t daddr16[16], uint16_t dport_be,
                       uint8_t out_addr16[16], uint16_t *out_port_be);

int pf_open(void);   // open("/dev/pf", O_RDWR); returns fd or -1

#endif
