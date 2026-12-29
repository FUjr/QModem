#include "ubus_at_daemon.h"
#include <fcntl.h>

#define ARRAY_SIZE(x) (sizeof(x) / sizeof((x)[0]))
#define SENDAT_MAX_PENDING 32

typedef struct sendat_job {
    struct ubus_request_data req;
    char port_path[MAX_PORT_PATH_SIZE];
    char *command;
    char *end_flag;
    char owner[64];
    int timeout;
    int is_raw;
    int sendonly;
    int result;
    int lease_denied;
    char expected_end_flags[8][64];
    int num_end_flags;
    char *response_buf;
    size_t response_len;
    char end_flag_matched[64];
    uint32_t response_time_ms;
    struct sendat_job *next;
} sendat_job_t;

typedef struct {
    at_port_instance_t *port;
    pthread_t thread;
    int thread_valid;
    pthread_mutex_t mutex;
    pthread_cond_t cond;
    sendat_job_t *head;
    sendat_job_t *tail;
    int pending_count;
    int stop;
} sendat_worker_t;

static pthread_mutex_t g_done_mutex = PTHREAD_MUTEX_INITIALIZER;
static sendat_job_t *g_done_head = NULL;
static sendat_job_t *g_done_tail = NULL;
static int g_done_pipe[2] = { -1, -1 };
static struct uloop_fd g_done_fd;
static int g_done_registered = 0;

static void sendat_job_free(sendat_job_t *job) {
    if (!job) return;
    free(job->command);
    free(job->end_flag);
    free(job->response_buf);
    free(job);
}

static void sendat_enqueue_done(sendat_job_t *job) {
    uint8_t wake = 1;
    pthread_mutex_lock(&g_done_mutex);
    job->next = NULL;
    if (g_done_tail)
        g_done_tail->next = job;
    else
        g_done_head = job;
    g_done_tail = job;
    pthread_mutex_unlock(&g_done_mutex);
    if (g_done_pipe[1] >= 0) {
        ssize_t wr = write(g_done_pipe[1], &wake, 1);
        (void)wr;
    }
}

static void sendat_reply_job(struct ubus_context *ctx, sendat_job_t *job) {
    struct blob_buf b = {};
    blob_buf_init(&b, 0);

    if (job->lease_denied) {
        blobmsg_add_string(&b, "status", "settings_pending");
        blobmsg_add_string(&b, "message", "AT port is leased for modem initialization");
    } else {
        blobmsg_add_string(&b, "port", job->port_path);
        blobmsg_add_string(&b, "command", job->command ? job->command : "");
        blobmsg_add_u32(&b, "is_raw", job->is_raw);
        blobmsg_add_u32(&b, "sendonly", job->sendonly);

        if (job->sendonly) {
            if (job->result == 0) {
                blobmsg_add_string(&b, "status", "success");
                blobmsg_add_string(&b, "message", "Command sent successfully");
            } else {
                blobmsg_add_string(&b, "status", "error");
                blobmsg_add_string(&b, "message", "Failed to send AT command");
            }
        } else {
            blobmsg_add_u32(&b, "timeout", job->timeout);
            blobmsg_add_string(&b, "end_flag", job->end_flag ? job->end_flag : "default");

            void *end_flags_array = blobmsg_open_array(&b, "end_flags_used");
            for (int i = 0; i < job->num_end_flags; i++)
                blobmsg_add_string(&b, NULL, job->expected_end_flags[i]);
            blobmsg_close_array(&b, end_flags_array);

            if (job->result == 0) {
                blobmsg_add_string(&b, "status", "success");
                blobmsg_add_string(&b, "response", job->response_buf ? job->response_buf : "");
                blobmsg_add_u32(&b, "response_length", (uint32_t)job->response_len);
                blobmsg_add_string(&b, "end_flag_matched", job->end_flag_matched);
                blobmsg_add_u32(&b, "response_time_ms", job->response_time_ms);
            } else if (job->result == -1) {
                blobmsg_add_string(&b, "status", "timeout");
                blobmsg_add_string(&b, "message", "AT command timed out");
                blobmsg_add_u32(&b, "response_time_ms", job->response_time_ms);
                if (job->response_buf && job->response_buf[0])
                    blobmsg_add_string(&b, "partial_response", job->response_buf);
            } else {
                blobmsg_add_string(&b, "status", "error");
                blobmsg_add_string(&b, "message", "Failed to send AT command");
                blobmsg_add_u32(&b, "response_time_ms", job->response_time_ms);
            }
        }
    }

    if (ctx) {
        ubus_send_reply(ctx, &job->req, b.head);
        ubus_complete_deferred_request(ctx, &job->req, UBUS_STATUS_OK);
    }
    blob_buf_free(&b);
    sendat_job_free(job);
}

