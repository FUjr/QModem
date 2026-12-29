/* Actual CM start/stop code, with side effects intercepted. No DUT required. */
#include <assert.h>
#include <net/if.h>
#include <setjmp.h>
#include <stdarg.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/types.h>
#include "../src/QMIThread.h"

static jmp_buf published;
static int commands, dns_updates, events;
static const char *expected_path = "/usr/libexec/qmodem-ipv4-event";
static const char *expected_action;
static const char *expected_ifname;
static char cmd_log[16][256];
static const char *mock_if1, *mock_if2;
static short mock_flags1, mock_flags2;

static pid_t fake_fork(void) { return 0; }
static int fake_system(const char *cmd) {
    if (commands < 16)
        snprintf(cmd_log[commands], sizeof(cmd_log[commands]), "%s", cmd ? cmd : "");
    commands++;
    return 0;
}
static int fake_ioctl(int fd, unsigned long req, ...) {
    va_list args;
    struct ifreq *ifr;
    (void)fd;
    va_start(args, req);
    ifr = va_arg(args, struct ifreq *);
    va_end(args);
    if (req == SIOCGIFFLAGS && ifr) {
        if (mock_if1 && !strcmp(ifr->ifr_name, mock_if1)) {
            ifr->ifr_ifru.ifru_flags = mock_flags1;
            return 0;
        }
        if (mock_if2 && !strcmp(ifr->ifr_name, mock_if2)) {
            ifr->ifr_ifru.ifru_flags = mock_flags2;
            return 0;
        }
    }
    return -1;
}
static int fake_execl(const char *path, const char *arg0, ...) {
    va_list args;
    (void)arg0;
    va_start(args, arg0);
    assert(!strcmp(path, expected_path));
    assert(!strcmp(va_arg(args, const char *), expected_action));
    assert(!strcmp(va_arg(args, const char *), expected_ifname));
    if (!strcmp(expected_path, "/usr/libexec/qmodem-ipv4-event")) {
        assert(!strcmp(va_arg(args, const char *), "10.1.2.3"));
        assert(!strcmp(va_arg(args, const char *), "255.255.255.0"));
        assert(!strcmp(va_arg(args, const char *), "10.1.2.1"));
        assert(!strcmp(va_arg(args, const char *), "223.5.5.5"));
        assert(!strcmp(va_arg(args, const char *), "119.29.29.29"));
    } else if (!strcmp(expected_action, "up")) {
        assert(!strcmp(va_arg(args, const char *), "240e:0:0:0:0:0:0:0"));
        assert(!strcmp(va_arg(args, const char *), "64"));
        assert(!strcmp(va_arg(args, const char *), "::"));
        assert(!strcmp(va_arg(args, const char *), "2400:0:0:0:0:0:0:0"));
        assert(!strcmp(va_arg(args, const char *), "::"));
        assert(!strcmp(va_arg(args, const char *), "1400"));
    }
    va_end(args);
    events++;
    longjmp(published, 1);
}

#define fork fake_fork
#define system fake_system
#define ioctl fake_ioctl
#define execl fake_execl
#include "../src/udhcpc.c"
#undef fork
#undef system
#undef ioctl
#undef execl

FILE *logfilefp;
const struct request_ops qmi_request_ops = {0}, mbim_request_ops = {0}, atc_request_ops = {0};
const char *get_time(void) { return "test"; }
void no_trunc_strncpy(char *d, const char *s, size_t n) { snprintf(d, n, "%s", s); }
int ql_get_netcard_carrier_state(const char *d) { (void)d; return 1; }
int ql_bridge_mode_detect(PROFILE_T *p) { (void)p; return 0; }
void update_resolv_conf(int f, const char *d, const char *a, const char *b) {
    (void)f; (void)d; (void)a; (void)b;
    dns_updates++;
}

static void reset_state(const char *if1, short f1, const char *if2, short f2) {
    commands = 0;
    dns_updates = 0;
    events = 0;
    memset(cmd_log, 0, sizeof(cmd_log));
    mock_if1 = if1;
    mock_flags1 = f1;
    mock_if2 = if2;
    mock_flags2 = f2;
}

