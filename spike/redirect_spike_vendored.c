// Self-contained spike: compiles WITHOUT <net/pfvar.h> (absent from CLT SDK) by
// vendoring the same pfioc_natlook ABI as Sources/CPFShim/pf_shim.c.
// Compile (no root): cc -o spike/redirect_spike_vendored spike/redirect_spike_vendored.c
// Run (needs root pf): see spike/README.md.
#include <stdio.h>
#include <string.h>
#include <stdlib.h>
#include <signal.h>
#include <unistd.h>
#include <fcntl.h>
#include <errno.h>
#include <arpa/inet.h>
#include <sys/socket.h>
#include <sys/ioctl.h>
#include <netinet/in.h>

static void on_alarm(int sig) {
    (void)sig;
    fprintf(stderr, "SPIKE RESULT: NO-GO (no redirected connection within timeout — "
                    "pf rdr did not capture locally-originated traffic)\n");
    _exit(4);
}

union pf_addr_shim {
    struct in_addr  v4;
    struct in6_addr v6;
    uint8_t         addr8[16];
};
struct pfioc_natlook_shim {
    union pf_addr_shim saddr, daddr, rsaddr, rdaddr;
    uint16_t sport, dport, rsport, rdport;
    uint8_t  af, proto, direction;
};
#ifndef DIOCNATLOOK
#define DIOCNATLOOK _IOWR('D', 23, struct pfioc_natlook_shim)
#endif
#define PF_OUT_SHIM 2

int main(void) {
    int s = socket(AF_INET, SOCK_STREAM, 0);
    int yes = 1; setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &yes, sizeof yes);
    struct sockaddr_in a; memset(&a, 0, sizeof a);
    a.sin_family = AF_INET; a.sin_port = htons(8443);
    a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    if (bind(s, (struct sockaddr*)&a, sizeof a) < 0) { perror("bind"); return 1; }
    listen(s, 1);
    printf("listening on 127.0.0.1:8443 — now run the nc trigger\n"); fflush(stdout);

    signal(SIGALRM, on_alarm);
    alarm(8);  // if no redirected connection arrives, rdr didn't capture → NO-GO

    struct sockaddr_in peer; socklen_t plen = sizeof peer;
    int c = accept(s, (struct sockaddr*)&peer, &plen);
    alarm(0);
    struct sockaddr_in local; socklen_t llen = sizeof local;
    getsockname(c, (struct sockaddr*)&local, &llen);

    int dev = open("/dev/pf", O_RDWR);
    if (dev < 0) { perror("open /dev/pf (need root)"); return 2; }

    struct pfioc_natlook_shim nl; memset(&nl, 0, sizeof nl);
    nl.direction = PF_OUT_SHIM; nl.af = AF_INET; nl.proto = IPPROTO_TCP;
    nl.saddr.v4 = peer.sin_addr;  nl.sport = peer.sin_port;
    nl.daddr.v4 = local.sin_addr; nl.dport = local.sin_port;
    if (ioctl(dev, DIOCNATLOOK, &nl) < 0) { perror("DIOCNATLOOK (ABI mismatch?)"); return 3; }

    char buf[64];
    inet_ntop(AF_INET, &nl.rdaddr.v4, buf, sizeof buf);
    printf("ORIGINAL DST = %s:%d\n", buf, ntohs(nl.rdport));
    printf("SPIKE RESULT: GO\n");
    close(c); close(s); close(dev);
    return 0;
}