static void sendat_drain_done(struct ubus_context *ctx) {
    sendat_job_t *batch;
    pthread_mutex_lock(&g_done_mutex);
    batch = g_done_head;
    g_done_head = NULL;
    g_done_tail = NULL;
    pthread_mutex_unlock(&g_done_mutex);

    while (batch) {
        sendat_job_t *next = batch->next;
        batch->next = NULL;
        sendat_reply_job(ctx, batch);
        batch = next;
    }
}

static void sendat_done_fd_cb(struct uloop_fd *u, unsigned int events) {
    char drain[64];
    (void)events;
    while (read(u->fd, drain, sizeof(drain)) > 0) {}
    sendat_drain_done(g_daemon_ctx.ctx);
}

static void *sendat_worker_thread(void *arg) {
    sendat_worker_t *w = arg;
    for (;;) {
        sendat_job_t *job = NULL;
        pthread_mutex_lock(&w->mutex);
        while (!w->head && !w->stop)
            pthread_cond_wait(&w->cond, &w->mutex);
        if (w->head) {
            job = w->head;
            w->head = job->next;
            if (!w->head)
                w->tail = NULL;
            w->pending_count--;
            job->next = NULL;
        } else if (w->stop) {
            pthread_mutex_unlock(&w->mutex);
            break;
        }
        pthread_mutex_unlock(&w->mutex);

        /* Re-check lease right before touching the AT port. */
        if (at_lease_authorize(job->port_path, job->owner[0] ? job->owner : NULL) != 0) {
            job->lease_denied = 1;
            sendat_enqueue_done(job);
            continue;
        }

        if (job->sendonly) {
            job->result = send_at_command_only(w->port, job->command, job->is_raw);
        } else {
            at_response_t *resp = calloc(1, sizeof(*resp));
            if (!resp) {
                job->result = -2;
            } else {
                job->result = send_at_command_with_response(w->port, job->command,
                    job->timeout, job->end_flag, job->is_raw, resp);
                pthread_mutex_lock(&w->port->response_mutex);
                job->num_end_flags = w->port->num_end_flags;
                if (job->num_end_flags > 8) job->num_end_flags = 8;
                for (int i = 0; i < job->num_end_flags; i++)
                    strncpy(job->expected_end_flags[i], w->port->expected_end_flags[i], 63);
                pthread_mutex_unlock(&w->port->response_mutex);
                job->response_len = resp->response_len;
                if (job->response_len >= sizeof(resp->response))
                    job->response_len = sizeof(resp->response) - 1;
                job->response_buf = malloc(job->response_len + 1);
                if (job->response_buf) {
                    memcpy(job->response_buf, resp->response, job->response_len);
                    job->response_buf[job->response_len] = '\0';
                } else {
                    job->response_len = 0;
                    job->result = -2;
                }
                strncpy(job->end_flag_matched, resp->end_flag_matched, 63);
                job->response_time_ms = resp->response_time_ms;
                free(resp);
            }
        }
        sendat_enqueue_done(job);
    }
    return NULL;
}

static void sendat_worker_stop(at_port_instance_t *port) {
    sendat_worker_t *w;
    sendat_job_t *leftover = NULL;
    if (!port) return;

    pthread_mutex_lock(&port->lifecycle_mutex);
    w = port->worker_ctx;
    port->worker_ctx = NULL;
    port->stop_worker_cb = NULL;
    pthread_mutex_unlock(&port->lifecycle_mutex);
    if (!w) return;

    pthread_mutex_lock(&w->mutex);
    w->stop = 1;
    leftover = w->head;
    w->head = NULL;
    w->tail = NULL;
    w->pending_count = 0;
    pthread_cond_broadcast(&w->cond);
    pthread_mutex_unlock(&w->mutex);

    if (w->thread_valid)
        pthread_join(w->thread, NULL);

    while (leftover) {
        sendat_job_t *next = leftover->next;
        leftover->next = NULL;
        leftover->result = -2;
        sendat_enqueue_done(leftover);
        leftover = next;
    }

    pthread_cond_destroy(&w->cond);
    pthread_mutex_destroy(&w->mutex);
    free(w);
}

static sendat_worker_t *sendat_worker_ensure(at_port_instance_t *port) {
    sendat_worker_t *w;
    pthread_mutex_lock(&port->lifecycle_mutex);
    w = port->worker_ctx;
    if (!w) {
        w = calloc(1, sizeof(*w));
        if (!w) {
            pthread_mutex_unlock(&port->lifecycle_mutex);
            return NULL;
        }
        w->port = port;
        pthread_mutex_init(&w->mutex, NULL);
        pthread_mutex_lock(&port->response_mutex);
        port->closing = 0;
        pthread_mutex_unlock(&port->response_mutex);
        pthread_cond_init(&w->cond, NULL);
        if (pthread_create(&w->thread, NULL, sendat_worker_thread, w) != 0) {
            pthread_cond_destroy(&w->cond);
            pthread_mutex_destroy(&w->mutex);
            free(w);
            pthread_mutex_unlock(&port->lifecycle_mutex);
            return NULL;
        }
        w->thread_valid = 1;
        port->worker_ctx = w;
        port->stop_worker_cb = sendat_worker_stop;
    }
    pthread_mutex_unlock(&port->lifecycle_mutex);
    return w;
}

