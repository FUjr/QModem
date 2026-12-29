#include "ttydevice.h"
#include <errno.h>
#include <poll.h>
#include <time.h>

static long long tty_mono_now_ms(void)
{
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (long long)ts.tv_sec * 1000LL + (long long)(ts.tv_nsec / 1000000L);
}
static int tty_set_device(PROFILE_T *profile, FDS_T *fds)
{
    int baud_rate, data_bits;
    struct termios tty;
    baud_rate = profile->baud_rate;
    data_bits = profile->data_bits;
    if (tcgetattr(fds->tty_fd, &tty) != 0)
    {
        err_msg("Error getting tty attributes");
        return COMM_ERROR;
    }
    memmove(&fds->old_termios, &tty, sizeof(struct termios));
    cfmakeraw(&tty);
    tty.c_cflag |= CLOCAL; // 忽略调制解调器控制线，允许本地连接
    tty.c_cflag |= CREAD;  // 使能接收

    // clear flow control ,stop bits parity
    tty.c_cflag &= ~CRTSCTS;
    tty.c_cflag &= ~CSTOPB;
    tty.c_cflag &= ~PARENB;
    tty.c_oflag &= ~OPOST;
    tty.c_cc[VMIN] = 0;
    tty.c_cc[VTIME] = 1;

    // set data bits 5,6,7,8
    tty.c_cflag &= ~CSIZE; // 清除数据位设置
    switch (data_bits)
    {
    case 5:
        tty.c_cflag |= CS5;
        break;
    case 6:
        tty.c_cflag |= CS6;
        break;
    case 7:
        tty.c_cflag |= CS7;
        break;
    case 8:
        tty.c_cflag |= CS8;
        break;
    default:
        tty.c_cflag |= CS8;
        break;
    }

    // set baud rate
    switch (baud_rate)
    {
    case 4800:
        cfsetspeed(&tty, B4800);
        break;
    case 9600:
        cfsetspeed(&tty, B9600);
        break;
    case 19200:
        cfsetspeed(&tty, B19200);
        break;
    case 38400:
        cfsetspeed(&tty, B38400);
        break;
    case 57600:
        cfsetspeed(&tty, B57600);
        break;
    case 115200:
        cfsetspeed(&tty, B115200);
        break;

    default:
        cfsetspeed(&tty, B115200);
        break;
    }
    if (tcsetattr(fds->tty_fd, TCSANOW, &tty) != 0)
    {
        err_msg("Error setting tty attributes");
        return COMM_ERROR;
    }
    return SUCCESS;
}
int tty_close_device(FDS_T *fds)
{
    if (!fds)
        return SUCCESS;
    if (fds->tty_fd >= 0)
    {
        if (tcsetattr(fds->tty_fd, TCSANOW, &fds->old_termios) != 0)
        {
            err_msg("Error restoring old tty attributes");
        }
        tcflush(fds->tty_fd, TCIOFLUSH);
    }
    if (fds->fdo)
    {
        fclose(fds->fdo);
        fds->fdo = NULL;
    }
    if (fds->fdi)
    {
        fclose(fds->fdi);
        fds->fdi = NULL;
        fds->tty_fd = -1;
    }
    else if (fds->tty_fd >= 0)
    {
        close(fds->tty_fd);
        fds->tty_fd = -1;
    }
    return SUCCESS;
}

