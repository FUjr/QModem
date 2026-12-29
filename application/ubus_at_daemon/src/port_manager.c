#include "ubus_at_daemon.h"
#include <limits.h>
#include <poll.h>
#include <sys/stat.h>
#include <time.h>

extern at_daemon_ctx_t g_daemon_ctx;

typedef struct {
    int has_usb_id;
    char usb_iface[64];
    char usb_iface_num[8];
    char usb_vid_pid[16];
} tty_usb_identity_t;

static int is_usb_tty_base(const char *base)
{
    return base && (strncmp(base, "ttyUSB", 6) == 0 || strncmp(base, "ttyACM", 6) == 0);
}

static int read_sysfs_line(const char *path, char *buf, size_t size)
{
    FILE *f = fopen(path, "r");
    size_t len;
    if (!f)
        return -1;
    if (!fgets(buf, (int)size, f)) {
        fclose(f);
        return -1;
    }
    fclose(f);
    len = strcspn(buf, "\r\n");
    buf[len] = '\0';
    return len > 0 ? 0 : -1;
}

/* Returns 0 on success (with has_usb_id=0 for non-USB PTY/PCIe ttys), -1 on lookup failure. */
static int resolve_tty_usb_identity(const char *port_path, tty_usb_identity_t *out)
{
    const char *base;
    const char *sysfs_root;
    char dev_link[PATH_MAX];
    char cur[PATH_MAX];
    int hop;

    if (!port_path || !out)
        return -1;
    memset(out, 0, sizeof(*out));
    base = strrchr(port_path, '/');
    base = base ? (base + 1) : port_path;
    if (!is_usb_tty_base(base))
        return 0;

    sysfs_root = getenv("UBUS_AT_SYSFS_TTY_ROOT");
    if (!sysfs_root || !sysfs_root[0])
        sysfs_root = "/sys/class/tty";
    if (snprintf(dev_link, sizeof(dev_link), "%s/%s/device", sysfs_root, base) >= (int)sizeof(dev_link))
        return -1;
    if (!realpath(dev_link, cur))
        return -1;

    for (hop = 0; hop < 4; hop++) {
        char p[PATH_MAX];
        char ifnum[16] = { 0 };
        char vid[16] = { 0 };
        char pid[16] = { 0 };

        if (!out->usb_iface_num[0] &&
            snprintf(p, sizeof(p), "%s/bInterfaceNumber", cur) < (int)sizeof(p) &&
            read_sysfs_line(p, ifnum, sizeof(ifnum)) == 0) {
            const char *ifbase = strrchr(cur, '/');
            size_t ifblen, ifnlen;
            ifbase = ifbase ? (ifbase + 1) : cur;
            ifblen = strlen(ifbase);
            ifnlen = strlen(ifnum);
            if (ifblen == 0 || ifblen >= sizeof(out->usb_iface) ||
                ifnlen == 0 || ifnlen >= sizeof(out->usb_iface_num))
                return -1;
            memcpy(out->usb_iface, ifbase, ifblen + 1);
            memcpy(out->usb_iface_num, ifnum, ifnlen + 1);
        }
        if (!out->usb_vid_pid[0] &&
            snprintf(p, sizeof(p), "%s/idVendor", cur) < (int)sizeof(p) &&
            read_sysfs_line(p, vid, sizeof(vid)) == 0 &&
            snprintf(p, sizeof(p), "%s/idProduct", cur) < (int)sizeof(p) &&
            read_sysfs_line(p, pid, sizeof(pid)) == 0) {
            size_t vlen = strlen(vid), plen = strlen(pid);
            if (vlen == 0 || plen == 0 || vlen + 1 + plen >= sizeof(out->usb_vid_pid))
                return -1;
            memcpy(out->usb_vid_pid, vid, vlen);
            out->usb_vid_pid[vlen] = ':';
            memcpy(out->usb_vid_pid + vlen + 1, pid, plen + 1);
        }
        if (out->usb_vid_pid[0] && out->usb_iface_num[0])
            break;

        char *slash = strrchr(cur, '/');
        if (!slash || slash == cur)
            break;
        *slash = '\0';
    }

    if (!out->usb_vid_pid[0])
        return -1;
    out->has_usb_id = 1;
    return 0;
}

