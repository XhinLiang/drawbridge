#include "pf_shim.h"
#include <string.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <netinet/in.h>

// ---------------------------------------------------------------------------
// VENDORED pf ABI.
//
// macOS Command-Line-Tools SDKs do NOT ship <net/pfvar.h> (it is a private
// kernel header), so the `struct pfioc_natlook` layout and the DIOCNATLOOK
// ioctl number are reproduced here verbatim from XNU's bsd/net/pfvar.h.
//
// This MUST be validated by the root spike (Plan 3, Task 1) on a real machine:
// _IOWR encodes sizeof(struct pfioc_natlook) into the ioctl number, so any
// layout/size drift from the running kernel makes DIOCNATLOOK fail (ENOTTY).
// If the spike fails, fix the layout here — this file is the single owner of
// the vendored ABI.
// ---------------------------------------------------------------------------

union pf_addr_shim {
    struct in_addr  v4;
    struct in6_addr v6;
    uint8_t         addr8[16];
};

struct pfioc_natlook_shim {
    union pf_addr_shim saddr;
    union pf_addr_shim daddr;
    union pf_addr_shim rsaddr;
    union pf_addr_shim rdaddr;
    uint16_t           sport;
    uint16_t           dport;
    uint16_t           rsport;
    uint16_t           rdport;
    uint8_t            af;        // sa_family_t is __uint8_t on Darwin
    uint8_t            proto;
    uint8_t            direction;
};

#ifndef DIOCNATLOOK
#define DIOCNATLOOK _IOWR('D', 23, struct pfioc_natlook_shim)
#endif

#define PF_OUT_SHIM 2  // PF_OUT

int pf_open(void) { return open("/dev/pf", O_RDWR); }

int pf_original_dst_v4(int fd, uint32_t saddr_be, uint16_t sport_be,
                       uint32_t daddr_be, uint16_t dport_be,
                       uint32_t *out_addr_be, uint16_t *out_port_be) {
    struct pfioc_natlook_shim nl;
    memset(&nl, 0, sizeof nl);
    nl.direction = PF_OUT_SHIM;
    nl.af = AF_INET;
    nl.proto = IPPROTO_TCP;
    nl.saddr.v4.s_addr = saddr_be; nl.sport = sport_be;
    nl.daddr.v4.s_addr = daddr_be; nl.dport = dport_be;
    if (ioctl(fd, DIOCNATLOOK, &nl) < 0) return -1;
    *out_addr_be = nl.rdaddr.v4.s_addr;
    *out_port_be = nl.rdport;
    return 0;
}

int pf_original_dst_v6(int fd, const uint8_t s16[16], uint16_t sport_be,
                       const uint8_t d16[16], uint16_t dport_be,
                       uint8_t out16[16], uint16_t *out_port_be) {
    struct pfioc_natlook_shim nl;
    memset(&nl, 0, sizeof nl);
    nl.direction = PF_OUT_SHIM;
    nl.af = AF_INET6;
    nl.proto = IPPROTO_TCP;
    memcpy(nl.saddr.addr8, s16, 16); nl.sport = sport_be;
    memcpy(nl.daddr.addr8, d16, 16); nl.dport = dport_be;
    if (ioctl(fd, DIOCNATLOOK, &nl) < 0) return -1;
    memcpy(out16, nl.rdaddr.addr8, 16);
    *out_port_be = nl.rdport;
    return 0;
}