int tty_open_device(PROFILE_T *profile,FDS_T *fds)
{
    int out_fd = -1;

    fds->fdi = NULL;
    fds->fdo = NULL;
    fds->tty_fd = -1;

    fds->tty_fd = open(profile->tty_dev, O_RDWR | O_NOCTTY);
    if (fds->tty_fd < 0)
    {
        err_msg("Error opening tty device: %s", profile->tty_dev);
        return COMM_ERROR;
    }

    if (tty_set_device(profile,fds) != 0)
    {
        err_msg("Error setting tty device");
        close(fds->tty_fd);
        fds->tty_fd = -1;
        return COMM_ERROR;
    }
    close(fds->tty_fd);
    fds->tty_fd = -1;

    fds->tty_fd = open(profile->tty_dev, O_RDWR | O_NOCTTY | O_NONBLOCK);
    if (fds->tty_fd < 0)
    {
        err_msg("Error reopening tty device: %s", profile->tty_dev);
        return COMM_ERROR;
    }
    fds->fdi = fdopen(fds->tty_fd, "r");
    if (fds->fdi == NULL)
    {
        close(fds->tty_fd);
        fds->tty_fd = -1;
        err_msg("Error opening file descriptor");
        return COMM_ERROR;
    }
    if (setvbuf(fds->fdi , NULL, _IOFBF, 0))
    {
        fclose(fds->fdi);
        fds->fdi = NULL;
        fds->tty_fd = -1;
        err_msg("Error setting buffer for fdi");
        return COMM_ERROR;
    }
    usleep(10000);
    tcflush(fds->tty_fd, TCIOFLUSH);
    fclose(fds->fdi);
    fds->fdi = NULL;
    fds->tty_fd = -1;
    fds->tty_fd = open(profile->tty_dev, O_RDWR | O_NOCTTY | O_NONBLOCK);
    if (fds->tty_fd < 0)
    {
        err_msg("Error reopening tty device: %s", profile->tty_dev);
        return COMM_ERROR;
    }
    out_fd = dup(fds->tty_fd);
    if (out_fd < 0)
    {
        err_msg("Error duplicating tty file descriptor");
        close(fds->tty_fd);
        fds->tty_fd = -1;
        return COMM_ERROR;
    }
    fds->fdi = fdopen(fds->tty_fd, "r");
    if (fds->fdi == NULL)
    {
        err_msg("Error opening input file descriptor");
        close(out_fd);
        close(fds->tty_fd);
        fds->tty_fd = -1;
        return COMM_ERROR;
    }
    fds->fdo = fdopen(out_fd, "w");
    if (fds->fdo == NULL)
    {
        err_msg("Error opening output file descriptor");
        close(out_fd);
        fclose(fds->fdi);
        fds->fdi = NULL;
        fds->tty_fd = -1;
        return COMM_ERROR;
    }

    if (setvbuf(fds->fdo , NULL, _IOFBF, 0))
    {
        err_msg("Error setting buffer for fdo");
        fclose(fds->fdo);
        fds->fdo = NULL;
        fclose(fds->fdi);
        fds->fdi = NULL;
        fds->tty_fd = -1;
        return COMM_ERROR;
    }

    if (setvbuf(fds->fdi , NULL, _IOLBF, 0))
    {
        err_msg("Error setting buffer for fdi");
        fclose(fds->fdo);
        fds->fdo = NULL;
        fclose(fds->fdi);
        fds->fdi = NULL;
        fds->tty_fd = -1;
        return COMM_ERROR;
    }
    return SUCCESS;
}

int tty_read(FILE *fdi, AT_MESSAGE_T *message, PROFILE_T *profile) {
    return tty_read_keyword(fdi, message, NULL, profile);
}

static int tty_is_terminal_line(const char *tmp, const char *key_word, int *exitcode) {
    const char *line = tmp;
    while (*line == '\r' || *line == ' ' || *line == '\t')
        line++;
    if (strncmp(line, "OK", 2) == 0 ||
        strncmp(line, "ERROR", 5) == 0 ||
        strncmp(line, "COMMAND NOT SUPPORT", 19) == 0 ||
        strncmp(line, "+CMS ERROR:", 11) == 0 ||
        strncmp(line, "+CME ERROR:", 11) == 0 ||
        strncmp(line, "NO CARRIER", 10) == 0 ||
        (key_word != NULL && key_word[0] != '\0' && strncmp(line, key_word, strlen(key_word)) == 0)) {
        if (key_word != NULL && key_word[0] != '\0' && strncmp(line, key_word, strlen(key_word)) == 0) {
            dbg_msg("keyword found");
            *exitcode = SUCCESS;
        } else if (key_word == NULL) {
            *exitcode = SUCCESS;
        } else {
            *exitcode = KEYWORD_NOT_MATCH;
        }
        return 1;
    }
    return 0;
}

static int tty_append_chunk(char **dynamic_buffer, int *buffer_size, const char *data, int len) {
    char *new_buffer = realloc(*dynamic_buffer, (size_t)(*buffer_size + len + 1));
    if (!new_buffer) {
        free(*dynamic_buffer);
        *dynamic_buffer = NULL;
        *buffer_size = 0;
        err_msg("Error: memory allocation failed");
        return -1;
    }
    *dynamic_buffer = new_buffer;
    memcpy(*dynamic_buffer + *buffer_size, data, (size_t)len);
    *buffer_size += len;
    (*dynamic_buffer)[*buffer_size] = '\0';
    return 0;
}