static void sendat_workers_stop_all(void) {
    for (;;) {
        at_port_instance_t *target = NULL;
        pthread_mutex_lock(&g_daemon_ctx.ports_mutex);
        for (at_port_instance_t *p = g_daemon_ctx.ports; p; p = p->next) {
            if (p->worker_ctx) {
                target = p;
                break;
            }
        }
        pthread_mutex_unlock(&g_daemon_ctx.ports_mutex);
        if (!target)
            break;
        pthread_mutex_lock(&target->response_mutex);
        target->closing = 1;
        target->waiting_for_response = 0;
        pthread_cond_broadcast(&target->response_cond);
        pthread_mutex_unlock(&target->response_mutex);
        sendat_worker_stop(target);
    }
}

at_daemon_ctx_t g_daemon_ctx;

// Policy for open method
enum {
    OPEN_AT_PORT,
    OPEN_BAUDRATE,
    OPEN_DATABITS,
    OPEN_PARITY,
    OPEN_STOPBITS,
    OPEN_TIMEOUT,
    __OPEN_MAX
};

static const struct blobmsg_policy open_policy[] = {
    [OPEN_AT_PORT] = { .name = JSON_AT_PORT, .type = BLOBMSG_TYPE_STRING },
    [OPEN_BAUDRATE] = { .name = JSON_BAUDRATE, .type = BLOBMSG_TYPE_INT32 },
    [OPEN_DATABITS] = { .name = JSON_DATABITS, .type = BLOBMSG_TYPE_INT32 },
    [OPEN_PARITY] = { .name = JSON_PARITY, .type = BLOBMSG_TYPE_INT32 },
    [OPEN_STOPBITS] = { .name = JSON_STOPBITS, .type = BLOBMSG_TYPE_INT32 },
    [OPEN_TIMEOUT] = { .name = JSON_TIMEOUT, .type = BLOBMSG_TYPE_INT32 },
};

// Policy for sendat method
enum {
    SENDAT_AT_PORT,
    SENDAT_TIMEOUT,
    SENDAT_END_FLAG,
    SENDAT_AT_CMD,
    SENDAT_RAW_AT_CONTENT,
    SENDAT_SENDONLY,
    SENDAT_OWNER,
    __SENDAT_MAX
};

static const struct blobmsg_policy sendat_policy[] = {
    [SENDAT_AT_PORT] = { .name = JSON_AT_PORT, .type = BLOBMSG_TYPE_STRING },
    [SENDAT_TIMEOUT] = { .name = JSON_TIMEOUT, .type = BLOBMSG_TYPE_INT32 },
    [SENDAT_END_FLAG] = { .name = "end_flag", .type = BLOBMSG_TYPE_STRING },
    [SENDAT_AT_CMD] = { .name = "at_cmd", .type = BLOBMSG_TYPE_STRING },
    [SENDAT_RAW_AT_CONTENT] = { .name = "raw_at_content", .type = BLOBMSG_TYPE_STRING },
    [SENDAT_SENDONLY] = { .name = "sendonly", .type = BLOBMSG_TYPE_BOOL },
    [SENDAT_OWNER] = { .name = "owner", .type = BLOBMSG_TYPE_STRING },
};

enum {
    CONTROL_AT_PORT,
    CONTROL_OWNER,
    CONTROL_TOKEN,
    CONTROL_TTL,
    CONTROL_URC_ID,
    CONTROL_PREFIX,
    __CONTROL_MAX
};

static const struct blobmsg_policy control_policy[] = {
    [CONTROL_AT_PORT] = { .name = JSON_AT_PORT, .type = BLOBMSG_TYPE_STRING },
    [CONTROL_OWNER] = { .name = "owner", .type = BLOBMSG_TYPE_STRING },
    [CONTROL_TOKEN] = { .name = "token", .type = BLOBMSG_TYPE_STRING },
    [CONTROL_TTL] = { .name = "ttl", .type = BLOBMSG_TYPE_INT32 },
    [CONTROL_URC_ID] = { .name = "urc_id", .type = BLOBMSG_TYPE_STRING },
    [CONTROL_PREFIX] = { .name = "prefix", .type = BLOBMSG_TYPE_STRING },
};

// Policy for close method
enum {
    CLOSE_AT_PORT,
    __CLOSE_MAX
};

static const struct blobmsg_policy close_policy[] = {
    [CLOSE_AT_PORT] = { .name = JSON_AT_PORT, .type = BLOBMSG_TYPE_STRING },
};