static int usb_identity_matches(const at_port_instance_t *port, const tty_usb_identity_t *cur)
{
    if (!port->has_usb_id)
        return 1;
    if (!cur || !cur->has_usb_id)
        return 0;
    return strcmp(port->usb_iface, cur->usb_iface) == 0 &&
           strcmp(port->usb_iface_num, cur->usb_iface_num) == 0 &&
           strcmp(port->usb_vid_pid, cur->usb_vid_pid) == 0;
}

static int fd_is_live_and_matches_path(int fd, const char *path,
                                       int has_stat_id, dev_t opened_rdev, ino_t opened_ino)
{
    struct pollfd pfd;
    struct stat fst, st;
    int pr;

    if (fd < 0 || !path || fcntl(fd, F_GETFL) == -1)
        return 0;
    pfd.fd = fd;
    pfd.events = POLLIN;
    pfd.revents = 0;
    pr = poll(&pfd, 1, 0);
    if (pr < 0 && errno != EINTR)
        return 0;
    if (pr > 0 && (pfd.revents & (POLLHUP | POLLERR | POLLNVAL)))
        return 0;
    if (fstat(fd, &fst) != 0 || stat(path, &st) != 0)
        return 0;
    if (fst.st_rdev != st.st_rdev || fst.st_ino != st.st_ino)
        return 0;
    if (has_stat_id && (fst.st_rdev != opened_rdev || fst.st_ino != opened_ino))
        return 0;
    return 1;
}

static time_t mono_now_sec(void) {
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts) == 0) {
        return ts.tv_sec;
    }
    return time(NULL);
}

at_port_instance_t *find_port_instance(const char *port_path) {
    pthread_mutex_lock(&g_daemon_ctx.ports_mutex);
    
    at_port_instance_t *current = g_daemon_ctx.ports;
    while (current) {
        if (strcmp(current->port_path, port_path) == 0) {
            pthread_mutex_unlock(&g_daemon_ctx.ports_mutex);
            return current;
        }
        current = current->next;
    }
    
    pthread_mutex_unlock(&g_daemon_ctx.ports_mutex);
    return NULL;
}

at_port_instance_t *create_port_instance(const char *port_path) {
    at_port_instance_t *port = calloc(1, sizeof(at_port_instance_t));
    if (!port) {
        return NULL;
    }
    
    strncpy(port->port_path, port_path, MAX_PORT_PATH_SIZE - 1);
    port->fd = -1;
    port->is_open = 0;
    port->should_stop = 0;
    port->buffer_pos = 0;
    port->queue_head = NULL;
    port->queue_tail = NULL;
    port->callbacks = NULL;
    
    // Initialize configuration fields
    port->configured_baudrate = 0;
    port->configured_databits = 0;
    port->configured_parity = 0;
    port->configured_stopbits = 0;
    
    // Initialize monitoring fields
    port->last_check_time = mono_now_sec();
    port->check_interval = DEFAULT_CHECK_INTERVAL;
    
    pthread_mutex_init(&port->event_state_mutex, NULL);
    pthread_mutex_init(&port->lifecycle_mutex, NULL);
    pthread_mutex_init(&port->state_mutex, NULL);

    // Initialize response handling
    memset(&port->current_response, 0, sizeof(at_response_t));
    port->waiting_for_response = 0;
    port->num_end_flags = 0;
    port->restart_epoch = g_daemon_ctx.daemon_epoch;
    port->line_sequence = 0;
    port->next_command_id = 0;
    port->active_command_id = 0;
    
    pthread_mutex_init(&port->queue_mutex, NULL);
    pthread_mutex_init(&port->write_mutex, NULL);
    pthread_mutex_init(&port->response_mutex, NULL);
    pthread_cond_init(&port->queue_cond, NULL);
    pthread_condattr_t cond_attr;
    pthread_condattr_init(&cond_attr);
    pthread_condattr_setclock(&cond_attr, CLOCK_MONOTONIC);
    pthread_cond_init(&port->response_cond, &cond_attr);
    pthread_condattr_destroy(&cond_attr);
    
    // Add to global ports list
    pthread_mutex_lock(&g_daemon_ctx.ports_mutex);
    port->next = g_daemon_ctx.ports;
    g_daemon_ctx.ports = port;
    pthread_mutex_unlock(&g_daemon_ctx.ports_mutex);
    
    return port;
}

