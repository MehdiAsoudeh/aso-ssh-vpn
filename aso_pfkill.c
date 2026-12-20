/* Kill pf states that belong to one local TCP port. Used only for ASO VPN app bypass. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <net/if.h>
#include <netinet/in.h>

#define PF_TABLE_NAME_SIZE 32
#define PF_OWNER_NAME_SIZE 64
#ifndef RTLABEL_LEN
#define RTLABEL_LEN 32
#endif
#define PF_ADDR_ADDRMASK 0
#define PF_OP_EQ 2

struct pf_addr {
    union {
        struct in_addr v4;
        struct in6_addr v6;
        u_int8_t addr8[16];
        u_int16_t addr16[8];
        u_int32_t addr32[4];
    } pfa;
};

struct pf_addr_wrap {
    union {
        struct {
            struct pf_addr addr;
            struct pf_addr mask;
        } a;
        char ifname[IFNAMSIZ];
        char tblname[PF_TABLE_NAME_SIZE];
        char rtlabelname[RTLABEL_LEN];
        u_int32_t rtlabel;
    } v;
    union {
        void *dyn __attribute__((aligned(8)));
        void *tbl __attribute__((aligned(8)));
        int dyncnt __attribute__((aligned(8)));
        int tblcnt __attribute__((aligned(8)));
    } p __attribute__((aligned(8)));
    u_int8_t type;
    u_int8_t iflags;
};

struct pf_port_range {
    u_int16_t port[2];
    u_int8_t op;
};

union pf_rule_xport {
    struct pf_port_range range;
    u_int16_t call_id;
    u_int32_t spi;
};

struct pfioc_state_addr_kill {
    struct pf_addr_wrap addr;
    u_int8_t reserved_[3];
    u_int8_t neg;
    union pf_rule_xport xport;
};

struct pfioc_state_kill {
    sa_family_t psk_af;
    u_int8_t psk_proto;
    u_int8_t psk_proto_variant;
    u_int8_t _pad;
    struct pfioc_state_addr_kill psk_src;
    struct pfioc_state_addr_kill psk_dst;
    char psk_ifname[IFNAMSIZ];
    char psk_ownername[PF_OWNER_NAME_SIZE];
};

#define DIOCKILLSTATES _IOWR('D', 41, struct pfioc_state_kill)

static void any_addr(struct pfioc_state_addr_kill *k) {
    memset(k, 0, sizeof(*k));
    k->addr.type = PF_ADDR_ADDRMASK;
}

static int kill_port(int fd, int port, int as_src) {
    struct pfioc_state_kill sk;
    memset(&sk, 0, sizeof(sk));
    sk.psk_af = AF_INET;
    sk.psk_proto = IPPROTO_TCP;
    any_addr(&sk.psk_src);
    any_addr(&sk.psk_dst);
    if (as_src) {
        sk.psk_src.xport.range.op = PF_OP_EQ;
        sk.psk_src.xport.range.port[0] = htons((u_int16_t)port);
        sk.psk_src.xport.range.port[1] = htons((u_int16_t)port);
    } else {
        sk.psk_dst.xport.range.op = PF_OP_EQ;
        sk.psk_dst.xport.range.port[0] = htons((u_int16_t)port);
        sk.psk_dst.xport.range.port[1] = htons((u_int16_t)port);
    }
    return ioctl(fd, DIOCKILLSTATES, &sk);
}

int main(int argc, char **argv) {
    int fd, i, port;
    if (argc < 2) return 0;
    fd = open("/dev/pf", O_RDWR);
    if (fd < 0) return 1;
    for (i = 1; i < argc; i++) {
        port = atoi(argv[i]);
        if (port <= 0 || port > 65535) continue;
        kill_port(fd, port, 1);
        kill_port(fd, port, 0);
    }
    close(fd);
    return 0;
}
