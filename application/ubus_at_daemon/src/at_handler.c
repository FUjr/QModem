#include "ubus_at_daemon.h"
#include <time.h>
#include <errno.h>
#include <poll.h>
#include <limits.h>

static long long mono_now_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (long long)ts.tv_sec * 1000LL + (long long)(ts.tv_nsec / 1000000L);
}

static long timespec_diff_ms(const struct timespec *start, const struct timespec *end) {
    int64_t diff = ((int64_t)end->tv_sec - (int64_t)start->tv_sec) * 1000LL +
                   ((int64_t)end->tv_nsec - (int64_t)start->tv_nsec) / 1000000LL;
    if (diff < 0)
        return 0;
    if (diff > (int64_t)LONG_MAX)
        return LONG_MAX;
    return (long)diff;
}

static int write_all_nonblock(at_port_instance_t *port, const char *buf, size_t len, long long deadline_ms) {
    if (!port || (!buf && len > 0))
        return -1;
    if (len == 0)
        return 0;

    uint64_t epoch_before = 0, epoch_after = 0, seq_dummy = 0;
    int dup_fd = -1;
    at_port_event_state_snapshot(port, &epoch_before, &seq_dummy);
    pthread_mutex_lock(&port->state_mutex);
    if (port->is_open && port->fd >= 0)
        dup_fd = fcntl(port->fd, F_DUPFD_CLOEXEC, 0);
    pthread_mutex_unlock(&port->state_mutex);
    at_port_event_state_snapshot(port, &epoch_after, &seq_dummy);
    if (dup_fd < 0 || epoch_before != epoch_after) {
        if (dup_fd >= 0)
            close(dup_fd);
        return -1;
    }

    uint64_t start_epoch = epoch_before;
    size_t offset = 0;
    int rc = 0;

    while (offset < len) {
        uint64_t cur_epoch = 0;
        int still_open = 0;
        pthread_mutex_lock(&port->state_mutex);
        still_open = (port->is_open && port->fd >= 0);
        pthread_mutex_unlock(&port->state_mutex);
        at_port_event_state_snapshot(port, &cur_epoch, &seq_dummy);
        if (!still_open || cur_epoch != start_epoch) {
            rc = -1;
            break;
        }

        ssize_t n = write(dup_fd, buf + offset, len - offset);
        if (n > 0) {
            offset += (size_t)n;
            continue;
        }
        if (n < 0 && errno == EINTR)
            continue;
        if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) {
            long long rem = deadline_ms - mono_now_ms();
            if (rem <= 0) {
                rc = -1;
                break;
            }
            struct pollfd pfd = { .fd = dup_fd, .events = POLLOUT, .revents = 0 };
            int pr = poll(&pfd, 1, (int)(rem > 100 ? 100 : rem));
            if (pr < 0 && errno == EINTR)
                continue;
            if (pr < 0 || (pr > 0 && (pfd.revents & (POLLERR | POLLHUP | POLLNVAL)))) {
                rc = -1;
                break;
            }
            continue;
        }
        rc = -1;
        break;
    }
    close(dup_fd);
    return rc;
}

extern at_daemon_ctx_t g_daemon_ctx;

char *hex_to_string(const char *hex_str) {
    size_t hex_len = strlen(hex_str);
    if (hex_len % 2 != 0) {
        return NULL; // Invalid hex string
    }
    
    size_t result_len = hex_len / 2;
    char *result = malloc(result_len + 1);
    if (!result) {
        return NULL;
    }
    
    for (size_t i = 0; i < result_len; i++) {
        char hex_byte[3] = {hex_str[i*2], hex_str[i*2+1], '\0'};
        result[i] = (char)strtol(hex_byte, NULL, 16);
    }
    result[result_len] = '\0';
    
    return result;
}