// Ubus method: open
static int ubus_open_method(struct ubus_context *ctx, struct ubus_object *obj,
                           struct ubus_request_data *req, const char *method,
                           struct blob_attr *msg) {
    struct blob_attr *tb[__OPEN_MAX];
    const char *at_port;
    int baudrate = 115200;  // Default values from const.h
    int databits = DEFAULT_DATABITS;
    int parity = DEFAULT_PARITY;
    int stopbits = DEFAULT_STOPBITS;
    int timeout = DEFAULT_TIMEOUT;
    
    blobmsg_parse(open_policy, __OPEN_MAX, tb, blob_data(msg), blob_len(msg));
    
    if (!tb[OPEN_AT_PORT]) {
        return UBUS_STATUS_INVALID_ARGUMENT;
    }
    
    at_port = blobmsg_get_string(tb[OPEN_AT_PORT]);
    
    if (tb[OPEN_BAUDRATE])
        baudrate = blobmsg_get_u32(tb[OPEN_BAUDRATE]);
    if (tb[OPEN_DATABITS])
        databits = blobmsg_get_u32(tb[OPEN_DATABITS]);
    if (tb[OPEN_PARITY])
        parity = blobmsg_get_u32(tb[OPEN_PARITY]);
    if (tb[OPEN_STOPBITS])
        stopbits = blobmsg_get_u32(tb[OPEN_STOPBITS]);
    if (tb[OPEN_TIMEOUT])
        timeout = blobmsg_get_u32(tb[OPEN_TIMEOUT]);
    
    // Find existing port instance
    at_port_instance_t *port = find_port_instance(at_port);
    int is_new_port = (port == NULL);
    
    if (!port) {
        // Check if port file exists before creating instance
        if (access(at_port, F_OK) != 0) {
            struct blob_buf b = {};
            blob_buf_init(&b, 0);
            blobmsg_add_string(&b, "status", "error");
            blobmsg_add_string(&b, "message", "Port file does not exist");
            ubus_send_reply(ctx, req, b.head);
            blob_buf_free(&b);
            return UBUS_STATUS_OK;
        }
        
        port = create_port_instance(at_port);
        if (!port) {
            return UBUS_STATUS_NO_DATA;
        }
    }
    
    // Open the port
    int result = open_at_port(port, baudrate, databits, parity, stopbits);
    
    struct blob_buf b = {};
    blob_buf_init(&b, 0);
    
    if (result == 0) {
        blobmsg_add_string(&b, "status", "success");
        blobmsg_add_string(&b, "port", at_port);
        blobmsg_add_u32(&b, "baudrate", baudrate);
        blobmsg_add_u32(&b, "databits", databits);
        blobmsg_add_u32(&b, "parity", parity);
        blobmsg_add_u32(&b, "stopbits", stopbits);
        ubus_send_reply(ctx, req, b.head);
    } else {
        blobmsg_add_string(&b, "status", "error");
        blobmsg_add_string(&b, "message", "Failed to open port");
        ubus_send_reply(ctx, req, b.head);
        
        // If this was a new port instance and opening failed, remove it from the list
        if (is_new_port) {
            destroy_port_instance(port);
        }
    }
    
    blob_buf_free(&b);
    return UBUS_STATUS_OK;
}