int tty_read_keyword(FILE *fdi, AT_MESSAGE_T *message, char *key_word, PROFILE_T *profile) {
    char line_buf[LINE_BUF];
    size_t line_len = 0;
    char *dynamic_buffer = NULL;
    int buffer_size = 0;
    int read_flag = 0;
    int comm_err = 0;
    int line_truncated = 0;
    int fd = fileno(fdi);
    long long timeout_ms = (profile->timeout > 0 ? (long long)profile->timeout : 3LL) * 1000LL;
    long long start_ms = tty_mono_now_ms();
    int exitcode = TIMEOUT_WAITING_NEWLINE;
    int done = 0;

    while (!done) {
        long long elapsed = tty_mono_now_ms() - start_ms;
        if (elapsed >= timeout_ms)
            break;
        long long rem = timeout_ms - elapsed;
        int wait_ms = (rem > 200LL) ? 200 : (int)rem;

        struct pollfd pfd;
        pfd.fd = fd;
        pfd.events = POLLIN;
        pfd.revents = 0;
        int pr = poll(&pfd, 1, wait_ms);
        if (pr < 0) {
            if (errno == EINTR)
                continue;
            comm_err = 1;
            break;
        }
        if (pr == 0)
            continue;
        if (pfd.revents & (POLLERR | POLLHUP | POLLNVAL)) {
            if (!(pfd.revents & POLLIN)) {
                comm_err = 1;
                break;
            }
        }

        char rbuf[512];
        ssize_t n = read(fd, rbuf, sizeof(rbuf));
        if (n < 0) {
            if (errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK)
                continue;
            comm_err = 1;
            break;
        }
        if (n == 0) {
            comm_err = 1;
            break;
        }

        read_flag = 1;
        if (profile->greedy_read)
            start_ms = tty_mono_now_ms();

        for (ssize_t i = 0; i < n; i++) {
            if (line_len + 1 >= sizeof(line_buf)) {
                line_buf[line_len] = '\0';
                dbg_msg("%s", line_buf);
                if (message != NULL && tty_append_chunk(&dynamic_buffer, &buffer_size, line_buf, (int)line_len) < 0) {
                    exitcode = BUFFER_OVERFLOW;
                    done = 1;
                    break;
                }
                if (!line_truncated && tty_is_terminal_line(line_buf, key_word, &exitcode)) {
                    done = 1;
                    break;
                }
                line_truncated = 1;
                line_len = 0;
            }
            char c = rbuf[i];
            line_buf[line_len++] = c;
            if (c == '\n') {
                line_buf[line_len] = '\0';
                dbg_msg("%s", line_buf);
                if (message != NULL && tty_append_chunk(&dynamic_buffer, &buffer_size, line_buf, (int)line_len) < 0) {
                    exitcode = BUFFER_OVERFLOW;
                    done = 1;
                    break;
                }
                if (!line_truncated && tty_is_terminal_line(line_buf, key_word, &exitcode)) {
                    done = 1;
                    break;
                }
                line_truncated = 0;
                line_len = 0;
            }
        }
    }

    if (!done && line_len > 0) {
        line_buf[line_len] = '\0';
        dbg_msg("%s", line_buf);
        if (message != NULL && tty_append_chunk(&dynamic_buffer, &buffer_size, line_buf, (int)line_len) < 0) {
            exitcode = BUFFER_OVERFLOW;
        } else if (!line_truncated && tty_is_terminal_line(line_buf, key_word, &exitcode)) {
            done = 1;
        }
    }
    if (!done && comm_err && exitcode == TIMEOUT_WAITING_NEWLINE) {
        exitcode = COMM_ERROR;
    }

    if (read_flag == 0) {
        exitcode = COMM_ERROR;
    }

    if (message != NULL) {
        message->message = dynamic_buffer;
        message->len = buffer_size;
    } else {
        free(dynamic_buffer);
    }

    return exitcode;
}

int tty_write_raw(FILE *fdo, const void *input, size_t length)
{
    const unsigned char *buf = (const unsigned char *)input;
    size_t offset = 0;
    int fd;
    long long deadline_ms;

    if (fdo == NULL || (input == NULL && length > 0))
        return COMM_ERROR;
    if (fflush(fdo) != 0 && errno != EAGAIN && errno != EWOULDBLOCK)
        return COMM_ERROR;
    fd = fileno(fdo);
    if (fd < 0)
        return COMM_ERROR;

    deadline_ms = tty_mono_now_ms() + 5000LL;
    while (offset < length)
    {
        ssize_t written = write(fd, buf + offset, length - offset);
        if (written > 0)
        {
            offset += (size_t)written;
            continue;
        }
        if (written < 0 && errno == EINTR)
            continue;
        if (written < 0 && (errno == EAGAIN || errno == EWOULDBLOCK))
        {
            long long rem = deadline_ms - tty_mono_now_ms();
            struct pollfd pfd;
            int pr;
            if (rem <= 0)
            {
                err_msg("Timeout writing raw data to tty");
                return COMM_ERROR;
            }
            pfd.fd = fd;
            pfd.events = POLLOUT;
            pfd.revents = 0;
            pr = poll(&pfd, 1, (int)(rem > 1000 ? 1000 : rem));
            if (pr < 0 && errno == EINTR)
                continue;
            if (pr < 0 || (pr > 0 && (pfd.revents & (POLLERR | POLLHUP | POLLNVAL))))
            {
                err_msg("Error polling tty for write");
                return COMM_ERROR;
            }
            continue;
        }
        err_msg("Error writing raw data to tty");
        return COMM_ERROR;
    }
    usleep(100);
    return SUCCESS;
}

int tty_write(FILE *fdo, const char *input)
{
    int cmd_len, ret;
    char *cmd_line;
    cmd_len = strlen(input) + 3;
    cmd_line = (char *)malloc(cmd_len);
    if (cmd_line == NULL)
    {
        err_msg("Error allocating memory");
        return COMM_ERROR;
    }
    snprintf(cmd_line, cmd_len, "%s\r\n", input);
    ret = tty_write_raw(fdo, cmd_line, strlen(cmd_line));
    free(cmd_line);
    return ret;
}
