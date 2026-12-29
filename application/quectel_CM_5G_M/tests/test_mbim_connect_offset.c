/* Unit test exercising real mbim_populate_connect_data() and GetAPNConfig().
 * Compile with:
 *   cc -O2 -Wall -Wextra -fdata-sections -ffunction-sections -Wl,--gc-sections \
 *      -I<openwrt-topdir>/staging_dir/host/include test_mbim_connect_offset.c \
 *      <openwrt-topdir>/staging_dir/host/lib/libjson-c.a -lpthread -o /tmp/test_mbim_connect_offset
 */
#define _GNU_SOURCE
#include <assert.h>
#include <errno.h>
#include <pthread.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <unistd.h>

static const char *g_fake_imsi = NULL;

static ssize_t fake_mbim_write(int fd, const void *buf, size_t count)
{
    (void)buf;
    if (fd == 999)
        return (ssize_t)count;
    return write(fd, buf, count);
}

#define write fake_mbim_write
#define pthread_cond_timeout_np fake_mbim_cond_timeout_np
static int fake_mbim_cond_timeout_np(pthread_cond_t *cond, pthread_mutex_t *mutex, unsigned msecs);
#include "../src/mbim-cm.c"
#undef write
#undef pthread_cond_timeout_np

static int fake_mbim_cond_timeout_np(pthread_cond_t *cond, pthread_mutex_t *mutex, unsigned msecs)
{
    size_t imsi_len, str_bytes, total_info, total_msg;
    MBIM_COMMAND_DONE_T *done;
    MBIM_SUBSCRIBER_READY_STATUS_T *info;

    (void)cond;
    (void)mutex;
    (void)msecs;

    if (!g_fake_imsi)
        return ETIMEDOUT;

    imsi_len = strlen(g_fake_imsi);
    str_bytes = imsi_len * 2;
    total_info = sizeof(MBIM_SUBSCRIBER_READY_STATUS_T) + str_bytes;
    total_msg = sizeof(MBIM_COMMAND_DONE_T) + total_info;
    done = calloc(1, total_msg);
    assert(done != NULL);
    done->MessageHeader.MessageType = htole32(MBIM_COMMAND_DONE);
    done->MessageHeader.MessageLength = htole32((uint32_t)total_msg);
    done->Status = htole32(MBIM_STATUS_SUCCESS);
    done->InformationBufferLength = htole32((uint32_t)total_info);
    info = (MBIM_SUBSCRIBER_READY_STATUS_T *)done->InformationBuffer;
    info->SubscriberIdOffset = htole32(sizeof(MBIM_SUBSCRIBER_READY_STATUS_T));
    info->SubscriberIdSize = htole32((uint32_t)str_bytes);
    char2wchar(g_fake_imsi, imsi_len,
               (uint8_t *)info + sizeof(MBIM_SUBSCRIBER_READY_STATUS_T),
               str_bytes);
    mbim_pResponse = (MBIM_MESSAGE_HEADER *)done;
    return 0;
}

FILE *logfilefp = NULL;
int qmidevice_control_fd[2] = { -1, -1 };
int debug_qmi = 0;

const char *get_time(void)
{
    return "test";
}