void destroy_port_instance(at_port_instance_t *port) {
    if (!port) return;

    // Remove from global list first so port_monitor cannot touch freed mutexes.
    pthread_mutex_lock(&g_daemon_ctx.ports_mutex);
    if (g_daemon_ctx.ports == port) {
        g_daemon_ctx.ports = port->next;
    } else {
        at_port_instance_t *prev = g_daemon_ctx.ports;
        while (prev && prev->next != port) {
            prev = prev->next;
        }
        if (prev) {
            prev->next = port->next;
        }
    }
    port->next = NULL;
    pthread_mutex_unlock(&g_daemon_ctx.ports_mutex);

    // Signal closing before tearing down the async worker so in-flight commands abort cleanly.
    pthread_mutex_lock(&port->response_mutex);
    port->closing = 1;
    port->waiting_for_response = 0;
    pthread_cond_broadcast(&port->response_cond);
    pthread_mutex_unlock(&port->response_mutex);

    if (port->stop_worker_cb) {
        port->stop_worker_cb(port);
    }

    // Close the port
    close_at_port(port);
    
    // Clean up queue
    pthread_mutex_lock(&port->queue_mutex);
    at_queue_item_t *current = port->queue_head;
    while (current) {
        at_queue_item_t *next = current->next;
        free(current);
        current = next;
    }
    pthread_mutex_unlock(&port->queue_mutex);
    
    // Clean up callbacks
    clear_event_callbacks(port);
    
    // Destroy mutexes
    pthread_mutex_destroy(&port->queue_mutex);
    pthread_mutex_destroy(&port->write_mutex);
    pthread_mutex_destroy(&port->response_mutex);
    pthread_mutex_destroy(&port->event_state_mutex);
    pthread_mutex_destroy(&port->state_mutex);
    pthread_mutex_destroy(&port->lifecycle_mutex);
    pthread_cond_destroy(&port->queue_cond);
    pthread_cond_destroy(&port->response_cond);
    
    free(port);
}

static int stop_reader(at_port_instance_t *port)
{
    pthread_t reader_thread;
    int join_reader = 0;
    int reader_is_self = 0;

    pthread_mutex_lock(&port->state_mutex);
    if (port->reader_thread_valid) {
        port->should_stop = 1;
        reader_is_self = pthread_equal(pthread_self(), port->reader_thread);
        if (!reader_is_self) {
            reader_thread = port->reader_thread;
            port->reader_thread_valid = 0;
            memset(&port->reader_thread, 0, sizeof(port->reader_thread));
            join_reader = 1;
        }
    }
    pthread_mutex_unlock(&port->state_mutex);

    if (join_reader)
        pthread_join(reader_thread, NULL);

    return reader_is_self;
}

static void mark_port_closed(at_port_instance_t *port)
{
    pthread_mutex_lock(&port->state_mutex);
    if (port->fd >= 0)
        close(port->fd);
    port->fd = -1;
    port->is_open = 0;
    pthread_mutex_unlock(&port->state_mutex);
}