void parse_end_flags(at_port_instance_t *port, const char *end_flag_str) {
    port->num_end_flags = 0;
    
    if (end_flag_str == NULL || strlen(end_flag_str) == 0) {
        // Use default end flags - manually defined since macro expansion has issues
        const char *default_flags[] = { "OK", "ERROR", "+CMS ERROR:", "+CME ERROR:", "NO CARRIER", "COMMAND NOT SUPPORT", NULL };
        for (int i = 0; default_flags[i] != NULL && i < 8; i++) {
            strncpy(port->expected_end_flags[i], default_flags[i], 63);
            port->expected_end_flags[i][63] = '\0';
            port->num_end_flags++;
        }
    } else {
        // Parse comma-separated end flags
        char temp_str[512];
        strncpy(temp_str, end_flag_str, sizeof(temp_str) - 1);
        temp_str[sizeof(temp_str) - 1] = '\0';
        
        char *token = strtok(temp_str, ",");
        while (token != NULL && port->num_end_flags < 8) {
            // Trim whitespace from token
            while (*token && (*token == ' ' || *token == '\t')) {
                token++;
            }
            
            char *end = token + strlen(token) - 1;
            while (end > token && (*end == ' ' || *end == '\t')) {
                *end = '\0';
                end--;
            }
            
            if (strlen(token) > 0) {
                strncpy(port->expected_end_flags[port->num_end_flags], token, 63);
                port->expected_end_flags[port->num_end_flags][63] = '\0';
                port->num_end_flags++;
            }
            
            token = strtok(NULL, ",");
        }
        
        // If no valid flags were parsed, use default
        if (port->num_end_flags == 0) {
            const char *default_flags[] = { "OK", "ERROR", "+CMS ERROR:", "+CME ERROR:", "NO CARRIER", "COMMAND NOT SUPPORT", NULL };
            for (int i = 0; default_flags[i] != NULL && i < 8; i++) {
                strncpy(port->expected_end_flags[i], default_flags[i], 63);
                port->expected_end_flags[i][63] = '\0';
                port->num_end_flags++;
            }
        }
    }
}

int check_end_flags(at_port_instance_t *port, const char *line, char *matched_flag) {
    // Trim whitespace from line for better matching
    char trimmed_line[1024];
    strncpy(trimmed_line, line, sizeof(trimmed_line) - 1);
    trimmed_line[sizeof(trimmed_line) - 1] = '\0';
    
    // Remove leading and trailing whitespace
    char *start = trimmed_line;
    while (*start && (*start == ' ' || *start == '\t' || *start == '\r' || *start == '\n')) {
        start++;
    }
    
    size_t trimmed_len = strlen(start);
    while (trimmed_len > 0 &&
           (start[trimmed_len - 1] == ' ' || start[trimmed_len - 1] == '\t' ||
            start[trimmed_len - 1] == '\r' || start[trimmed_len - 1] == '\n')) {
        start[--trimmed_len] = '\0';
    }
    
    // Check each end flag
    for (int i = 0; i < port->num_end_flags; i++) {
        const char *flag = port->expected_end_flags[i];
        
        // For exact match flags like "OK", "ERROR"
        if (strcmp(start, flag) == 0) {
            if (matched_flag) {
                strcpy(matched_flag, flag);
            }
            return 1;
        }
        
        size_t flag_len = strlen(flag);
        if (flag_len > 0 && strncmp(start, flag, flag_len) == 0 &&
            (start[flag_len] == ' ' || start[flag_len] == '\t' ||
             (flag[flag_len - 1] == ':' && start[flag_len] == '\0'))) {
            if (matched_flag) {
                strcpy(matched_flag, flag);
            }
            return 1;
        }
    }
    return 0;
}