static void assert_connect_tuple(const char *apn, const char *user, const char *pass)
{
    MBIM_SET_CONNECT_T *req = NULL;
    int buflen;
    size_t total;
    char decoded[128];
    uint32_t a_off, a_sz, u_off, u_sz, p_off, p_sz;
    uint32_t a_end, u_end, p_end;

    mbim_apn = apn;
    mbim_user = user;
    mbim_passwd = pass;

    buflen = mbim_populate_connect_data(&req);
    assert(buflen >= 0);
    assert(req != NULL);
    total = sizeof(MBIM_SET_CONNECT_T) + (size_t)buflen;

    a_off = le32toh(req->AccessStringOffset);
    a_sz = le32toh(req->AccessStringSize);
    u_off = le32toh(req->UserNameOffset);
    u_sz = le32toh(req->UserNameSize);
    p_off = le32toh(req->PasswordOffset);
    p_sz = le32toh(req->PasswordSize);

    a_end = a_off + a_sz;
    u_end = u_off + u_sz;
    p_end = p_off + p_sz;

    assert(a_off >= sizeof(MBIM_SET_CONNECT_T) && a_end <= total);
    assert(u_off >= sizeof(MBIM_SET_CONNECT_T) && u_end <= total);
    assert(p_off >= sizeof(MBIM_SET_CONNECT_T) && p_end <= total);
    assert((a_off % 4) == 0 && (u_off % 4) == 0 && (p_off % 4) == 0);
    assert(a_end <= u_off);
    assert(u_end <= p_off);

    memset(decoded, 0, sizeof(decoded));
    wchar2char((const char *)req + a_off, a_sz, decoded, sizeof(decoded));
    assert(strcmp(decoded, apn) == 0);

    memset(decoded, 0, sizeof(decoded));
    wchar2char((const char *)req + u_off, u_sz, decoded, sizeof(decoded));
    assert(strcmp(decoded, user) == 0);

    memset(decoded, 0, sizeof(decoded));
    wchar2char((const char *)req + p_off, p_sz, decoded, sizeof(decoded));
    assert(strcmp(decoded, pass) == 0);

    free(req);
}

int main(void)
{
    char tmpdir[] = "/tmp/mbim-apn-test-XXXXXX";
    char json_path[256];
    FILE *fp;
    PROFILE_T prof;

    /* 1. Verify UTF-16LE buffer offsets and alignment (no overlap/truncation). */
    assert_connect_tuple("ctnet", "ctnet@mycdma.cn", "vnet.mobi");
    assert_connect_tuple("mobile.o2.co.uk", "o2web", "password");

    /* 2. Verify GetAPNConfig() 3-digit MNC MVNO priority and auth=2 default. */
    assert(mkdtemp(tmpdir) != NULL);
    snprintf(json_path, sizeof(json_path), "%s/apns.json", tmpdir);
    fp = fopen(json_path, "w");
    assert(fp != NULL);
    fputs("{\"apns\":{\"apn\":["
          "{\"_mcc\":\"206\",\"_mnc\":\"01\",\"_apn\":\"mno2.apn\",\"_type\":\"default\"},"
          "{\"_mcc\":\"206\",\"_mnc\":\"018\",\"_apn\":\"mvno3.apn\",\"_type\":\"default\",\"_mvno_type\":\"spn\",\"_user\":\"mvno\",\"_password\":\"pw\"}"
          "]}}\n", fp);
    assert(fclose(fp) == 0);

    mbim_fd = 999;
    s_tid_reader = pthread_self();

    memset(&prof, 0, sizeof(prof));
    g_fake_imsi = "206018123456789";
    assert(GetAPNConfig(&prof, json_path) == 0);
    assert(prof.apn && strcmp(prof.apn, "mvno3.apn") == 0);
    assert(prof.user && strcmp(prof.user, "mvno") == 0);
    assert(prof.password && strcmp(prof.password, "pw") == 0);
    assert(prof.auth == 2);
    free((void *)prof.apn);
    free((void *)prof.user);
    free((void *)prof.password);

    /* 3. Short IMSI and missing/empty JSON must return -1. */
    memset(&prof, 0, sizeof(prof));
    g_fake_imsi = "4600";
    assert(GetAPNConfig(&prof, json_path) == -1);

    g_fake_imsi = "206018123456789";
    assert(GetAPNConfig(&prof, "/nonexistent/apns.json") == -1);

    fp = fopen(json_path, "w");
    assert(fp != NULL);
    assert(fclose(fp) == 0);
    assert(GetAPNConfig(&prof, json_path) == -1);

    unlink(json_path);
    rmdir(tmpdir);
    puts("PASS: mbim connect buffer offsets, 3-digit MNC priority, auth=2 default, and bounds guards");
    return 0;
}