static int ubus_sendat_method(struct ubus_context *ctx, struct ubus_object *obj,
                             struct ubus_request_data *req, const char *method,
                             struct blob_attr *msg) {
    struct blob_attr *tb[__SENDAT_MAX];
    const char *at_port, *at_cmd = NULL, *raw_at_content = NULL, *end_flag = NULL;
    const char *owner = NULL;
    int timeout = DEFAULT_TIMEOUT;
    int is_raw = 0;
    int sendonly = 0;
    
    blobmsg_parse(sendat_policy, __SENDAT_MAX, tb, blob_data(msg), blob_len(msg));
    
    if (!tb[SENDAT_AT_PORT]) {
        return UBUS_STATUS_INVALID_ARGUMENT;
    }
    
    at_port = blobmsg_get_string(tb[SENDAT_AT_PORT]);
    
    if (tb[SENDAT_TIMEOUT]) {
        int32_t req_timeout = (int32_t)blobmsg_get_u32(tb[SENDAT_TIMEOUT]);
        if (req_timeout < MIN_AT_TIMEOUT)
            timeout = MIN_AT_TIMEOUT;
        else if (req_timeout > MAX_AT_TIMEOUT)
            timeout = MAX_AT_TIMEOUT;
        else
            timeout = req_timeout;
    }
    if (tb[SENDAT_END_FLAG])
        end_flag = blobmsg_get_string(tb[SENDAT_END_FLAG]);
    if (tb[SENDAT_SENDONLY])
        sendonly = blobmsg_get_bool(tb[SENDAT_SENDONLY]);
    if (tb[SENDAT_OWNER])
        owner = blobmsg_get_string(tb[SENDAT_OWNER]);
    
    if (tb[SENDAT_AT_CMD]) {
        at_cmd = blobmsg_get_string(tb[SENDAT_AT_CMD]);
        is_raw = 0;
    } else if (tb[SENDAT_RAW_AT_CONTENT]) {
        raw_at_content = blobmsg_get_string(tb[SENDAT_RAW_AT_CONTENT]);
        is_raw = 1;
    } else {
        return UBUS_STATUS_INVALID_ARGUMENT;
    }
    
    // Find or create port instance
    at_port_instance_t *port = find_port_instance(at_port);
    if (!port) {
        port = create_port_instance(at_port);
        if (!port) {
            return UBUS_STATUS_NO_DATA;
        }
    }
    
    const char *cmd = is_raw ? raw_at_content : at_cmd;

    if (at_lease_authorize(at_port, owner) != 0) {
        struct blob_buf busy = {};
        blob_buf_init(&busy, 0);
        blobmsg_add_string(&busy, "status", "settings_pending");
        blobmsg_add_string(&busy, "message", "AT port is leased for modem initialization");
        ubus_send_reply(ctx, req, busy.head);
        blob_buf_free(&busy);
        return UBUS_STATUS_OK;
    }

    sendat_worker_t *w = sendat_worker_ensure(port);
    if (!w) {
        return UBUS_STATUS_NO_DATA;
    }

    sendat_job_t *job = calloc(1, sizeof(*job));
    if (!job)
        return UBUS_STATUS_NO_DATA;
    strncpy(job->port_path, at_port, MAX_PORT_PATH_SIZE - 1);
    job->command = strdup(cmd ? cmd : "");
    job->end_flag = end_flag ? strdup(end_flag) : NULL;
    if (owner)
        strncpy(job->owner, owner, sizeof(job->owner) - 1);
    job->timeout = timeout;
    job->is_raw = is_raw;
    job->sendonly = sendonly;
    if (!job->command || (end_flag && !job->end_flag)) {
        sendat_job_free(job);
        return UBUS_STATUS_NO_DATA;
    }

    pthread_mutex_lock(&w->mutex);
    if (w->stop || w->pending_count >= SENDAT_MAX_PENDING) {
        pthread_mutex_unlock(&w->mutex);
        sendat_job_free(job);
        struct blob_buf busy = {};
        blob_buf_init(&busy, 0);
        blobmsg_add_string(&busy, "status", "busy");
        blobmsg_add_string(&busy, "message", "AT port command queue is full");
        ubus_send_reply(ctx, req, busy.head);
        blob_buf_free(&busy);
        return UBUS_STATUS_OK;
    }
    ubus_defer_request(ctx, req, &job->req);
    job->next = NULL;
    if (w->tail)
        w->tail->next = job;
    else
        w->head = job;
    w->tail = job;
    w->pending_count++;
    pthread_cond_signal(&w->cond);
    pthread_mutex_unlock(&w->mutex);
    return UBUS_STATUS_OK;
}

static int reply_control_result(struct ubus_context *ctx,
                                struct ubus_request_data *req, int result,
                                const char *success, uint64_t expires_ms,
                                const char *token)
{
    struct blob_buf b = {};
    blob_buf_init(&b, 0);
    if (result == 0) {
        blobmsg_add_string(&b, "status", "success");
        blobmsg_add_string(&b, "message", success);
        if (token)
            blobmsg_add_string(&b, "token", token);
        if (expires_ms)
            blobmsg_add_u64(&b, "expires_monotonic_ms", expires_ms);
    } else if (result == -2) {
        blobmsg_add_string(&b, "status", "busy");
        blobmsg_add_string(&b, "message", "AT port already has an active lease");
    } else {
        blobmsg_add_string(&b, "status", "error");
        blobmsg_add_string(&b, "message", "Invalid request or unknown registration");
    }
    ubus_send_reply(ctx, req, b.head);
    blob_buf_free(&b);
    return UBUS_STATUS_OK;
}

static int ubus_lease_acquire_method(struct ubus_context *ctx,
                                     struct ubus_object *obj,
                                     struct ubus_request_data *req,
                                     const char *method, struct blob_attr *msg)
{
    struct blob_attr *tb[__CONTROL_MAX];
    char token[96];
    uint64_t expires_ms = 0;
    unsigned int ttl = 60;
    int result;
    (void)obj; (void)method;
    blobmsg_parse(control_policy, __CONTROL_MAX, tb, blob_data(msg), blob_len(msg));
    if (!tb[CONTROL_AT_PORT] || !tb[CONTROL_OWNER])
        return UBUS_STATUS_INVALID_ARGUMENT;
    if (tb[CONTROL_TTL])
        ttl = blobmsg_get_u32(tb[CONTROL_TTL]);
    result = at_lease_acquire(blobmsg_get_string(tb[CONTROL_AT_PORT]),
                              blobmsg_get_string(tb[CONTROL_OWNER]), ttl,
                              token, sizeof(token), &expires_ms);
    return reply_control_result(ctx, req, result, "Lease acquired", expires_ms,
                                result == 0 ? token : NULL);
}