int send_at_command_with_response(at_port_instance_t *port, const char *cmd, int timeout, const char *end_flag, int is_raw, at_response_t *response) {
    int is_open;

    if (!response) {
        return -2;
    }

    // Initialize response before any early return so callers never read uninitialized stack memory
    memset(response, 0, sizeof(at_response_t));
    response->status = -2;

    // Record start time using CLOCK_MONOTONIC to match response_cond clock
    if (timeout < MIN_AT_TIMEOUT)
        timeout = MIN_AT_TIMEOUT;
    else if (timeout > MAX_AT_TIMEOUT)
        timeout = MAX_AT_TIMEOUT;

    clock_gettime(CLOCK_MONOTONIC, &response->start_time);
    struct timespec abs_timeout = response->start_time;
    abs_timeout.tv_sec += timeout;
    long long deadline_ms = (long long)abs_timeout.tv_sec * 1000LL +
                            (long long)(abs_timeout.tv_nsec / 1000000L);

    pthread_mutex_lock(&port->state_mutex);
    is_open = port->is_open;
    pthread_mutex_unlock(&port->state_mutex);
    if (!is_open) {
        // Auto-open with default parameters
        if (open_at_port(port, 115200, 8, 0, 1) != 0) {
            clock_gettime(CLOCK_MONOTONIC, &response->end_time);
            return -2;
        }
    }
    
    pthread_mutex_lock(&port->response_mutex);
    // Parse end flags under response_mutex
    parse_end_flags(port, end_flag);
    
    // Clear previous response and prepare for new one
    memset(&port->current_response, 0, sizeof(at_response_t));
    port->current_response.status = -2;
    port->current_response.start_time = response->start_time;
    port->active_command_id = ++port->next_command_id;
    port->waiting_for_response = 1;
    
    pthread_mutex_unlock(&port->response_mutex);
    
    // Send command
    pthread_mutex_lock(&port->write_mutex);
    
    char *send_data;
    size_t send_len;
    
    if (is_raw) {
        size_t hex_len = strlen(cmd);
        if (hex_len == 0 || hex_len % 2 != 0) {
            pthread_mutex_unlock(&port->write_mutex);
            pthread_mutex_lock(&port->response_mutex);
            port->waiting_for_response = 0;
            port->active_command_id = 0;
            pthread_mutex_unlock(&port->response_mutex);
            return -2;
        }
        send_data = hex_to_string(cmd);
        if (!send_data) {
            pthread_mutex_unlock(&port->write_mutex);
            pthread_mutex_lock(&port->response_mutex);
            port->waiting_for_response = 0;
            port->active_command_id = 0;
            pthread_mutex_unlock(&port->response_mutex);
            return -2;
        }
        send_len = hex_len / 2;
    } else {
        send_len = strlen(cmd) + strlen(AT_CMD_TERMINATOR);
        send_data = malloc(send_len + 1);
        if (!send_data) {
            pthread_mutex_unlock(&port->write_mutex);
            pthread_mutex_lock(&port->response_mutex);
            port->waiting_for_response = 0;
            port->active_command_id = 0;
            pthread_mutex_unlock(&port->response_mutex);
            return -2;
        }
        strcpy(send_data, cmd);
        strcat(send_data, AT_CMD_TERMINATOR);
    }
    
    int write_rc = write_all_nonblock(port, send_data, send_len, deadline_ms);
    free(send_data);
    
    pthread_mutex_unlock(&port->write_mutex);
    
    if (write_rc != 0) {
        pthread_mutex_lock(&port->response_mutex);
        port->waiting_for_response = 0;
        port->active_command_id = 0;
        pthread_mutex_unlock(&port->response_mutex);
        clock_gettime(CLOCK_MONOTONIC, &response->end_time);
        response->response_time_ms = timespec_diff_ms(&response->start_time, &response->end_time);
        return -2;
    }
    
    // Wait for response using the same shared deadline as write_all_nonblock
    pthread_mutex_lock(&port->response_mutex);
    
    int wait_result = 0;
    while (port->waiting_for_response && !port->closing && wait_result == 0) {
        wait_result = pthread_cond_timedwait(&port->response_cond, &port->response_mutex, &abs_timeout);
    }
    if (port->waiting_for_response || port->closing) {
        int was_closing = port->closing;
        port->waiting_for_response = 0;
        port->current_response.status = was_closing ? -2 : ((wait_result == ETIMEDOUT) ? -1 : -2);
    }
    port->active_command_id = 0;
    
    // Copy response
    *response = port->current_response;
    pthread_mutex_unlock(&port->response_mutex);
    
    // Record end time and calculate response time
    clock_gettime(CLOCK_MONOTONIC, &response->end_time);
    response->response_time_ms = timespec_diff_ms(&response->start_time, &response->end_time);
    
    return response->status;
}

