// TUN GO/NO-GO spike: confirm a raw utun (created via PF_SYSTEM, root, NO
// NetworkExtension) captures LOCALLY-ORIGINATED traffic once a route points at
// it. This is the interception primitive pf could not provide.
//
// Compile (no root): cc -o spike/utun_spike spike/utun_spike.c
// Run: see spike/run-tun-spike.sh (needs root to create utun + add route).
#include <stdio.h>
#include <string.h>
#include <stdlib.h>
#include <signal.h>
#include <unistd.h>
#include <errno.h>
#include <sys/socket.h>
#include <sys/ioctl.h>
#include <sys/kern_control.h>
#include <sys/sys_domain.h>
#include <net/if.h>

#ifndef UTUN_CONTROL_NAME
#define UTUN_CONTROL_NAME "com.apple.net.utun_control"
#endif
#ifndef UTUN_OPT_IFNAME
#define UTUN_OPT_IFNAME 2
#endif

static void on_alarm(int sig) {
    (void)sig;
    fprintf(stderr, "TUN RESULT: NO-GO (no packet captured within timeout — "
                    "utun did not receive locally-originated traffic)\n");
    _exit(4);
}

int main(void) {
    int fd = socket(PF_SYSTEM, SOCK_DGRAM, SYSPROTO_CONTROL);
    if (fd < 0) { perror("socket(PF_SYSTEM) (need root)"); return 2; }

    struct ctl_info ci; memset(&ci, 0, sizeof ci);
    strncpy(ci.ctl_name, UTUN_CONTROL_NAME, sizeof ci.ctl_name);
    if (ioctl(fd, CTLIOCGINFO, &ci) < 0) { perror("CTLIOCGINFO"); return 2; }

    struct sockaddr_ctl sc; memset(&sc, 0, sizeof sc);
    sc.sc_len = sizeof sc;
    sc.sc_family = AF_SYSTEM;
    sc.ss_sysaddr = AF_SYS_CONTROL;
    sc.sc_id = ci.ctl_id;
    sc.sc_unit = 0;  // 0 → kernel auto-assigns the next free utun
    if (connect(fd, (struct sockaddr *)&sc, sizeof sc) < 0) { perror("connect utun (need root)"); return 2; }

    char name[IFNAMSIZ]; socklen_t nl = sizeof name;
    if (getsockopt(fd, SYSPROTO_CONTROL, UTUN_OPT_IFNAME, name, &nl) < 0) { perror("UTUN_OPT_IFNAME"); return 2; }
    printf("utun: %s\n", name); fflush(stdout);

    signal(SIGALRM, on_alarm);
    alarm(12);  // if no packet is routed in, NO-GO

    unsigned char buf[2048];
    ssize_t n = read(fd, buf, sizeof buf);   // first 4 bytes = protocol family, then the IP packet
    alarm(0);
    if (n <= 4) { fprintf(stderr, "short read (%zd)\n", n); return 5; }

    unsigned ver = buf[4] >> 4;
    printf("CAPTURED %zd bytes, IP version %u, first IP bytes:", n, ver);
    for (int i = 4; i < 4 + 8 && i < n; i++) printf(" %02x", buf[i]);
    printf("\nTUN RESULT: GO\n");
    close(fd);
    return 0;
}