static int ubus_lease_renew_method(struct ubus_context *ctx,
                                   struct ubus_object *obj,
                                   struct ubus_request_data *req,
                                   const char *method, struct blob_attr *msg)
{
    struct blob_attr *tb[__CONTROL_MAX];
    uint64_t expires_ms = 0;
    unsigned int ttl = 60;
    int result;
    (void)obj; (void)method;
    blobmsg_parse(control_policy, __CONTROL_MAX, tb, blob_data(msg), blob_len(msg));
    if (!tb[CONTROL_AT_PORT] || !tb[CONTROL_OWNER] || !tb[CONTROL_TOKEN])
        return UBUS_STATUS_INVALID_ARGUMENT;
    if (tb[CONTROL_TTL])
        ttl = blobmsg_get_u32(tb[CONTROL_TTL]);
    result = at_lease_renew(blobmsg_get_string(tb[CONTROL_AT_PORT]),
                            blobmsg_get_string(tb[CONTROL_OWNER]),
                            blobmsg_get_string(tb[CONTROL_TOKEN]), ttl,
                            &expires_ms);
    return reply_control_result(ctx, req, result, "Lease renewed", expires_ms, NULL);
}

static int ubus_lease_release_method(struct ubus_context *ctx,
                                     struct ubus_object *obj,
                                     struct ubus_request_data *req,
                                     const char *method, struct blob_attr *msg)
{
    struct blob_attr *tb[__CONTROL_MAX];
    int result;
    (void)obj; (void)method;
    blobmsg_parse(control_policy, __CONTROL_MAX, tb, blob_data(msg), blob_len(msg));
    if (!tb[CONTROL_AT_PORT] || !tb[CONTROL_OWNER] || !tb[CONTROL_TOKEN])
        return UBUS_STATUS_INVALID_ARGUMENT;
    result = at_lease_release(blobmsg_get_string(tb[CONTROL_AT_PORT]),
                              blobmsg_get_string(tb[CONTROL_OWNER]),
                              blobmsg_get_string(tb[CONTROL_TOKEN]));
    return reply_control_result(ctx, req, result, "Lease released", 0, NULL);
}

static int ubus_urc_register_method(struct ubus_context *ctx,
                                    struct ubus_object *obj,
                                    struct ubus_request_data *req,
                                    const char *method, struct blob_attr *msg)
{
    struct blob_attr *tb[__CONTROL_MAX];
    int result;
    (void)obj; (void)method;
    blobmsg_parse(control_policy, __CONTROL_MAX, tb, blob_data(msg), blob_len(msg));
    if (!tb[CONTROL_AT_PORT] || !tb[CONTROL_OWNER] || !tb[CONTROL_URC_ID] ||
        !tb[CONTROL_PREFIX])
        return UBUS_STATUS_INVALID_ARGUMENT;
    result = at_urc_register(blobmsg_get_string(tb[CONTROL_AT_PORT]),
                             blobmsg_get_string(tb[CONTROL_OWNER]),
                             blobmsg_get_string(tb[CONTROL_URC_ID]),
                             blobmsg_get_string(tb[CONTROL_PREFIX]));
    return reply_control_result(ctx, req, result, "URC registered", 0, NULL);
}

static int ubus_urc_unregister_method(struct ubus_context *ctx,
                                      struct ubus_object *obj,
                                      struct ubus_request_data *req,
                                      const char *method, struct blob_attr *msg)
{
    struct blob_attr *tb[__CONTROL_MAX];
    int result;
    (void)obj; (void)method;
    blobmsg_parse(control_policy, __CONTROL_MAX, tb, blob_data(msg), blob_len(msg));
    if (!tb[CONTROL_AT_PORT] || !tb[CONTROL_OWNER] || !tb[CONTROL_URC_ID])
        return UBUS_STATUS_INVALID_ARGUMENT;
    result = at_urc_unregister(blobmsg_get_string(tb[CONTROL_AT_PORT]),
                               blobmsg_get_string(tb[CONTROL_OWNER]),
                               blobmsg_get_string(tb[CONTROL_URC_ID]));
    return reply_control_result(ctx, req, result, "URC unregistered", 0, NULL);
}

static int ubus_urc_list_method(struct ubus_context *ctx, struct ubus_object *obj,
                                struct ubus_request_data *req, const char *method,
                                struct blob_attr *msg)
{
    struct blob_buf b = {};
    at_urc_registration_t *urc;
    void *array;
    (void)obj; (void)method; (void)msg;
    blob_buf_init(&b, 0);
    array = blobmsg_open_array(&b, "registrations");
    pthread_mutex_lock(&g_daemon_ctx.control_mutex);
    for (urc = g_daemon_ctx.urcs; urc; urc = urc->next) {
        void *entry = blobmsg_open_table(&b, NULL);
        blobmsg_add_string(&b, "port", urc->port);
        blobmsg_add_string(&b, "owner", urc->owner);
        blobmsg_add_string(&b, "urc_id", urc->urc_id);
        blobmsg_add_string(&b, "prefix", urc->prefix);
        blobmsg_close_table(&b, entry);
    }
    pthread_mutex_unlock(&g_daemon_ctx.control_mutex);
    blobmsg_close_array(&b, array);
    ubus_send_reply(ctx, req, b.head);
    blob_buf_free(&b);
    return UBUS_STATUS_OK;
}