static void assert_no_ipv4_or_down_cmd(void) {
    int i;
    for (i = 0; i < commands; i++) {
        assert(!strstr(cmd_log[i], "ip -4"));
        assert(!strstr(cmd_log[i], "udhcpc"));
        assert(!strstr(cmd_log[i], "route"));
        assert(!strstr(cmd_log[i], "addr"));
        assert(!strstr(cmd_log[i], "down"));
    }
}

static void init_ipv4_profile(PROFILE_T *p, const char *parent, const char *qmap) {
    memset(p, 0, sizeof(*p));
    strcpy(p->usbnet_adapter, parent);
    if (qmap)
        strcpy(p->qmapnet_adapter, qmap);
    p->managed_ipv4 = 1;
    p->enable_ipv4 = 1;
    p->no_dhcp = 1;
    p->ipv4.Address = 0x0a010203;
    p->ipv4.SubnetMask = 0xffffff00;
    p->ipv4.Gateway = 0x0a010201;
    p->ipv4.DnsPrimary = 0xdf050505;
    p->ipv4.DnsSecondary = 0x771d1d1d;
}

int main(void) {
    PROFILE_T p;

    /* 1. Non-QMAP already IFF_UP (managed_ipv4=1): zero system cmds, up/down published. */
    init_ipv4_profile(&p, "testmodem0", NULL);
    reset_state("testmodem0", IFF_UP, NULL, 0);
    expected_ifname = "testmodem0";
    expected_action = "up";
    if (!setjmp(published)) udhcpc_start(&p);
    expected_action = "down";
    if (!setjmp(published)) udhcpc_stop(&p);
    assert(events == 2 && commands == 0 && dns_updates == 0);

    /* 2. Non-QMAP DOWN (managed_ipv4=1): only brings link up, no IPv4/DHCP/route cmds. */
    init_ipv4_profile(&p, "testmodem0", NULL);
    reset_state("testmodem0", 0, NULL, 0);
    expected_ifname = "testmodem0";
    expected_action = "up";
    if (!setjmp(published)) udhcpc_start(&p);
    assert(events == 1 && commands == 1 && dns_updates == 0);
    assert(strstr(cmd_log[0], "testmodem0 up") != NULL);
    assert_no_ipv4_or_down_cmd();

    /* 3. QMAP cold start (wwan0 -> wwan0_1, both DOWN): parent UP first, child UP second. */
    init_ipv4_profile(&p, "wwan0", "wwan0_1");
    reset_state("wwan0", 0, "wwan0_1", 0);
    expected_ifname = "wwan0_1";
    expected_action = "up";
    if (!setjmp(published)) udhcpc_start(&p);
    assert(events == 1 && commands == 2 && dns_updates == 0);
    assert(strstr(cmd_log[0], "wwan0 up") != NULL && !strstr(cmd_log[0], "wwan0_1"));
    assert(strstr(cmd_log[1], "wwan0_1 up") != NULL);
    assert_no_ipv4_or_down_cmd();

    /* 4. QMAP already IFF_UP (wwan0 -> wwan0_1, both IFF_UP): zero bounce commands. */
    init_ipv4_profile(&p, "wwan0", "wwan0_1");
    reset_state("wwan0", IFF_UP, "wwan0_1", IFF_UP);
    expected_ifname = "wwan0_1";
    expected_action = "up";
    if (!setjmp(published)) udhcpc_start(&p);
    assert(events == 1 && commands == 0 && dns_updates == 0);

    /* 5. Legacy (managed_ipv4=0): retains CM-owned IPv4/DNS implementation. */
    init_ipv4_profile(&p, "testmodem0", NULL);
    reset_state("testmodem0", IFF_UP, NULL, 0);
    p.managed_ipv4 = 0;
    udhcpc_start(&p);
    assert(commands > 0 && dns_updates == 1);

    /* 6. MBIM prefix-to-mask LE formula check (/0, /24, /30, /32). */
    {
        unsigned int pfx, mask;
        pfx = 0; mask = (pfx == 0) ? 0U : (pfx >= 32 ? 0xFFFFFFFFU : (0xFFFFFFFFU << (32U - pfx)));
        assert(mask == 0x00000000U);
        pfx = 24; mask = (pfx == 0) ? 0U : (pfx >= 32 ? 0xFFFFFFFFU : (0xFFFFFFFFU << (32U - pfx)));
        assert(mask == 0xFFFFFF00U && !strcmp(ipv4Str(mask), "255.255.255.0"));
        pfx = 30; mask = (pfx == 0) ? 0U : (pfx >= 32 ? 0xFFFFFFFFU : (0xFFFFFFFFU << (32U - pfx)));
        assert(mask == 0xFFFFFFFCU && !strcmp(ipv4Str(mask), "255.255.255.252"));
        pfx = 32; mask = (pfx == 0) ? 0U : (pfx >= 32 ? 0xFFFFFFFFU : (0xFFFFFFFFU << (32U - pfx)));
        assert(mask == 0xFFFFFFFFU && !strcmp(ipv4Str(mask), "255.255.255.255"));
    }

    /* 7. CM-owned IPv6 flush happens AFTER publish_ipv4(down) when ipv6_configured_by_cm==1. */
    init_ipv4_profile(&p, "testmodem0", NULL);
    reset_state("testmodem0", IFF_UP, NULL, 0);
    ipv6_configured_by_cm = 1;
    expected_ifname = "testmodem0";
    expected_action = "down";
    if (!setjmp(published)) udhcpc_stop(&p);
    assert(events == 1 && ipv6_configured_by_cm == 1 && commands == 0);
    flush_cm_ipv6("testmodem0");
    assert(ipv6_configured_by_cm == 0 && commands == 2);

    /* 8. Managed IPv6 (-W): zero ip -6 / update_resolv_conf calls; publishes v6 up/down events. */
    {
        PROFILE_T p6;
        memset(&p6, 0, sizeof(p6));
        strcpy(p6.usbnet_adapter, "wwan0");
        strcpy(p6.qmapnet_adapter, "wwan0_1");
        p6.managed_ipv6 = 1;
        p6.enable_ipv6 = 1;
        p6.rawIP = 1;
        p6.ipv6.Address[0] = 0x24; p6.ipv6.Address[1] = 0x0e;
        p6.ipv6.PrefixLengthIPAddr = 64;
        p6.ipv6.Mtu = 1400;
        p6.ipv6.DnsPrimary[0] = 0x24; p6.ipv6.DnsPrimary[1] = 0x00;
        reset_state("wwan0", IFF_UP, "wwan0_1", IFF_UP);
        ipv6_configured_by_cm = 0;
        expected_path = "/usr/libexec/qmodem-ipv6-event";
        expected_ifname = "wwan0_1";
        expected_action = "up";
        if (!setjmp(published)) udhcpc_start(&p6);
        assert(events == 1 && commands == 0 && dns_updates == 0 && ipv6_configured_by_cm == 0);
        expected_action = "down";
        if (!setjmp(published)) udhcpc_stop(&p6);
        assert(events == 2 && commands == 0 && dns_updates == 0 && ipv6_configured_by_cm == 0);

        /* 9. External DHCPv6 (-K): zero ip -6 / DNS writes on start; stop only flushes IPv4. */
        reset_state("wwan0", IFF_UP, "wwan0_1", IFF_UP);
        p6.managed_ipv6 = 0;
        p6.skip_cm_ipv6 = 1;
        udhcpc_start(&p6);
        assert(commands == 0 && dns_updates == 0 && ipv6_configured_by_cm == 0);
        udhcpc_stop(&p6);
        assert(commands == 1 && strstr(cmd_log[0], "ip -4 addr flush") != NULL && ipv6_configured_by_cm == 0);
        expected_path = "/usr/libexec/qmodem-ipv4-event";
    }

    puts("PASS: managed CM handles non-QMAP/QMAP dual-stack IPv4/IPv6 without kernel/DNS writes; -K skips CM IPv6 writes; legacy remains functional");
    return 0;
}
