#include "ubus_at_daemon.h"

#include <assert.h>
#include <limits.h>
#include <pty.h>
#include <sys/stat.h>

at_daemon_ctx_t g_daemon_ctx;

void *reader_thread_func(void *arg)
{
    at_port_instance_t *port = arg;
    for (;;) {
        int should_stop;
        pthread_mutex_lock(&port->state_mutex);
        should_stop = port->should_stop;
        pthread_mutex_unlock(&port->state_mutex);
        if (should_stop)
            return NULL;
        usleep(1000);
    }
}

void clear_event_callbacks(at_port_instance_t *port)
{
    (void)port;
}

static void join_path(char *out, size_t out_size, const char *dir, const char *leaf)
{
    int n = snprintf(out, out_size, "%s/%s", dir, leaf);
    assert(n > 0 && (size_t)n < out_size);
}

static void write_file(const char *path, const char *content)
{
    FILE *f = fopen(path, "w");
    assert(f != NULL);
    assert(fputs(content, f) >= 0);
    assert(fclose(f) == 0);
}

static void make_dir(const char *path)
{
    assert(mkdir(path, 0755) == 0);
}

int main(void)
{
    char tmpl[] = "/tmp/ubus-at-id-XXXXXX";
    char *root = mkdtemp(tmpl);
    char sys_tty[128];
    char dev_root[128];
    char usb_dev[128];
    char usb_if[192];
    char other_if[192];
    char tty_dir[192];
    char tty_dev_link[256];
    char tty_node[192];
    char p[320];
    int master = -1, slave = -1;
    char slave_name[64] = { 0 };
    at_port_instance_t *port;

    assert(root != NULL);
    join_path(sys_tty, sizeof(sys_tty), root, "sys_tty");
    join_path(dev_root, sizeof(dev_root), root, "dev");
    join_path(usb_dev, sizeof(usb_dev), root, "2-1");
    join_path(usb_if, sizeof(usb_if), usb_dev, "2-1:1.2");
    join_path(other_if, sizeof(other_if), usb_dev, "2-1:1.1");
    join_path(tty_dir, sizeof(tty_dir), sys_tty, "ttyUSB2");
    join_path(tty_dev_link, sizeof(tty_dev_link), tty_dir, "device");
    join_path(tty_node, sizeof(tty_node), dev_root, "ttyUSB2");

    make_dir(sys_tty);
    make_dir(dev_root);
    make_dir(usb_dev);
    make_dir(usb_if);
    make_dir(other_if);
    make_dir(tty_dir);

    join_path(p, sizeof(p), usb_dev, "idVendor"); write_file(p, "2c7c\n");
    join_path(p, sizeof(p), usb_dev, "idProduct"); write_file(p, "0801\n");
    join_path(p, sizeof(p), usb_if, "bInterfaceNumber"); write_file(p, "02\n");
    join_path(p, sizeof(p), other_if, "bInterfaceNumber"); write_file(p, "01\n");
    join_path(p, sizeof(p), usb_if, "ttyUSB2"); make_dir(p);
    assert(symlink(p, tty_dev_link) == 0);

    assert(openpty(&master, &slave, slave_name, NULL, NULL) == 0);
    assert(symlink(slave_name, tty_node) == 0);

    assert(setenv("UBUS_AT_SYSFS_TTY_ROOT", sys_tty, 1) == 0);
    pthread_mutex_init(&g_daemon_ctx.ports_mutex, NULL);

    /* Case 1: option ttyUSB* (2 hops to idVendor/idProduct) opens and records identity */
    port = create_port_instance(tty_node);
    assert(port != NULL);
    assert(open_at_port(port, 115200, 8, 0, 1) == 0);
    assert(port->has_usb_id == 1);
    assert(strcmp(port->usb_vid_pid, "2c7c:0801") == 0);
    assert(strcmp(port->usb_iface_num, "02") == 0);
    assert(strcmp(port->usb_iface, "2-1:1.2") == 0);
    assert(port->has_stat_id == 1);

    /* Case 2: Interface shifted (2-1:1.2 -> 2-1:1.1, simulating voice PCM hijacking AT path) */
    assert(unlink(tty_dev_link) == 0);
    assert(symlink(other_if, tty_dev_link) == 0);
    assert(open_at_port(port, 115200, 8, 0, 1) != 0);
    assert(port->is_open == 0);

    port->last_check_time = 0;
    check_and_reconnect_port(port);
    assert(port->is_open == 0);

    /* Case 3: sysfs link disappears -> fail closed */
    assert(unlink(tty_dev_link) == 0);
    assert(open_at_port(port, 115200, 8, 0, 1) != 0);
    assert(port->is_open == 0);

    destroy_port_instance(port);

    /* Case 4: cdc_acm ttyACM* (device link directly at interface dir, 1 hop to USB dev) */
    join_path(tty_dir, sizeof(tty_dir), sys_tty, "ttyACM0");
    join_path(tty_dev_link, sizeof(tty_dev_link), tty_dir, "device");
    join_path(tty_node, sizeof(tty_node), dev_root, "ttyACM0");
    make_dir(tty_dir);
    assert(symlink(usb_if, tty_dev_link) == 0);
    assert(symlink(slave_name, tty_node) == 0);

    port = create_port_instance(tty_node);
    assert(port != NULL);
    assert(open_at_port(port, 115200, 8, 0, 1) == 0);
    assert(port->has_usb_id == 1);
    assert(strcmp(port->usb_iface_num, "02") == 0);
    assert(strcmp(port->usb_vid_pid, "2c7c:0801") == 0);
    destroy_port_instance(port);

    /* Case 5: plain PTY (non-USB) unaffected */
    port = create_port_instance(slave_name);
    assert(port != NULL);
    assert(open_at_port(port, 115200, 8, 0, 1) == 0);
    assert(port->has_usb_id == 0);
    destroy_port_instance(port);

    pthread_mutex_destroy(&g_daemon_ctx.ports_mutex);
    close(master);
    close(slave);

    /* Cleanup temp directory */
    assert(unlink(tty_node) == 0);
    assert(unlink(tty_dev_link) == 0);
    assert(rmdir(tty_dir) == 0);
    join_path(tty_node, sizeof(tty_node), dev_root, "ttyUSB2");
    join_path(tty_dir, sizeof(tty_dir), sys_tty, "ttyUSB2");
    assert(unlink(tty_node) == 0);
    assert(rmdir(tty_dir) == 0);
    join_path(p, sizeof(p), usb_if, "ttyUSB2"); assert(rmdir(p) == 0);
    join_path(p, sizeof(p), usb_if, "bInterfaceNumber"); assert(unlink(p) == 0);
    join_path(p, sizeof(p), other_if, "bInterfaceNumber"); assert(unlink(p) == 0);
    assert(rmdir(usb_if) == 0);
    assert(rmdir(other_if) == 0);
    join_path(p, sizeof(p), usb_dev, "idVendor"); assert(unlink(p) == 0);
    join_path(p, sizeof(p), usb_dev, "idProduct"); assert(unlink(p) == 0);
    assert(rmdir(usb_dev) == 0);
    assert(rmdir(dev_root) == 0);
    assert(rmdir(sys_tty) == 0);
    assert(rmdir(root) == 0);
    printf("PASS: test_usb_identity_guard\n");
    return 0;
}