// Ubus method: list
static int ubus_list_method(struct ubus_context *ctx, struct ubus_object *obj,
                           struct ubus_request_data *req, const char *method,
                           struct blob_attr *msg) {
    struct blob_buf b = {};
    blob_buf_init(&b, 0);
    
    void *array = blobmsg_open_array(&b, "ports");
    
    pthread_mutex_lock(&g_daemon_ctx.ports_mutex);
    at_port_instance_t *current = g_daemon_ctx.ports;
    
    while (current) {
        uint64_t restart_epoch;
        uint64_t line_sequence;
        int is_open;
        int fd;
        int baudrate;
        int databits;
        int parity;
        int stopbits;
        void *port_obj = blobmsg_open_table(&b, NULL);
        blobmsg_add_string(&b, "port", current->port_path);
        pthread_mutex_lock(&current->state_mutex);
        is_open = current->is_open;
        fd = current->fd;
        baudrate = current->configured_baudrate;
        databits = current->configured_databits;
        parity = current->configured_parity;
        stopbits = current->configured_stopbits;
        pthread_mutex_unlock(&current->state_mutex);
        blobmsg_add_u32(&b, "is_open", is_open);
        if (is_open) {
            blobmsg_add_u32(&b, "fd", fd);
            if (baudrate > 0) {
                blobmsg_add_u32(&b, "baudrate", baudrate);
                blobmsg_add_u32(&b, "databits", databits);
                blobmsg_add_u32(&b, "parity", parity);
                blobmsg_add_u32(&b, "stopbits", stopbits);
            }
        } else {
            // Check if file exists for closed ports
            if (access(current->port_path, F_OK) == 0) {
                blobmsg_add_string(&b, "file_status", "exists");
            } else {
                blobmsg_add_string(&b, "file_status", "missing");
            }
        }
        blobmsg_add_u32(&b, "last_check", (uint32_t)current->last_check_time);
        at_port_event_state_snapshot(current, &restart_epoch, &line_sequence);
        blobmsg_add_u64(&b, "restart_epoch", restart_epoch);
        blobmsg_add_u64(&b, "line_sequence", line_sequence);
        pthread_mutex_lock(&g_daemon_ctx.line_events.mutex);
        blobmsg_add_u64(&b, "event_drop_count",
                        g_daemon_ctx.line_events.drop_count);
        pthread_mutex_unlock(&g_daemon_ctx.line_events.mutex);
        blobmsg_close_table(&b, port_obj);
        current = current->next;
    }
    
    pthread_mutex_unlock(&g_daemon_ctx.ports_mutex);
    blobmsg_close_array(&b, array);
    
    ubus_send_reply(ctx, req, b.head);
    blob_buf_free(&b);
    return UBUS_STATUS_OK;
}

// Ubus method: close
static int ubus_close_method(struct ubus_context *ctx, struct ubus_object *obj,
                            struct ubus_request_data *req, const char *method,
                            struct blob_attr *msg) {
    struct blob_attr *tb[__CLOSE_MAX];
    const char *at_port;
    
    blobmsg_parse(close_policy, __CLOSE_MAX, tb, blob_data(msg), blob_len(msg));
    
    if (!tb[CLOSE_AT_PORT]) {
        return UBUS_STATUS_INVALID_ARGUMENT;
    }
    
    at_port = blobmsg_get_string(tb[CLOSE_AT_PORT]);
    
    at_port_instance_t *port = find_port_instance(at_port);
    
    struct blob_buf b = {};
    blob_buf_init(&b, 0);
    
    if (port) {
        destroy_port_instance(port);
        blobmsg_add_string(&b, "status", "success");
        blobmsg_add_string(&b, "port", at_port);
        blobmsg_add_string(&b, "message", "Port closed and removed");
    } else {
        blobmsg_add_string(&b, "status", "error");
        blobmsg_add_string(&b, "message", "Port not found");
    }
    
    ubus_send_reply(ctx, req, b.head);
    blob_buf_free(&b);
    return UBUS_STATUS_OK;
}