int send_at_command(at_port_instance_t *port, const char *cmd, int timeout, const char *end_flag, int is_raw) {
    at_response_t response;
    return send_at_command_with_response(port, cmd, timeout, end_flag, is_raw, &response);
}

int send_at_command_only(at_port_instance_t *port, const char *cmd, int is_raw) {
    int is_open;

    pthread_mutex_lock(&port->state_mutex);
    is_open = port->is_open;
    pthread_mutex_unlock(&port->state_mutex);
    if (!is_open) {
        // Auto-open with default parameters
        if (open_at_port(port, 115200, 8, 0, 1) != 0) {
            return -1;
        }
    }
    
    // Send command without waiting for response
    pthread_mutex_lock(&port->write_mutex);
    
    char *send_data;
    size_t send_len;
    
    if (is_raw) {
        size_t hex_len = strlen(cmd);
        if (hex_len == 0 || hex_len % 2 != 0) {
            pthread_mutex_unlock(&port->write_mutex);
            return -1;
        }
        send_data = hex_to_string(cmd);
        if (!send_data) {
            pthread_mutex_unlock(&port->write_mutex);
            return -1;
        }
        send_len = hex_len / 2;
    } else {
        send_len = strlen(cmd);
        send_data = malloc(send_len + 1);
        if (!send_data) {
            pthread_mutex_unlock(&port->write_mutex);
            return -1;
        }
        strcpy(send_data, cmd);
    }
    
    int write_rc = write_all_nonblock(port, send_data, send_len, mono_now_ms() + 5000LL);
    free(send_data);
    
    pthread_mutex_unlock(&port->write_mutex);
    
    if (write_rc != 0) {
        return -1;
    }
    
    return 0;  // Success - command sent
}