int open_at_port(at_port_instance_t *port, int baudrate, int databits, int parity, int stopbits) {
    int fd;
    int already_open;
    int cur_fd = -1;
    int has_stat_id = 0;
    int has_usb_id = 0;
    dev_t opened_rdev = 0;
    ino_t opened_ino = 0;
    tty_usb_identity_t cur_id;
    struct stat open_st;
    int have_open_st = 0;
    int id_ok;

    pthread_mutex_lock(&port->lifecycle_mutex);
    pthread_mutex_lock(&port->state_mutex);
    already_open = port->is_open && port->fd >= 0 &&
                   port->reader_thread_valid &&
                   port->configured_baudrate == baudrate &&
                   port->configured_databits == databits &&
                   port->configured_parity == parity &&
                   port->configured_stopbits == stopbits;
    cur_fd = port->fd;
    has_stat_id = port->has_stat_id;
    has_usb_id = port->has_usb_id;
    opened_rdev = port->opened_rdev;
    opened_ino = port->opened_ino;
    pthread_mutex_unlock(&port->state_mutex);

    id_ok = (resolve_tty_usb_identity(port->port_path, &cur_id) == 0);
    if (already_open &&
        fd_is_live_and_matches_path(cur_fd, port->port_path, has_stat_id, opened_rdev, opened_ino) &&
        (!has_usb_id || (id_ok && usb_identity_matches(port, &cur_id)))) {
        pthread_mutex_unlock(&port->lifecycle_mutex);
        return 0;
    }
    if (has_usb_id && (!id_ok || !usb_identity_matches(port, &cur_id))) {
        if (!port->usb_mismatch_logged) {
            fprintf(stderr, "Port %s USB identity mismatch (expected %s if%s, got %s if%s), refusing open\n",
                    port->port_path, port->usb_vid_pid, port->usb_iface_num,
                    id_ok ? cur_id.usb_vid_pid : "absent",
                    id_ok ? cur_id.usb_iface_num : "?");
            port->usb_mismatch_logged = 1;
        }
        if (stop_reader(port)) {
            pthread_mutex_unlock(&port->lifecycle_mutex);
            return -1;
        }
        mark_port_closed(port);
        pthread_mutex_unlock(&port->lifecycle_mutex);
        return -1;
    }
    if (stop_reader(port)) {
        pthread_mutex_unlock(&port->lifecycle_mutex);
        return -1;
    }
    mark_port_closed(port);

    pthread_mutex_lock(&port->response_mutex);
    port->closing = 0;
    pthread_mutex_unlock(&port->response_mutex);

    // Check if file exists before trying to open
    if (access(port->port_path, F_OK) != 0) {
        fprintf(stderr, "Port file %s does not exist\n", port->port_path);
        pthread_mutex_unlock(&port->lifecycle_mutex);
        return -1;
    }
    
    fd = open(port->port_path, O_RDWR | O_NOCTTY | O_NONBLOCK);
    if (fd < 0) {
        fprintf(stderr, "Failed to open %s: %s\n", port->port_path, strerror(errno));
        pthread_mutex_unlock(&port->lifecycle_mutex);
        return -1;
    }
    have_open_st = (fstat(fd, &open_st) == 0);
    
    // Configure terminal settings
    struct termios options;
    tcgetattr(fd, &options);
    
    // Set baud rate
    speed_t speed;
    switch (baudrate) {
        case 9600: speed = B9600; break;
        case 19200: speed = B19200; break;
        case 38400: speed = B38400; break;
        case 57600: speed = B57600; break;
        case 115200: speed = B115200; break;
        case 230400: speed = B230400; break;
        case 460800: speed = B460800; break;
        case 921600: speed = B921600; break;
        default: speed = DEFAULT_BAUDRATE; break;
    }
    cfsetispeed(&options, speed);
    cfsetospeed(&options, speed);
    
    // Configure data bits
    options.c_cflag &= ~CSIZE;
    switch (databits) {
        case 5: options.c_cflag |= CS5; break;
        case 6: options.c_cflag |= CS6; break;
        case 7: options.c_cflag |= CS7; break;
        case 8: options.c_cflag |= CS8; break;
        default: options.c_cflag |= CS8; break;
    }
    
    // Configure parity
    if (parity == 1) { // odd
        options.c_cflag |= PARENB | PARODD;
    } else if (parity == 2) { // even
        options.c_cflag |= PARENB;
        options.c_cflag &= ~PARODD;
    } else { // none
        options.c_cflag &= ~PARENB;
    }
    
    // Configure stop bits
    if (stopbits == 2) {
        options.c_cflag |= CSTOPB;
    } else {
        options.c_cflag &= ~CSTOPB;
    }
    
    // Other settings
    options.c_cflag |= CLOCAL | CREAD;
    options.c_lflag &= ~(ICANON | ECHO | ECHOE | ISIG);
    options.c_iflag &= ~(IXON | IXOFF | IXANY | ICRNL);
    options.c_oflag &= ~OPOST;
    
    options.c_cc[VMIN] = 0;
    options.c_cc[VTIME] = 1;
    
    tcsetattr(fd, TCSANOW, &options);
    at_port_advance_restart_epoch(port);
    port->buffer_pos = 0;

    pthread_mutex_lock(&port->state_mutex);
    port->termios_config = options;
    port->configured_baudrate = baudrate;
    port->configured_databits = databits;
    port->configured_parity = parity;
    port->configured_stopbits = stopbits;
    port->fd = fd;
    port->is_open = 1;
    port->should_stop = 0;
    if (id_ok && cur_id.has_usb_id) {
        port->has_usb_id = 1;
        snprintf(port->usb_iface, sizeof(port->usb_iface), "%s", cur_id.usb_iface);
        snprintf(port->usb_iface_num, sizeof(port->usb_iface_num), "%s", cur_id.usb_iface_num);
        snprintf(port->usb_vid_pid, sizeof(port->usb_vid_pid), "%s", cur_id.usb_vid_pid);
    } else {
        port->has_usb_id = 0;
        port->usb_iface[0] = '\0';
        port->usb_iface_num[0] = '\0';
        port->usb_vid_pid[0] = '\0';
    }
    port->usb_mismatch_logged = 0;
    if (have_open_st) {
        port->has_stat_id = 1;
        port->opened_rdev = open_st.st_rdev;
        port->opened_ino = open_st.st_ino;
    } else {
        port->has_stat_id = 0;
    }

    // Start reader thread
    if (pthread_create(&port->reader_thread, NULL, reader_thread_func, port) != 0) {
        fprintf(stderr, "Failed to create reader thread for %s\n", port->port_path);
        close(fd);
        port->fd = -1;
        port->is_open = 0;
        port->should_stop = 1;
        pthread_mutex_unlock(&port->state_mutex);
        pthread_mutex_unlock(&port->lifecycle_mutex);
        return -1;
    }
    port->reader_thread_valid = 1;
    pthread_mutex_unlock(&port->state_mutex);
    pthread_mutex_unlock(&port->lifecycle_mutex);
    
    return 0;
}