// Ubus methods table
static const struct ubus_method at_daemon_methods[] = {
    UBUS_METHOD("open", ubus_open_method, open_policy),
    UBUS_METHOD("sendat", ubus_sendat_method, sendat_policy),
    UBUS_METHOD_NOARG("list", ubus_list_method),
    UBUS_METHOD("close", ubus_close_method, close_policy),
    UBUS_METHOD("lease_acquire", ubus_lease_acquire_method, control_policy),
    UBUS_METHOD("lease_renew", ubus_lease_renew_method, control_policy),
    UBUS_METHOD("lease_release", ubus_lease_release_method, control_policy),
    UBUS_METHOD("urc_register", ubus_urc_register_method, control_policy),
    UBUS_METHOD("urc_unregister", ubus_urc_unregister_method, control_policy),
    UBUS_METHOD_NOARG("urc_list", ubus_urc_list_method),
};

static struct ubus_object_type at_daemon_object_type =
    UBUS_OBJECT_TYPE("at-daemon", at_daemon_methods);

static struct ubus_object at_daemon_object = {
    .name = "at-daemon",
    .type = &at_daemon_object_type,
    .methods = at_daemon_methods,
    .n_methods = ARRAY_SIZE(at_daemon_methods),
};

static void server_main(void) {
    uloop_init();
    if (at_line_events_register_uloop(&g_daemon_ctx.line_events) != 0) {
        fprintf(stderr, "Failed to register AT line event pipe\n");
        return;
    }
    if (pipe2(g_done_pipe, O_NONBLOCK | O_CLOEXEC) != 0) {
        fprintf(stderr, "Failed to create sendat completion pipe\n");
        return;
    }
    memset(&g_done_fd, 0, sizeof(g_done_fd));
    g_done_fd.fd = g_done_pipe[0];
    g_done_fd.cb = sendat_done_fd_cb;
    if (uloop_fd_add(&g_done_fd, ULOOP_READ) != 0) {
        fprintf(stderr, "Failed to register sendat completion pipe\n");
        close(g_done_pipe[0]); close(g_done_pipe[1]);
        g_done_pipe[0] = g_done_pipe[1] = -1;
        return;
    }
    g_done_registered = 1;
    
    g_daemon_ctx.ctx = ubus_connect(NULL);
    if (!g_daemon_ctx.ctx) {
        fprintf(stderr, "Failed to connect to ubus\n");
        return;
    }
    
    ubus_add_uloop(g_daemon_ctx.ctx);
    
    int ret = ubus_add_object(g_daemon_ctx.ctx, &at_daemon_object);
    if (ret) {
        fprintf(stderr, "Failed to add object: %s\n", ubus_strerror(ret));
        return;
    }
    
    g_daemon_ctx.obj = at_daemon_object;
    
    // Start port monitoring thread
    start_port_monitor();
    
    printf("ubus-at-daemon started\n");
    uloop_run();
    
    // Stop port monitoring and per-port sendat workers before ubus_free()
    stop_port_monitor();
    sendat_workers_stop_all();
    sendat_drain_done(g_daemon_ctx.ctx);
    if (g_done_registered) {
        uloop_fd_delete(&g_done_fd);
        g_done_registered = 0;
    }
    if (g_done_pipe[0] >= 0) { close(g_done_pipe[0]); g_done_pipe[0] = -1; }
    if (g_done_pipe[1] >= 0) { close(g_done_pipe[1]); g_done_pipe[1] = -1; }
    
    ubus_free(g_daemon_ctx.ctx);
    uloop_done();
}

int main(int argc, char **argv) {
    struct timespec started;
    // Initialize global context
    memset(&g_daemon_ctx, 0, sizeof(g_daemon_ctx));
    clock_gettime(CLOCK_REALTIME, &started);
    g_daemon_ctx.daemon_epoch = (uint64_t)started.tv_sec * 1000000000U +
                                (uint64_t)started.tv_nsec;
    g_daemon_ctx.ports = NULL;
    pthread_mutex_init(&g_daemon_ctx.ports_mutex, NULL);
    pthread_mutex_init(&g_daemon_ctx.control_mutex, NULL);
    if (at_line_events_init(&g_daemon_ctx.line_events) != 0) {
        fprintf(stderr, "Failed to initialize AT line event queue\n");
        pthread_mutex_destroy(&g_daemon_ctx.control_mutex);
        pthread_mutex_destroy(&g_daemon_ctx.ports_mutex);
        return 1;
    }
    
    server_main();
    
    // Cleanup: detach port list before destroying so destroy_port_instance()
    // can acquire ports_mutex without self-deadlock.
    pthread_mutex_lock(&g_daemon_ctx.ports_mutex);
    at_port_instance_t *current = g_daemon_ctx.ports;
    g_daemon_ctx.ports = NULL;
    pthread_mutex_unlock(&g_daemon_ctx.ports_mutex);
    while (current) {
        at_port_instance_t *next = current->next;
        current->next = NULL;
        destroy_port_instance(current);
        current = next;
    }
    
    pthread_mutex_destroy(&g_daemon_ctx.ports_mutex);
    at_line_events_cleanup(&g_daemon_ctx.line_events);
    at_control_cleanup();
    pthread_mutex_destroy(&g_daemon_ctx.control_mutex);
    
    return 0;
}