void *reader_thread_func(void *arg) {
    at_port_instance_t *port = (at_port_instance_t *)arg;
    char temp_buffer[1024];
    
    for (;;) {
        int should_stop;
        int is_open;
        int fd;
        pthread_mutex_lock(&port->state_mutex);
        should_stop = port->should_stop || !port->reader_thread_valid ||
            !pthread_equal(pthread_self(), port->reader_thread);
        is_open = port->is_open;
        fd = port->fd;
        pthread_mutex_unlock(&port->state_mutex);
        if (should_stop)
            break;
        if (!is_open || fd < 0) {
            usleep(100000); // 100ms
            continue;
        }

        struct pollfd pfd = { .fd = fd, .events = POLLIN, .revents = 0 };
        int pr = poll(&pfd, 1, 10);
        if (pr < 0) {
            if (errno == EINTR)
                continue;
            int saved_errno = errno;
            int close_fd = -1;
            pthread_mutex_lock(&port->state_mutex);
            if (port->reader_thread_valid &&
                pthread_equal(pthread_self(), port->reader_thread)) {
                close_fd = port->fd;
                port->fd = -1;
                port->is_open = 0;
                port->should_stop = 1;
            }
            pthread_mutex_unlock(&port->state_mutex);
            if (close_fd >= 0 && saved_errno != EBADF)
                close(close_fd);
            pthread_mutex_lock(&port->response_mutex);
            if (port->waiting_for_response) {
                port->waiting_for_response = 0;
                port->current_response.status = -2;
                pthread_cond_broadcast(&port->response_cond);
            }
            pthread_mutex_unlock(&port->response_mutex);
            break;
        }
        if (pr == 0)
            continue;

        /* Drain POLLIN before treating POLLERR/POLLHUP as fatal. */
        if (pfd.revents & POLLNVAL) {
            pthread_mutex_lock(&port->state_mutex);
            if (port->reader_thread_valid &&
                pthread_equal(pthread_self(), port->reader_thread)) {
                port->fd = -1;
                port->is_open = 0;
                port->should_stop = 1;
            }
            pthread_mutex_unlock(&port->state_mutex);
            pthread_mutex_lock(&port->response_mutex);
            if (port->waiting_for_response) {
                port->waiting_for_response = 0;
                port->current_response.status = -2;
                pthread_cond_broadcast(&port->response_cond);
            }
            pthread_mutex_unlock(&port->response_mutex);
            break;
        }
        if ((pfd.revents & (POLLERR | POLLHUP)) && !(pfd.revents & POLLIN)) {
            int close_fd = -1;
            pthread_mutex_lock(&port->state_mutex);
            if (port->reader_thread_valid &&
                pthread_equal(pthread_self(), port->reader_thread)) {
                close_fd = port->fd;
                port->fd = -1;
                port->is_open = 0;
                port->should_stop = 1;
            }
            pthread_mutex_unlock(&port->state_mutex);
            if (close_fd >= 0)
                close(close_fd);
            pthread_mutex_lock(&port->response_mutex);
            if (port->waiting_for_response) {
                port->waiting_for_response = 0;
                port->current_response.status = -2;
                pthread_cond_broadcast(&port->response_cond);
            }
            pthread_mutex_unlock(&port->response_mutex);
            break;
        }
        if (!(pfd.revents & POLLIN))
            continue;
        
        ssize_t bytes_read = read(fd, temp_buffer, sizeof(temp_buffer) - 1);
        if (bytes_read > 0) {
            // First, handle response data if we're waiting for one
            pthread_mutex_lock(&port->response_mutex);
            if (port->waiting_for_response) {
                // Append new data to current response preserving original bytes
                int current_len = port->current_response.response_len;
                
                if (current_len + bytes_read < MAX_BUFFER_SIZE - 1) {
                    memcpy(port->current_response.response + current_len, temp_buffer, bytes_read);
                    port->current_response.response_len = current_len + bytes_read;
                    port->current_response.response[port->current_response.response_len] = '\0';
                }
            }
            pthread_mutex_unlock(&port->response_mutex);
            
            // Then handle buffer management and line processing
            pthread_mutex_lock(&port->queue_mutex);
            
            int remaining_space = MAX_BUFFER_SIZE - port->buffer_pos - 1;
            if (bytes_read <= remaining_space) {
                memcpy(port->read_buffer + port->buffer_pos, temp_buffer, bytes_read);
                port->buffer_pos += bytes_read;
                port->read_buffer[port->buffer_pos] = '\0';
                
                // Check for complete lines
                char *line_start = port->read_buffer;
                char *line_end;
                
                while ((line_end = strstr(line_start, "\r\n")) != NULL) {
                    *line_end = '\0';
                    
                    // Process the line
                    if (strlen(line_start) > 0) {
                        int is_echo = (strncmp(line_start, "AT", 2) == 0);
                        int was_waiting = 0;
                        int is_terminal = 0;
                        uint64_t command_id = 0;
                        
                        // Check and complete matching response atomically under response_mutex
                        pthread_mutex_lock(&port->response_mutex);
                        if (port->waiting_for_response && !is_echo) {
                            char matched_flag[64];
                            was_waiting = 1;
                            command_id = port->active_command_id;
                            if (check_end_flags(port, line_start, matched_flag) &&
                                port->active_command_id == command_id) {
                                is_terminal = 1;
                                clock_gettime(CLOCK_MONOTONIC, &port->current_response.end_time);
                                strcpy(port->current_response.end_flag_matched, matched_flag);
                                port->current_response.status = 0;  // success
                                port->waiting_for_response = 0;
                                pthread_cond_signal(&port->response_cond);
                            }
                        }
                        pthread_mutex_unlock(&port->response_mutex);

                        if (!is_echo) {
                            at_correlation_t correlation = AT_CORRELATION_IDLE;
                            if (is_terminal)
                                correlation = AT_CORRELATION_TERMINAL;
                            else if (was_waiting &&
                                     (!strcmp(line_start, "RING") ||
                                      !strncmp(line_start, "+CLIP:", 6)))
                                correlation = AT_CORRELATION_AMBIGUOUS;
                            else if (was_waiting)
                                correlation = AT_CORRELATION_RESPONSE;
                            at_line_event_enqueue(&g_daemon_ctx.line_events, port,
                                                  line_start, strlen(line_start),
                                                  command_id, correlation);
                            pthread_mutex_unlock(&port->queue_mutex);
                            process_incoming_data(port, line_start);
                            pthread_mutex_lock(&port->queue_mutex);
                        }
                    }
                    
                    line_start = line_end + 2;
                }

                /* SMS input prompts are not terminated by CRLF. Consume the
                 * standalone prompt once it matches the requested end flag. */
                if (line_start[0] != '\0') {
                    char matched_flag[64];
                    int matched_prompt = 0;

                    pthread_mutex_lock(&port->response_mutex);
                    if (port->waiting_for_response &&
                        check_end_flags(port, line_start, matched_flag) &&
                        !strcmp(matched_flag, ">")) {
                        clock_gettime(CLOCK_MONOTONIC, &port->current_response.end_time);
                        strcpy(port->current_response.end_flag_matched, matched_flag);
                        port->current_response.status = 0;
                        port->waiting_for_response = 0;
                        pthread_cond_signal(&port->response_cond);
                        matched_prompt = 1;
                    }
                    pthread_mutex_unlock(&port->response_mutex);

                    if (matched_prompt) {
                        line_start += strlen(line_start);
                    }
                }
                
                // Move remaining data to beginning of buffer
                if (line_start != port->read_buffer) {
                    int remaining_bytes = strlen(line_start);
                    memmove(port->read_buffer, line_start, remaining_bytes + 1);
                    port->buffer_pos = remaining_bytes;
                }
            } else {
                // Buffer overflow, reset
                port->buffer_pos = 0;
                port->read_buffer[0] = '\0';
            }
            
            pthread_mutex_unlock(&port->queue_mutex);
        } else if (bytes_read == 0 ||
                   (bytes_read < 0 && errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR)) {
            int saved_errno = (bytes_read == 0) ? 0 : errno;
            int close_fd = -1;
            if (bytes_read == 0) {
                fprintf(stderr, "EOF on port %s, marking as closed\n", port->port_path);
            } else {
                fprintf(stderr, "Error reading from port %s: %s, marking as closed\n",
                        port->port_path, strerror(saved_errno));
            }
            pthread_mutex_lock(&port->state_mutex);
            if (port->reader_thread_valid &&
                pthread_equal(pthread_self(), port->reader_thread)) {
                close_fd = port->fd;
                port->fd = -1;
                port->is_open = 0;
                port->should_stop = 1;
            }
            pthread_mutex_unlock(&port->state_mutex);
            if (close_fd >= 0 && saved_errno != EBADF)
                close(close_fd);
            pthread_mutex_lock(&port->response_mutex);
            if (port->waiting_for_response) {
                port->waiting_for_response = 0;
                port->current_response.status = -2;
                pthread_cond_broadcast(&port->response_cond);
            }
            pthread_mutex_unlock(&port->response_mutex);
            break;
        }
    }
    
    return NULL;
}