void close_at_port(at_port_instance_t *port) {
    if (!port) return;
    pthread_mutex_lock(&port->response_mutex);
    port->closing = 1;
    port->waiting_for_response = 0;
    pthread_cond_broadcast(&port->response_cond);
    pthread_mutex_unlock(&port->response_mutex);

    pthread_mutex_lock(&port->lifecycle_mutex);
    stop_reader(port);
    mark_port_closed(port);
    pthread_mutex_unlock(&port->lifecycle_mutex);
}

// Port monitoring functions
void check_and_reconnect_port(at_port_instance_t *port) {
    time_t current_time = mono_now_sec();
    
    // Check if it's time to check this port
    if (current_time - port->last_check_time < port->check_interval) {
        return;
    }
    
    port->last_check_time = current_time;
    
    int is_open;
    int fd;
    int bad_fd = 0;
    int has_stat_id;
    int has_usb_id;
    dev_t opened_rdev;
    ino_t opened_ino;
    int baudrate;
    int databits;
    int parity;
    int stopbits;
    tty_usb_identity_t cur_id;
    int id_ok;

    pthread_mutex_lock(&port->state_mutex);
    is_open = port->is_open;
    fd = port->fd;
    has_stat_id = port->has_stat_id;
    has_usb_id = port->has_usb_id;
    opened_rdev = port->opened_rdev;
    opened_ino = port->opened_ino;
    baudrate = (port->configured_baudrate > 0) ? port->configured_baudrate : 115200;
    databits = (port->configured_databits > 0) ? port->configured_databits : DEFAULT_DATABITS;
    parity = port->configured_parity;
    stopbits = (port->configured_stopbits > 0) ? port->configured_stopbits : DEFAULT_STOPBITS;
    pthread_mutex_unlock(&port->state_mutex);

    id_ok = (resolve_tty_usb_identity(port->port_path, &cur_id) == 0);
    if (is_open && fd >= 0) {
        bad_fd = !fd_is_live_and_matches_path(fd, port->port_path, has_stat_id, opened_rdev, opened_ino);
    }

    if (!is_open) {
        // Port is marked as closed, check if file exists and try to reopen
        if (access(port->port_path, F_OK) == 0) {
            if (has_usb_id && (!id_ok || !usb_identity_matches(port, &cur_id))) {
                if (!port->usb_mismatch_logged) {
                    fprintf(stderr, "Port %s USB identity changed, skipping auto-reopen\n", port->port_path);
                    port->usb_mismatch_logged = 1;
                }
                return;
            }
            fprintf(stdout, "Port %s exists but is closed, attempting to reopen...\n", port->port_path);
            
            if (open_at_port(port, baudrate, databits, parity, stopbits) == 0) {
                fprintf(stdout, "Successfully reopened port %s\n", port->port_path);
            } else {
                fprintf(stderr, "Failed to reopen port %s\n", port->port_path);
            }
        }
    } else {
        // Port is marked as open, verify it's still accessible and matches device identity
        if (access(port->port_path, F_OK) != 0) {
            fprintf(stderr, "Port %s no longer exists, marking as closed\n", port->port_path);
            close_at_port(port);
        } else if (has_usb_id && (!id_ok || !usb_identity_matches(port, &cur_id))) {
            if (!port->usb_mismatch_logged) {
                fprintf(stderr, "Port %s USB identity mismatch while open, closing stale port\n", port->port_path);
                port->usb_mismatch_logged = 1;
            }
            close_at_port(port);
        } else if (bad_fd) {
            fprintf(stderr, "Port %s file descriptor is invalid or stale, reopening...\n", port->port_path);
            close_at_port(port);

            if (open_at_port(port, baudrate, databits, parity, stopbits) == 0) {
                fprintf(stdout, "Successfully reopened port %s after fd failure\n", port->port_path);
            } else {
                fprintf(stderr, "Failed to reopen port %s after fd failure\n", port->port_path);
            }
        }
    }
}

