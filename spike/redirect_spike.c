// Plan 3 GO/NO-GO spike: confirm macOS pf can redirect a locally-originated
// TCP connection to a local listener AND that DIOCNATLOOK recovers the original
// destination. Requires admin (pf) to exercise; see spike/README.md.
//
// If <net/pfvar.h> is absent from your SDK, this file documents the same ABI
// vendored in Sources/CPFShim/pf_shim.c. This variant includes the system
// header when available; if it is not, build against the shim instead.
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include <fcntl.h>
#include <errno.h>
#include <arpa/inet.h>
#include <sys/socket.h>
#include <sys/ioctl.h>
#include <netinet/in.h>
#include <net/if.h>
#include <net/pfvar.h>

int main(void) {
    int s = socket(AF_INET, SOCK_STREAM, 0);
    int yes = 1; setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &yes, sizeof yes);
    struct sockaddr_in a = {0};
    a.sin_family = AF_INET; a.sin_port = htons(8443);
    a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    if (bind(s, (struct sockaddr*)&a, sizeof a) < 0) { perror("bind"); return 1; }
    listen(s, 1);
    printf("listening on 127.0.0.1:8443\n"); fflush(stdout);

    struct sockaddr_in peer; socklen_t plen = sizeof peer;
    int c = accept(s, (struct sockaddr*)&peer, &plen);
    struct sockaddr_in local; socklen_t llen = sizeof local;
    getsockname(c, (struct sockaddr*)&local, &llen);

    int dev = open("/dev/pf", O_RDWR);
    if (dev < 0) { perror("open /dev/pf"); return 2; }

    struct pfioc_natlook nl; memset(&nl, 0, sizeof nl);
    nl.direction = PF_OUT;
    nl.af = AF_INET;
    nl.proto = IPPROTO_TCP;
    nl.saddr.v4 = peer.sin_addr;   nl.sport = peer.sin_port;
    nl.daddr.v4 = local.sin_addr;  nl.dport = local.sin_port;
    if (ioctl(dev, DIOCNATLOOK, &nl) < 0) { perror("DIOCNATLOOK"); return 3; }

    char buf[64];
    inet_ntop(AF_INET, &nl.rdaddr.v4, buf, sizeof buf);
    printf("ORIGINAL DST = %s:%d\n", buf, ntohs(nl.rdport));
    close(c); close(s); close(dev);
    return 0;
}