void *port_monitor_thread_func(void *arg) {
    (void)arg;
    while (!g_daemon_ctx.monitor_should_stop) {
        pthread_mutex_lock(&g_daemon_ctx.ports_mutex);
        
        at_port_instance_t *current = g_daemon_ctx.ports;
        while (current) {
            check_and_reconnect_port(current);
            current = current->next;
        }
        
        pthread_mutex_unlock(&g_daemon_ctx.ports_mutex);
        
        // Sleep for monitoring interval
        sleep(PORT_MONITOR_INTERVAL);
    }
    
    return NULL;
}

void start_port_monitor(void) {
    g_daemon_ctx.monitor_should_stop = 0;
    if (pthread_create(&g_daemon_ctx.monitor_thread, NULL, port_monitor_thread_func, NULL) != 0) {
        fprintf(stderr, "Failed to create port monitor thread\n");
    } else {
        fprintf(stdout, "Port monitor thread started\n");
    }
}

void stop_port_monitor(void) {
    g_daemon_ctx.monitor_should_stop = 1;
    if (g_daemon_ctx.monitor_thread) {
        pthread_join(g_daemon_ctx.monitor_thread, NULL);
        g_daemon_ctx.monitor_thread = 0;
        fprintf(stdout, "Port monitor thread stopped\n");
    }
}
