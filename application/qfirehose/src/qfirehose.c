/*
    Copyright 2023 Quectel Wireless Solutions Co.,Ltd

    Quectel hereby grants customers of Quectel a license to use, modify,
    distribute and publish the Software in binary form provided that
    customers shall have no right to reverse engineer, reverse assemble,
    decompile or reduce to source code form any portion of the Software.
    Under no circumstances may customers modify, demonstrate, use, deliver
    or disclose any portion of the Software in source code form.
*/

#include <getopt.h>
#include <grp.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <pwd.h>
#ifdef USE_IPC_MSG
#include <sys/msg.h>
#include <sys/ipc.h>
#endif

#include "usb_linux.h"
#include "md5.h"

/*
[PATCH 3.10 27/54] usb: xhci: Add support for URB_ZERO_PACKET to bulk/sg transfers
https://www.spinics.net/lists/kernel/msg2100618.html

commit 4758dcd19a7d9ba9610b38fecb93f65f56f86346
Author: Reyad Attiyat <reyad.attiyat@gmail.com>
Date:   Thu Aug 6 19:23:58 2015 +0300

    usb: xhci: Add support for URB_ZERO_PACKET to bulk/sg transfers

    This commit checks for the URB_ZERO_PACKET flag and creates an extra
    zero-length td if the urb transfer length is a multiple of the endpoint's
    max packet length.
*/
unsigned qusb_zlp_mode = 1; // MT7621 donot support USB ZERO PACKET
unsigned q_erase_all_before_download = 0;
unsigned q_module_packet_sign = 0;
unsigned int g_from_ecm_to_rndis = 0;
const char *q_device_type = "nand"; // nand/emmc/ufs
int sahara_main(const char *firehose_dir, const char *firehose_mbn, void *usb_handle, int edl_mode_05c69008);
int firehose_main(const char *firehose_dir, void *usb_handle, unsigned qusb_zlp_mode);
int stream_download(const char *firehose_dir, void *usb_handle, unsigned qusb_zlp_mode);
int retrieve_soft_revision(void *usb_handle, uint8_t *mobile_software_revision, unsigned length);
int usb2tcp_main(const void *usb_handle, int tcp_port, unsigned qusb_zlp_mode);
int ql_capture_usbmon_log(const char *usbmon_logfile);
void ql_stop_usbmon_log();

// process vals
static long long all_bytes_to_transfer = 0; // need transfered
static long long transfer_bytes = 0;        // transfered bytes;

char firehose_zip_name[128] = {0};
char firehose_unzip_full_dir[384] = {0};
file_name_backup file_name_b;
int is_upgrade_fimeware_zip_7z = 0;
int is_firehose_zip_7z_name_exit = 0;
int is_upgrade_fimeware_only_zip = 0;
int g_is_module_adb_entry_edl = 0;

int g_is2mdn_path = 0;

static char **g_archive_members = NULL;
static size_t g_archive_member_count = 0;
static size_t g_archive_member_cap = 0;
static int g_has_root_md5 = 0;
static char g_detected_wrapper[128] = {0};
static char g_extract_root[64] = {0};
static int g_extract_atexit_registered = 0;

static void qfirehose_rm_rf(const char *path)
{
    struct stat st;
    DIR *dir;
    struct dirent *ent;
    char child[1024];

    if (!path || !path[0])
        return;
    if (lstat(path, &st) != 0)
        return;
    if (!S_ISDIR(st.st_mode))
    {
        unlink(path);
        return;
    }
    dir = opendir(path);
    if (dir)
    {
        while ((ent = readdir(dir)) != NULL)
        {
            int n;
            if (strcmp(ent->d_name, ".") == 0 || strcmp(ent->d_name, "..") == 0)
                continue;
            n = snprintf(child, sizeof(child), "%s/%s", path, ent->d_name);
            if (n > 0 && (size_t)n < sizeof(child))
                qfirehose_rm_rf(child);
        }
        closedir(dir);
    }
    rmdir(path);
}

static void qfirehose_cleanup_extract_root(void)
{
    if (g_extract_root[0])
    {
        qfirehose_rm_rf(g_extract_root);
        g_extract_root[0] = '\0';
    }
}

const char *qfirehose_get_extract_root(void)
{
    if (!g_extract_root[0])
    {
        strcpy(g_extract_root, "/tmp/qfirehose.XXXXXX");
        if (!mkdtemp(g_extract_root))
        {
            g_extract_root[0] = '\0';
            return NULL;
        }
        (void)chmod(g_extract_root, 0700);
        if (!g_extract_atexit_registered)
        {
            atexit(qfirehose_cleanup_extract_root);
            g_extract_atexit_registered = 1;
        }
    }
    return g_extract_root;
}

static void qfirehose_reset_archive_members(void)
{
    size_t i;
    for (i = 0; i < g_archive_member_count; i++)
        free(g_archive_members[i]);
    free(g_archive_members);
    g_archive_members = NULL;
    g_archive_member_count = 0;
    g_archive_member_cap = 0;
    g_has_root_md5 = 0;
    g_detected_wrapper[0] = '\0';
}

static int qfirehose_record_archive_member(const char *member_path)
{
    const char *raw = member_path;
    const char *norm = member_path;
    char *copy;
    char **grown;
    size_t new_cap;

    if (!norm || !norm[0])
        return -1;
    while (norm[0] == '.' && norm[1] == '/')
        norm += 2;
    if (!norm[0])
        return -1;
    if (g_archive_member_count == g_archive_member_cap)
    {
        new_cap = g_archive_member_cap ? g_archive_member_cap * 2 : 256;
        grown = realloc(g_archive_members, new_cap * sizeof(*grown));
        if (!grown)
            return -1;
        g_archive_members = grown;
        g_archive_member_cap = new_cap;
    }
    copy = strdup(raw);
    if (!copy)
        return -1;
    g_archive_members[g_archive_member_count++] = copy;
    return 0;
}

static const char *qfirehose_find_archive_member(const char *member_path)
{
    const char *norm = member_path;
    size_t i;

    if (!norm || !norm[0])
        return NULL;
    while (norm[0] == '.' && norm[1] == '/')
        norm += 2;
    for (i = 0; i < g_archive_member_count; i++)
    {
        const char *stored = g_archive_members[i];
        while (stored[0] == '.' && stored[1] == '/')
            stored += 2;
        if (strcmp(stored, norm) == 0)
            return g_archive_members[i];
    }
    return NULL;
}

int qfirehose_archive_has_member(const char *member_path)
{
    return qfirehose_find_archive_member(member_path) != NULL;
}

int qfirehose_is_safe_archive_member(const char *path)
{
    const char *p, *seg;
    size_t len;

    if (!path || !path[0])
        return 0;
    len = strlen(path);
    if (len >= 240)
        return 0;
    if (path[0] == '/' || path[0] == '\\' || path[0] == '-' || path[0] == '@')
        return 0;
    if (isalpha((unsigned char)path[0]) && path[1] == ':')
        return 0;
    if (path[len - 1] == '/')
        return 0;

    for (p = path; *p; p++)
    {
        unsigned char c = (unsigned char)*p;
        if (c < 0x20 || c == 0x7f || c == '\\' || c == '*' || c == '?' || c == '[' || c == ']' || c == ':')
            return 0;
    }

    seg = path;
    while (*seg)
    {
        const char *slash = strchr(seg, '/');
        size_t slen = slash ? (size_t)(slash - seg) : strlen(seg);
        if (slen == 2 && seg[0] == '.' && seg[1] == '.')
            return 0;
        if (!slash)
            break;
        seg = slash + 1;
    }
    return 1;
}

static void qfirehose_redirect_devnull(int fd)
{
    int devnull = open("/dev/null", O_WRONLY);
    if (devnull >= 0)
    {
        dup2(devnull, fd);
        close(devnull);
    }
}

int qfirehose_run_cmd_argv(char *const argv[])
{
    pid_t pid, w;
    int status = 0;

    if (!argv || !argv[0])
        return -1;
    pid = fork();
    if (pid < 0)
        return -1;
    if (pid == 0)
    {
        qfirehose_redirect_devnull(STDOUT_FILENO);
        qfirehose_redirect_devnull(STDERR_FILENO);
        execvp(argv[0], argv);
        _exit(127);
    }
    do
    {
        w = waitpid(pid, &status, 0);
    } while (w < 0 && errno == EINTR);
    if (w != pid || !WIFEXITED(status) || WEXITSTATUS(status) != 0)
        return -1;
    return 0;
}

FILE *qfirehose_popen_argv(char *const argv[], pid_t *child_pid)
{
    int pfd[2];
    pid_t pid;
    FILE *fp;

    if (!argv || !argv[0] || !child_pid)
        return NULL;
    *child_pid = -1;
    if (pipe(pfd) < 0)
        return NULL;
    pid = fork();
    if (pid < 0)
    {
        close(pfd[0]);
        close(pfd[1]);
        return NULL;
    }
    if (pid == 0)
    {
        dup2(pfd[1], STDOUT_FILENO);
        close(pfd[0]);
        close(pfd[1]);
        qfirehose_redirect_devnull(STDERR_FILENO);
        execvp(argv[0], argv);
        _exit(127);
    }
    close(pfd[1]);
    fcntl(pfd[0], F_SETFD, FD_CLOEXEC);
    fp = fdopen(pfd[0], "r");
    if (!fp)
    {
        int status = 0;
        close(pfd[0]);
        while (waitpid(pid, &status, 0) < 0 && errno == EINTR)
            ;
        return NULL;
    }
    *child_pid = pid;
    return fp;
}

int qfirehose_pclose_argv(FILE *fp, pid_t child_pid)
{
    int status = 0;
    pid_t w;

    if (fp)
        fclose(fp);
    if (child_pid <= 0)
        return -1;
    do
    {
        w = waitpid(child_pid, &status, 0);
    } while (w < 0 && errno == EINTR);
    if (w != child_pid || !WIFEXITED(status) || WEXITSTATUS(status) != 0)
        return -1;
    return 0;
}

static int qfirehose_verify_extracted_path(const char *root, const char *member_path)
{
    char full[512];
    char cur[512];
    const char *seg = member_path;
    struct stat st;
    int n;

    if (!root || !root[0] || !member_path || !member_path[0])
        return -1;
    n = snprintf(cur, sizeof(cur), "%s", root);
    if (n < 0 || (size_t)n >= sizeof(cur))
        return -1;
    while (*seg)
    {
        const char *slash = strchr(seg, '/');
        size_t slen = slash ? (size_t)(slash - seg) : strlen(seg);
        if (slen == 0 || (slen == 1 && seg[0] == '.'))
        {
            if (!slash)
                break;
            seg = slash + 1;
            continue;
        }
        n = snprintf(full, sizeof(full), "%s/%.*s", cur, (int)slen, seg);
        if (n < 0 || (size_t)n >= sizeof(full))
            return -1;
        if (lstat(full, &st) != 0)
            return -1;
        if (slash)
        {
            if (!S_ISDIR(st.st_mode))
            {
                dbg_time("%s non-directory parent rejected: %s\n", __func__, full);
                return -1;
            }
        }
        else
        {
            if (!S_ISREG(st.st_mode))
            {
                dbg_time("%s non-regular extracted file rejected: %s\n", __func__, full);
                unlink(full);
                return -1;
            }
        }
        memcpy(cur, full, (size_t)n + 1);
        if (!slash)
            break;
        seg = slash + 1;
    }
    return 0;
}

static int qfirehose_has_zip_glob(const char *path)
{
    return (path && strpbrk(path, "*?[]") != NULL);
}

int qfirehose_extract_archive_member(const char *archive_path, const char *member_path)
{
    const char *root;
    char pattern[512];
    char oarg[96];
    int n, rc;

    if (!archive_path || !archive_path[0] || archive_path[0] == '-' || archive_path[0] == '@')
    {
        dbg_time("%s invalid archive path\n", __func__);
        return -1;
    }
    if (is_upgrade_fimeware_only_zip && qfirehose_has_zip_glob(archive_path))
    {
        dbg_time("%s archive path contains wildcard chars: %s\n", __func__, archive_path);
        return -1;
    }
    if (!qfirehose_is_safe_archive_member(member_path))
    {
        dbg_time("%s unsafe archive member rejected: %s\n", __func__, member_path ? member_path : "(null)");
        return -1;
    }
    const char *raw_member = qfirehose_find_archive_member(member_path);
    if (!raw_member)
    {
        dbg_time("%s member not in archive index: %s\n", __func__, member_path);
        return -1;
    }
    root = qfirehose_get_extract_root();
    if (!root)
    {
        dbg_time("%s failed to create private extraction directory\n", __func__);
        return -1;
    }

    n = snprintf(pattern, sizeof(pattern), "%s", raw_member);
    if (n < 0 || (size_t)n >= sizeof(pattern))
        return -1;

    if (is_upgrade_fimeware_only_zip)
    {
        char *argv[] = {"unzip", "-o", "-q", "-d", (char *)root, (char *)archive_path, pattern, NULL};
        rc = qfirehose_run_cmd_argv(argv);
    }
    else
    {
        n = snprintf(oarg, sizeof(oarg), "-o%s", root);
        if (n < 0 || (size_t)n >= sizeof(oarg))
            return -1;
        {
            char *argv[] = {"7z", "x", "-y", oarg, "--", (char *)archive_path, pattern, NULL};
            rc = qfirehose_run_cmd_argv(argv);
        }
    }
    if (rc != 0)
        return -1;
    return qfirehose_verify_extracted_path(root, member_path);
}

int qfirehose_read_line(FILE *fp, char *buf, size_t buf_size, int *truncated)
{
    size_t len;

    if (!fp || !buf || buf_size < 2)
        return 0;
    if (truncated)
        *truncated = 0;
    if (!fgets(buf, (int)buf_size, fp))
        return 0;
    if (strchr(buf, '\n') == NULL && !feof(fp))
    {
        int ch;
        if (truncated)
            *truncated = 1;
        while ((ch = fgetc(fp)) != EOF && ch != '\n')
            ;
    }
    len = strlen(buf);
    while (len > 0 && (buf[len - 1] == '\r' || buf[len - 1] == '\n'))
        buf[--len] = '\0';
    return 1;
}

static int qfirehose_is_posix_mode10(const char *s)
{
    int i;

    if (!s)
        return 0;
    if (strchr("dlcbps?-", s[0]) == NULL || s[0] == '\0')
        return 0;
    for (i = 1; i < 10; i++)
    {
        if (s[i] == '\0' || strchr("rwxstST-", s[i]) == NULL)
            return 0;
    }
    return 1;
}

static void qfirehose_parse_7z_attrs(const char *val, int *is_dir, int *is_symlink)
{
    const char *p;
    const char *mode_pos = NULL;
    const char *end;

    if (!val)
        return;
    for (p = val; *p != '\0'; p++)
    {
        if ((p == val || p[-1] == ' ' || p[-1] == '_') &&
            qfirehose_is_posix_mode10(p) &&
            (p[10] == '\0' || p[10] == ' '))
        {
            mode_pos = p;
            if (is_dir && p[0] == 'd')
                *is_dir = 1;
            if (is_symlink && p[0] == 'l')
                *is_symlink = 1;
            break;
        }
    }
    end = mode_pos ? mode_pos : (val + strlen(val));
    for (p = val; p < end; p++)
    {
        if (is_dir && *p == 'D')
            *is_dir = 1;
        if (is_symlink && *p == 'L')
            *is_symlink = 1;
    }
}

static int qfirehose_is_dos_mode7(const char *s)
{
    if (!s)
        return 0;
    return (strchr("-dV", s[0]) != NULL && s[0] != '\0' &&
            s[1] == 'r' &&
            (s[2] == 'w' || s[2] == '-') &&
            (s[3] == 'x' || s[3] == '-') &&
            (s[4] == 'a' || s[4] == '-') &&
            (s[5] == 'h' || s[5] == '-') &&
            (s[6] == 's' || s[6] == '-'));
}

static int qfirehose_parse_zipinfo_line(const char *line, char *out, size_t out_size,
                                        int *is_dir, int *is_symlink)
{
    const char *p = line;
    const char *tok_start = NULL;
    size_t tok_len = 0, out_len;
    int field, mode_len = 0;

    if (!line || !out || out_size == 0)
        return 0;
    out[0] = '\0';
    if (is_dir)
        *is_dir = 0;
    if (is_symlink)
        *is_symlink = 0;
    if (qfirehose_is_posix_mode10(line) && line[10] == ' ')
        mode_len = 10;
    else if (qfirehose_is_dos_mode7(line) && line[7] == ' ')
        mode_len = 7;
    else
        return 0;

    if (is_dir && (line[0] == 'd' || (mode_len == 7 && line[0] == 'V')))
        *is_dir = 1;
    if (is_symlink && mode_len == 10 && line[0] == 'l')
        *is_symlink = 1;

    /* unzip -Z -s: mode ver os size type meth date time <name> */
    for (field = 0; field < 8; field++)
    {
        while (*p && isspace((unsigned char)*p))
            p++;
        if (!*p)
            return 0;
        tok_start = p;
        while (*p && !isspace((unsigned char)*p))
            p++;
        tok_len = (size_t)(p - tok_start);
    }
    if (tok_len != 5 ||
        !isdigit((unsigned char)tok_start[0]) || !isdigit((unsigned char)tok_start[1]) ||
        tok_start[2] != ':' ||
        !isdigit((unsigned char)tok_start[3]) || !isdigit((unsigned char)tok_start[4]))
        return 0;
    if (*p != ' ')
        return 0;
    p++;
    if (!*p)
        return 0;
    out_len = strlen(p);
    if (out_len >= out_size)
        return 0;
    memcpy(out, p, out_len + 1);
    if (is_dir && out_len > 0 && out[out_len - 1] == '/')
        *is_dir = 1;
    return 1;
}

static int qfirehose_parse_unzip_l_line(const char *line, char *out, size_t out_size)
{
    const char *p = line;
    const char *tok;
    size_t tlen, out_len;
    int sep;

    if (!line || !out || out_size == 0)
        return 0;
    out[0] = '\0';
    while (*p && isspace((unsigned char)*p))
        p++;
    /* size (all digits) */
    tok = p;
    while (*p && isdigit((unsigned char)*p))
        p++;
    if (p == tok || !isspace((unsigned char)*p))
        return 0;
    while (*p && isspace((unsigned char)*p))
        p++;
    /* date: MM-DD-YY, YYYY-MM-DD, or BusyBox MM-DD-YYYY */
    tok = p;
    while (*p && !isspace((unsigned char)*p))
        p++;
    tlen = (size_t)(p - tok);
    if (!((tlen == 8 && isdigit((unsigned char)tok[0]) && isdigit((unsigned char)tok[1]) &&
           tok[2] == '-' && isdigit((unsigned char)tok[3]) && isdigit((unsigned char)tok[4]) &&
           tok[5] == '-' && isdigit((unsigned char)tok[6]) && isdigit((unsigned char)tok[7])) ||
          (tlen == 10 && isdigit((unsigned char)tok[0]) && isdigit((unsigned char)tok[1]) &&
           isdigit((unsigned char)tok[2]) && isdigit((unsigned char)tok[3]) && tok[4] == '-' &&
           isdigit((unsigned char)tok[5]) && isdigit((unsigned char)tok[6]) && tok[7] == '-' &&
           isdigit((unsigned char)tok[8]) && isdigit((unsigned char)tok[9])) ||
          (tlen == 10 && isdigit((unsigned char)tok[0]) && isdigit((unsigned char)tok[1]) &&
           tok[2] == '-' && isdigit((unsigned char)tok[3]) && isdigit((unsigned char)tok[4]) &&
           tok[5] == '-' && isdigit((unsigned char)tok[6]) && isdigit((unsigned char)tok[7]) &&
           isdigit((unsigned char)tok[8]) && isdigit((unsigned char)tok[9]))))
        return 0;
    if (!isspace((unsigned char)*p))
        return 0;
    while (*p && isspace((unsigned char)*p))
        p++;
    /* time: HH:MM */
    tok = p;
    while (*p && !isspace((unsigned char)*p))
        p++;
    if ((size_t)(p - tok) != 5 ||
        !isdigit((unsigned char)tok[0]) || !isdigit((unsigned char)tok[1]) ||
        tok[2] != ':' ||
        !isdigit((unsigned char)tok[3]) || !isdigit((unsigned char)tok[4]))
        return 0;
    /* Info-ZIP and BusyBox separate Time and Name with exactly 3 spaces */
    if (*p != ' ')
        return 0;
    for (sep = 0; sep < 3 && *p == ' '; sep++)
        p++;
    if (!*p)
        return 0;
    out_len = strlen(p);
    if (out_len == 0 || out_len >= out_size || p[out_len - 1] == '/')
        return 0;
    memcpy(out, p, out_len + 1);
    return 1;
}

static int qfirehose_process_listing_member(const char *member, int *file_name_count, int *overflow)
{
    const char *norm = member;
    const char *bname;
    const char *slash;
    size_t bname_len;
    int matched = 0;
    int max_entries = (int)(sizeof(file_name_b.file_backup_c) / sizeof(file_name_b.file_backup_c[0]));

    if (!qfirehose_is_safe_archive_member(member))
        return 0;
    while (norm[0] == '.' && norm[1] == '/')
        norm += 2;
    if (!qfirehose_is_safe_archive_member(norm))
        return 0;
    if (qfirehose_record_archive_member(member) != 0)
    {
        dbg_time("out of memory recording archive member: %s\n", member);
        return -1;
    }

    if (strcmp(norm, "md5.txt") == 0)
        g_has_root_md5 = 1;
    slash = strchr(norm, '/');
    if (slash && strcmp(slash + 1, "md5.txt") == 0 && !g_detected_wrapper[0])
    {
        size_t wlen = (size_t)(slash - norm);
        if (wlen > 0 && wlen < sizeof(g_detected_wrapper))
        {
            memcpy(g_detected_wrapper, norm, wlen);
            g_detected_wrapper[wlen] = '\0';
        }
    }

    if (firehose_zip_name[0] != '\0')
    {
        size_t zlen = strlen(firehose_zip_name);
        if (strncmp(norm, firehose_zip_name, zlen) == 0 && norm[zlen] == '/')
        {
            is_firehose_zip_7z_name_exit = 1;
            matched = 1;
        }
    }
    if (!matched &&
        (strcmp(norm, "contents.xml") == 0 || strcmp(norm, "md5.txt") == 0 ||
         strncmp(norm, "update/", 7) == 0 ||
         strstr(norm, "/contents.xml") != NULL || strstr(norm, "/md5.txt") != NULL ||
         strstr(norm, "/update/") != NULL))
    {
        matched = 1;
    }

    if (!matched)
        return 0;
    if (*file_name_count >= max_entries)
    {
        dbg_time("archive matched file count exceeds limit (%d): %s\n", max_entries, member);
        *overflow = 1;
        return 0;
    }

    bname = strrchr(member, '/');
    bname = bname ? bname + 1 : member;
    bname_len = strlen(bname);
    if (!bname_len || bname_len >= sizeof(file_name_b.file_backup_c[*file_name_count].zip_file_name_backup))
        return 0;

    snprintf(file_name_b.file_backup_c[*file_name_count].zip_file_dir_backup,
             sizeof(file_name_b.file_backup_c[*file_name_count].zip_file_dir_backup), "%s", member);
    memcpy(file_name_b.file_backup_c[*file_name_count].zip_file_name_backup, bname, bname_len + 1);
    (*file_name_count)++;
    file_name_b.file_name_count = *file_name_count;
    return 0;
}

typedef struct {
    int in_entries;
    char path[256];
    int path_too_long;
    int is_dir;
    int is_symlink;
} qfirehose_slt_state;

static int qfirehose_slt_flush(qfirehose_slt_state *st, int *file_name_count, int *overflow)
{
    int rc = 0;

    if (st->path[0] && !st->path_too_long)
    {
        if (st->is_dir)
        {
            /* skip directory entries */
        }
        else if (st->is_symlink)
        {
            dbg_time("rejecting symlink entry in archive: %s\n", st->path);
        }
        else
        {
            rc = qfirehose_process_listing_member(st->path, file_name_count, overflow);
        }
    }
    st->path[0] = '\0';
    st->path_too_long = 0;
    st->is_dir = 0;
    st->is_symlink = 0;
    return rc;
}

int switch_to_edl_mode(void *usb_handle)
{
    // DIAG commands used to switch the Qualcomm devices to EDL (Emergency download mode)
    unsigned char edl_cmd[] = {0x4b, 0x65, 0x01, 0x00, 0x54, 0x0f, 0x7e};
    // unsigned char edl_cmd[] = {0x3a, 0xa1, 0x6e, 0x7e}; //DL (download mode)
    unsigned char *pbuf = malloc(512);
    if (pbuf == NULL)
    {
        return 0;
    }

    int rx_len;
    int rx_count = 0;

    do
    {
        rx_len = qusb_noblock_read(usb_handle, pbuf, 512, 0, 1000);
        if (rx_count++ > 100) break;
    } while (rx_len > 0);

    dbg_time("switch to 'Emergency download mode'\n");
    rx_len = qusb_noblock_write(usb_handle, edl_cmd, sizeof(edl_cmd), sizeof(edl_cmd), 3000, 0);
    if (rx_len < 0) return 0;

    rx_count = 0;

    do
    {
        rx_len = qusb_noblock_read(usb_handle, pbuf, 512, 0, 3000);
        if (rx_len == sizeof(edl_cmd) && memcmp(pbuf, edl_cmd, sizeof(edl_cmd)) == 0)
        {
            dbg_time("successful, wait module reboot\n");
            safe_free(pbuf);
            return 1;
        }

        if (rx_count++ > 50) break;

    } while (rx_len > 0);

    safe_free(pbuf);
    return 0;
}

int switch_to_edl_mode_in_adb_way()
{
    printf("entry switch_to_edl_mode_in_adb_way \r\n");
    int res = -1;
    char *power_argv[] = {"adb", "shell", "lxc-power1", "adb", "host", NULL};
    char *reboot_argv[] = {"adb", "reboot", "edl", NULL};
    res = qfirehose_run_cmd_argv(power_argv);

    printf("send lxc power1 success res=[%d] \r\n", res);
    sleep(20);
    res = qfirehose_run_cmd_argv(reboot_argv);
    // if (res == 127)
    // {
    //     printf("call /bin/sh return error \r\n");
    //     return res;
    // }
    // else if (res == -1)
    // {
    //     printf("just return: error \r\n");
    //     return res;
    // }
    // else if (res == 0)
    // {
    //     printf("no child pid create: error \r\n");
    //     return res;
    // }

    printf("send reboot edl success res=[%d] \r\n", res);
    return 0;
}

static void usage(int status, const char *program_name)
{
    if (status != EXIT_SUCCESS)
    {
        printf("Try '%s --help' for more information.\n", program_name);
    }
    else
    {
        dbg_time("Upgrade Quectel's modules with Qualcomm's firehose protocol.\n");
        dbg_time("Usage: %s [options...]\n", program_name);
        dbg_time("    -f [package_dir]               Upgrade package directory path\n");
        dbg_time("    -p [/dev/ttyUSBx]              Diagnose port, will auto-detect if not "
                 "specified\n");
        dbg_time("    -s [/sys/bus/usb/devices/xx]   When multiple modules exist on the board, use "
                 "-s specify which module you want to upgrade\n");
        dbg_time("    -l [dir_name]                  Sync log into a file(will create "
                 "qfirehose_timestamp.log)\n");
        dbg_time("    -u [usbmon_log]                Catch usbmon log and save to file (need "
                 "debugfs and usbmon driver)\n");
        dbg_time("    -n                             Skip MD5 check\n");
        dbg_time("    -d                             Device Type, default nand, support emmc/ufs\n");
        dbg_time("    -v                             For AG215S-GLR signed firmware packages\n");
    }
    exit(status);
}

/*
1. enum dir, fix up dirhose_dir
2. md5 examine
3. furture
*/
static char *find_firehose_mbn(char **firehose_dir, size_t size)
{
    char *firehose_mbn = NULL;

    if (is_upgrade_fimeware_zip_7z)
    {
        int i;
        char file_name_prog[128] = {0};
        char file_name_prog_dir[256] = {0};

        firehose_mbn = (char *)calloc(1, 256);
        if (firehose_mbn == NULL)
        {
            return NULL;
        }

        for (i = 0; i < file_name_b.file_name_count; i++)
        {
            if ((strstr(file_name_b.file_backup_c[i].zip_file_name_backup, "prog_nand_firehose_") && strstr(file_name_b.file_backup_c[i].zip_file_name_backup, ".mbn")) ||
                (strstr(file_name_b.file_backup_c[i].zip_file_name_backup, "prog_emmc_firehose_") && strstr(file_name_b.file_backup_c[i].zip_file_name_backup, ".mbn")) ||
                (strstr(file_name_b.file_backup_c[i].zip_file_name_backup, "prog_firehose_") && strstr(file_name_b.file_backup_c[i].zip_file_name_backup, ".mbn")) ||
                (strstr(file_name_b.file_backup_c[i].zip_file_name_backup, "prog_firehose_") && strstr(file_name_b.file_backup_c[i].zip_file_name_backup, ".elf")) ||
                (strstr(file_name_b.file_backup_c[i].zip_file_name_backup, "firehose-prog") && strstr(file_name_b.file_backup_c[i].zip_file_name_backup, ".mbn")) ||
                (strstr(file_name_b.file_backup_c[i].zip_file_name_backup, "prog_") && strstr(file_name_b.file_backup_c[i].zip_file_name_backup, ".mbn")) ||
                (strstr(file_name_b.file_backup_c[i].zip_file_name_backup, "xbl_s_devprg_Qcm8550_ns") && strstr(file_name_b.file_backup_c[i].zip_file_name_backup, ".melf")) ||
                (strstr(file_name_b.file_backup_c[i].zip_file_name_backup, "xbl_s_devprg_ns_SA52X") && strstr(file_name_b.file_backup_c[i].zip_file_name_backup, ".melf")))
            {
                printf("file_name_b.file_backup_c[i].zip_file_name_backup:%s\n", file_name_b.file_backup_c[i].zip_file_name_backup);
                printf("file_name_b.file_backup_c[i].zip_file_dir_backup:%s\n", file_name_b.file_backup_c[i].zip_file_dir_backup);

                if (strstr(file_name_b.file_backup_c[i].zip_file_dir_backup, "update/firehose"))
                {
                    snprintf(file_name_prog, sizeof(file_name_prog), "%s", file_name_b.file_backup_c[i].zip_file_name_backup);
                    snprintf(file_name_prog_dir, sizeof(file_name_prog_dir), "%s", file_name_b.file_backup_c[i].zip_file_dir_backup);
                    break;
                }
            }
        }

        if (file_name_prog[0] != '\0')
        {
            if (qfirehose_extract_archive_member(*firehose_dir, file_name_prog_dir) != 0)
            {
                dbg_time("%s extract failed for %s\n", __func__, file_name_prog_dir);
                safe_free(firehose_mbn);
                return NULL;
            }
            usleep(1000);

            snprintf(firehose_mbn, 256, "%s", file_name_prog_dir);
        }
        else
        {
            safe_free(firehose_mbn);
            return NULL;
        }
    }
    else
    {
        if (strstr(*firehose_dir, "/update/firehose") == NULL)
        {
            size_t len = strlen(*firehose_dir);

            if (size > len + 1)
                strncat(*firehose_dir, "/update/firehose", size - len - 1);
            if (access(*firehose_dir, R_OK))
            {
                (*firehose_dir)[len] = '\0'; // for smart module
            }
        }

        if (access(*firehose_dir, R_OK))
        {
            dbg_time("%s access(%s fail), errno: %d (%s)\n", __func__, *firehose_dir, errno, strerror(errno));
            return NULL;
        }

        if (!qfile_find_file(*firehose_dir, "prog_nand_firehose_", ".mbn", &firehose_mbn) && !qfile_find_file(*firehose_dir, "prog_emmc_firehose_", ".mbn", &firehose_mbn) &&
            !qfile_find_file(*firehose_dir, "prog_firehose_", ".mbn", &firehose_mbn) && !qfile_find_file(*firehose_dir, "prog_firehose_", ".elf", &firehose_mbn) &&
            !qfile_find_file(*firehose_dir, "firehose-prog", ".mbn", &firehose_mbn) && !qfile_find_file(*firehose_dir, "prog_", ".mbn", &firehose_mbn) &&
            !qfile_find_file(*firehose_dir, "xbl_s_devprg_Qcm8550_ns", ".melf",
                             &firehose_mbn) // smart  SA885GAPNA
            && !qfile_find_file(*firehose_dir, "xbl_s_devprg_ns_SA52X", ".melf",
                                &firehose_mbn) // AG590ECNABR01A01M8G_OCPU_01.001.01
        )
        {
            dbg_time("%s fail to find firehose mbn file in %s\n", __func__, *firehose_dir);
            safe_free(firehose_mbn);
            return NULL;
        }
    }

    dbg_time("%s %s\n", __func__, firehose_mbn);
    return firehose_mbn;
}

#if 0
static int detect_and_judge_module_version(void *usb_handle) {
    static uint8_t version[64] = {'\0'};

    if (usb_handle && version[0] == '\0') {
        retrieve_soft_revision(usb_handle, version, sizeof(version));
        if (version[0]) {
            size_t i = 0;
            size_t length = strlen((const char *)version) - strlen("R00A00");
            dbg_time("old software version: %s\n", version);
            for (i = 0; i < length; i++) {
                if (version[i] == 'R' && isdigit(version[i+1]) &&  isdigit(version[i+2])
                    && version[i+3] == 'A'  && isdigit(version[i+4]) &&  isdigit(version[i+5]))
                {
                    version[i] = '\0';
                    //dbg_time("old hardware version: %s\n", mobile_software_revision);
                    break;
                }
            }
        }
    }

    if (version[0])
        return 0;

    error_return();
}
#endif

FILE *loghandler = NULL;
#ifdef FIREHOSE_ENABLE
int firehose_main_entry(int argc, char *argv[])
#else
int main(int argc, char *argv[])
#endif
{
    int opt;
    int check_hash = 1;
    int retval;
    void *usb_handle = NULL;
    int idVendor = 0, idProduct = 0, interfaceNum = 0;
    int edl_retry = 30; // SDX55 require long time by now 20190412
    double start;

    // char *firehose_mbn = NULL;
    int usb3_speed;
    struct timespec usb3_atime;
    int usb2tcp_port = 0;
    char filename[128] = {'\0'};
    char *usbmon_logfile = NULL;

    char *file_message = malloc(MAX_PATH);
    if (file_message == NULL)
    {
        return -1;
    }

    char *firehose_mbn = malloc(MAX_PATH);
    if (firehose_mbn == NULL)
    {
        safe_free(file_message);
        return -1;
    }

    char *firehose_dir = malloc(MAX_PATH);
    if (firehose_dir == NULL)
    {
        safe_free(file_message);
        safe_free(firehose_mbn);
        return -1;
    }

    char *module_port_name = malloc(MAX_PATH);
    if (module_port_name == NULL)
    {
        safe_free(file_message);
        safe_free(firehose_dir);
        safe_free(file_message);
        safe_free(firehose_mbn);
        return -1;
    }

    char *module_sys_path = malloc(MAX_PATH);
    if (module_sys_path == NULL)
    {
        safe_free(file_message);
        safe_free(module_port_name);
        safe_free(firehose_dir);
        safe_free(file_message);
        safe_free(firehose_mbn);
        return -1;
    }

    memset(firehose_dir, 0, MAX_PATH);
    memset(module_port_name, 0, MAX_PATH);
    memset(module_sys_path, 0, MAX_PATH);

    // firehose_dir[0] = module_port_name[0] = module_sys_path[0] = '\0';

    /* set file priviledge mask 0 */
    umask(0);
    /*build V1.0.8*/
    dbg_time("Version: QFirehose_Linux_Android_V1.4.21\n"); // when release,
                                                            // rename to V1.X
#ifndef __clang__
    dbg_time("Builded: %s %s\n", __DATE__, __TIME__);
#endif

#ifdef ANDROID
    struct passwd *pd;
    pd = getpwuid(getuid());
    dbg_time("------------------\n");
    dbg_time("User:\t %s\n", pd->pw_name);
    struct group *group;
    group = getgrgid(pd->pw_gid);
    dbg_time("Group:\t %s\n", group->gr_name);
    dbg_time("------------------\n");
#if 0 // not all customers need this function
    loghandler = fopen("/data/upgrade.log", "w+");
#endif
    if (loghandler) dbg_time("upgrade log will be sync to /data/upgrade.log\n");
#endif

    optind = 1;
    while (-1 != (opt = getopt(argc, argv, "f:p:z:s:l:u:d:nevhr")))
    {
        switch (opt)
        {
            case 'n': check_hash = 0; break;
            case 'l':
                if (loghandler) fclose(loghandler);
                snprintf(filename, sizeof(filename), "%.80s/qfirehose_%lu.log", optarg, time(NULL));
                loghandler = fopen(filename, "w+");
                if (loghandler) dbg_time("upgrade log will be sync to %s\n", filename);
                break;
            case 'f': {
                snprintf(file_message, MAX_PATH, "%s", optarg);
                if (strstr(file_message, ".mbn") != NULL || strstr(file_message, ".elf") != NULL)
                {
                    char *tmp = strrchr(file_message, '/');
                    g_is2mdn_path = 1;
                    if (tmp)
                    {
                        size_t dir_len = (size_t)(tmp - file_message);
                        if (dir_len >= MAX_PATH)
                            dir_len = MAX_PATH - 1;
                        snprintf(firehose_mbn, MAX_PATH, "%s", tmp + 1);
                        memcpy(firehose_dir, file_message, dir_len);
                        firehose_dir[dir_len] = '\0';
                    }
                    else
                    {
                        snprintf(firehose_mbn, MAX_PATH, "%s", file_message);
                        snprintf(firehose_dir, MAX_PATH, ".");
                    }
                    dbg_time("f pargram: "
                             "g_is2mdn_path=[%d],file_message=[%s],firehose_mbn=[%s],"
                             "firehose_dir=[%s]\n",
                             g_is2mdn_path, file_message, firehose_mbn, firehose_dir);
                    break;
                }
                snprintf(firehose_dir, MAX_PATH, "%s", file_message);
                break;
            }
            case 'p':
                strncpy(module_port_name, optarg, MAX_PATH - 1);
                if (!strcmp(module_port_name, "9008"))
                {
                    usb2tcp_port = atoi(module_port_name);
                    module_port_name[0] = '\0';
                }
                break;
            case 's':
            {
                size_t len = strlen(optarg);
                if (len >= MAX_PATH)
                {
                    safe_free(module_port_name);
                    safe_free(module_sys_path);
                    safe_free(usbmon_logfile);
                    safe_free(firehose_dir);
                    safe_free(file_message);
                    safe_free(firehose_mbn);
                    printf("optarg length is longer than %d\n", MAX_PATH - 1);
                    return -1;
                }
                snprintf(module_sys_path, MAX_PATH, "%s", optarg);
                if (len > 0 && module_sys_path[len - 1] == '/') module_sys_path[len - 1] = '\0';
                break;
            }
            case 'z': qusb_zlp_mode = !!atoi(optarg); break;
            case 'e': q_erase_all_before_download = 1; break;
            case 'u':
                usbmon_logfile = strdup(optarg);
                if (usbmon_logfile == NULL)
                {
                    printf("usbmon_logfile is NULL\n");
                    return -1;
                }
                break;
            case 'd':
                q_device_type = strdup(optarg);
                if (q_device_type == NULL)
                {
                    printf("q_device_type is NULL\n");
                    return -1;
                }
                break;
            case 'v': q_module_packet_sign = 1; break;
            case 'r':
                g_from_ecm_to_rndis = 1;
                printf("will use rndis mode [%d]\r\n", g_from_ecm_to_rndis);
                break;
            case 'h': usage(EXIT_SUCCESS, argv[0]); break;
            default: break;
        }
    }

    if (usbmon_logfile) ql_capture_usbmon_log(usbmon_logfile);

    update_transfer_bytes(0);
    if (usb2tcp_port) goto _usb2tcp_start;

    if (firehose_dir[0] == '\0')
    {
        usage(EXIT_SUCCESS, argv[0]);
        update_transfer_bytes(-1);
        error_return();
    }

    if (access(firehose_dir, R_OK))
    {
        dbg_time("fail to access %s, errno: %d (%s)\n", firehose_dir, errno, strerror(errno));
        update_transfer_bytes(-1);
        safe_free(firehose_dir);
        safe_free(module_port_name);
        safe_free(module_sys_path);
        safe_free(usbmon_logfile);
        safe_free(file_message);
        safe_free(firehose_mbn);
        error_return();
    }

    opt = strlen(firehose_dir);
    if (opt > 0 && firehose_dir[opt - 1] == '/')
    {
        firehose_dir[opt - 1] = '\0';
    }

    char buff[512] = {0};
    int file_name_count = 0;

    {
        size_t dir_len = strlen(firehose_dir);
        int is_zip = (dir_len >= 4 && !strcasecmp(firehose_dir + dir_len - 4, ".zip"));
        int is_7z = (dir_len >= 3 && !strcasecmp(firehose_dir + dir_len - 3, ".7z"));

        if (is_zip || is_7z)
        {
            const char *base;
            size_t base_len, suf_len, copy_len;
            pid_t list_pid = -1;
            FILE *fp;
            char *list_zip_z_argv[] = {"unzip", "-Z", "-s", "--", firehose_dir, NULL};
            char *list_zip_l_argv[] = {"unzip", "-l", "-qq", firehose_dir, NULL};
            char *list_7z_argv[] = {"7z", "l", "-slt", "--", firehose_dir, NULL};
            int list_err = 0;
            int list_overflow = 0;
            int truncated = 0;
            int list_rc = -1;
            qfirehose_slt_state slt;

            if (firehose_dir[0] == '-' || firehose_dir[0] == '@')
            {
                dbg_time("invalid archive path: %s\n", firehose_dir);
                return -1;
            }
            if (is_zip && qfirehose_has_zip_glob(firehose_dir))
            {
                dbg_time("zip archive path contains wildcard chars: %s\n", firehose_dir);
                return -1;
            }
            if (is_zip)
                is_upgrade_fimeware_only_zip = 1;

            memset(&file_name_b, 0, sizeof(file_name_b));
            qfirehose_reset_archive_members();
            atexit(qfirehose_reset_archive_members);
            memset(&slt, 0, sizeof(slt));
            base = strrchr(firehose_dir, '/');
            base = base ? base + 1 : firehose_dir;
            base_len = strlen(base);
            suf_len = is_zip ? 4 : 3;
            if (base_len <= suf_len)
            {
                dbg_time("invalid archive name: %s\n", firehose_dir);
                return -1;
            }
            copy_len = base_len - suf_len;
            if (copy_len >= sizeof(firehose_zip_name))
                copy_len = sizeof(firehose_zip_name) - 1;
            memcpy(firehose_zip_name, base, copy_len);
            firehose_zip_name[copy_len] = '\0';

            dbg_time("firehose_zip_name:%s\n", firehose_zip_name);
            is_upgrade_fimeware_zip_7z = 1;

            if (is_upgrade_fimeware_only_zip)
            {
                fp = qfirehose_popen_argv(list_zip_z_argv, &list_pid);
                if (fp != NULL)
                {
                    while (qfirehose_read_line(fp, buff, sizeof(buff), &truncated))
                    {
                        char member[256];
                        int is_dir = 0, is_symlink = 0;
                        if (truncated)
                            continue;
                        if (!qfirehose_parse_zipinfo_line(buff, member, sizeof(member), &is_dir, &is_symlink))
                            continue;
                        if (is_dir)
                            continue;
                        if (is_symlink)
                        {
                            dbg_time("rejecting symlink entry in archive: %s\n", member);
                            continue;
                        }
                        if (qfirehose_process_listing_member(member, &file_name_count, &list_overflow) != 0)
                            list_err = 1;
                    }
                    list_rc = qfirehose_pclose_argv(fp, list_pid);
                }
                if (list_rc != 0 || g_archive_member_count == 0)
                {
                    memset(&file_name_b, 0, sizeof(file_name_b));
                    qfirehose_reset_archive_members();
                    file_name_count = 0;
                    is_firehose_zip_7z_name_exit = 0;
                    list_err = 0;
                    list_overflow = 0;
                    fp = qfirehose_popen_argv(list_zip_l_argv, &list_pid);
                    if (fp == NULL)
                    {
                        dbg_time("fail to list archive %s\n", firehose_dir);
                        return -1;
                    }
                    while (qfirehose_read_line(fp, buff, sizeof(buff), &truncated))
                    {
                        char member[256];
                        if (truncated)
                            continue;
                        if (!qfirehose_parse_unzip_l_line(buff, member, sizeof(member)))
                            continue;
                        if (qfirehose_process_listing_member(member, &file_name_count, &list_overflow) != 0)
                            list_err = 1;
                    }
                    list_rc = qfirehose_pclose_argv(fp, list_pid);
                }
            }
            else
            {
                fp = qfirehose_popen_argv(list_7z_argv, &list_pid);
                if (fp == NULL)
                {
                    dbg_time("fail to list archive %s\n", firehose_dir);
                    return -1;
                }
                while (qfirehose_read_line(fp, buff, sizeof(buff), &truncated))
                {
                    if (truncated)
                    {
                        if (slt.in_entries && strncmp(buff, "Path = ", 7) == 0)
                        {
                            slt.path[0] = '\0';
                            slt.path_too_long = 1;
                        }
                        else if (slt.in_entries && strncmp(buff, "Symbolic Link = ", 16) == 0)
                        {
                            slt.is_symlink = 1;
                        }
                        continue;
                    }
                    if (!slt.in_entries)
                    {
                        if (strcmp(buff, "----------") == 0)
                            slt.in_entries = 1;
                        continue;
                    }
                    if (buff[0] == '\0')
                    {
                        if (qfirehose_slt_flush(&slt, &file_name_count, &list_overflow) != 0)
                            list_err = 1;
                        continue;
                    }
                    if (strncmp(buff, "Path = ", 7) == 0)
                    {
                        const char *val = buff + 7;
                        size_t vlen = strlen(val);
                        if (vlen >= sizeof(slt.path))
                        {
                            slt.path[0] = '\0';
                            slt.path_too_long = 1;
                        }
                        else
                        {
                            memcpy(slt.path, val, vlen + 1);
                            slt.path_too_long = 0;
                        }
                    }
                    else if (strcmp(buff, "Folder = +") == 0)
                    {
                        slt.is_dir = 1;
                    }
                    else if (strncmp(buff, "Attributes = ", 13) == 0)
                    {
                        qfirehose_parse_7z_attrs(buff + 13, &slt.is_dir, &slt.is_symlink);
                    }
                    else if (strncmp(buff, "Mode = ", 7) == 0)
                    {
                        const char *val = buff + 7;
                        if (val[0] == 'd')
                            slt.is_dir = 1;
                        if (val[0] == 'l')
                            slt.is_symlink = 1;
                    }
                    else if (strncmp(buff, "Symbolic Link = ", 16) == 0)
                    {
                        if (buff[16] != '\0')
                            slt.is_symlink = 1;
                    }
                }
                if (slt.in_entries)
                {
                    if (qfirehose_slt_flush(&slt, &file_name_count, &list_overflow) != 0)
                        list_err = 1;
                }
                list_rc = qfirehose_pclose_argv(fp, list_pid);
            }

            if (list_rc != 0)
            {
                dbg_time("archive listing command failed for %s\n", firehose_dir);
                return -1;
            }
            if (list_err || list_overflow)
            {
                dbg_time("archive listing incomplete or exceeded capacity for %s\n", firehose_dir);
                return -1;
            }

            if (!is_firehose_zip_7z_name_exit && !g_has_root_md5 && g_detected_wrapper[0] != '\0')
            {
                size_t wlen = strlen(g_detected_wrapper);
                memcpy(firehose_zip_name, g_detected_wrapper, wlen + 1);
                is_firehose_zip_7z_name_exit = 1;
            }
            if (!is_firehose_zip_7z_name_exit)
                memset(firehose_zip_name, 0, sizeof(firehose_zip_name));

            {
                const char *eroot = qfirehose_get_extract_root();
                int en;
                if (!eroot)
                {
                    dbg_time("failed to allocate private extraction directory\n");
                    return -1;
                }
                if (firehose_zip_name[0] == '\0')
                    en = snprintf(firehose_unzip_full_dir, sizeof(firehose_unzip_full_dir), "%s", eroot);
                else
                    en = snprintf(firehose_unzip_full_dir, sizeof(firehose_unzip_full_dir), "%s/%s", eroot, firehose_zip_name);
                if (en < 0 || (size_t)en >= sizeof(firehose_unzip_full_dir))
                {
                    dbg_time("extraction path overflow\n");
                    return -1;
                }
            }

            dbg_time("%s firehose_unzip_full_dir:%s\n", __func__, firehose_unzip_full_dir);
        }
    }

    if (check_hash && md5_check(firehose_dir))
    {
        update_transfer_bytes(-1);
        safe_free(firehose_dir);
        safe_free(module_port_name);
        safe_free(module_sys_path);
        safe_free(usbmon_logfile);
        safe_free(file_message);
        safe_free(firehose_mbn);
        error_return();
    }

    if (!g_is2mdn_path)
    {
        safe_free(firehose_mbn);
        firehose_mbn = find_firehose_mbn(&firehose_dir, MAX_PATH);
    }
    if (!firehose_mbn)
    {
        update_transfer_bytes(-1);
        safe_free(module_port_name);
        safe_free(module_sys_path);
        safe_free(usbmon_logfile);
        safe_free(firehose_dir);
        safe_free(file_message);
        safe_free(firehose_mbn);
        error_return();
    }
    dbg_time("%s %s\n", __func__, firehose_mbn);

    if (module_port_name[0] && !strncmp(module_port_name, "/dev/mhi", strlen("/dev/mhi")))
    {
        if (qpcie_open(firehose_dir, firehose_mbn, module_port_name))
        {
            update_transfer_bytes(-1);
            safe_free(module_port_name);
            safe_free(module_sys_path);
            safe_free(usbmon_logfile);
            safe_free(firehose_dir);
            safe_free(file_message);
            safe_free(firehose_mbn);
            error_return();
        }

        usb_handle = &edl_pcie_mhifd;
        start = get_now();
        goto __firehose_main;
    }
    else if (module_port_name[0] && strstr(module_port_name, ":9008"))
    {
        strcpy(module_sys_path, module_port_name);
        goto __edl_retry;
    }

_usb2tcp_start:
    if (module_sys_path[0] && access(module_sys_path, R_OK))
    {
        dbg_time("fail to access %s, errno: %d (%s)\n", module_sys_path, errno, strerror(errno));
        update_transfer_bytes(-1);
        safe_free(module_port_name);
        safe_free(module_sys_path);
        safe_free(usbmon_logfile);
        safe_free(firehose_dir);
        safe_free(file_message);
        safe_free(firehose_mbn);
        error_return();
    }

    if (module_port_name[0] && access(module_port_name, R_OK | W_OK))
    {
        dbg_time("fail to access %s, errno: %d (%s)\n", module_port_name, errno, strerror(errno));
        update_transfer_bytes(-1);
        safe_free(module_port_name);
        safe_free(module_sys_path);
        safe_free(usbmon_logfile);
        safe_free(firehose_dir);
        safe_free(file_message);
        safe_free(firehose_mbn);
        error_return();
    }

    if (module_sys_path[0] == '\0' && module_port_name[0] != '\0')
    {
        // get sys path by port name
        quectel_get_syspath_name_by_ttyport(module_port_name, module_sys_path, MAX_PATH);
    }

    g_is_module_adb_entry_edl = 0;

    if (module_sys_path[0] == '\0')
    {
        int module_count = auto_find_quectel_modules(module_sys_path, MAX_PATH, NULL, NULL);
        if (module_count <= 0)
        {
            dbg_time("Quectel module not found\n");
            update_transfer_bytes(-1);
            safe_free(module_port_name);
            safe_free(module_sys_path);
            safe_free(usbmon_logfile);
            safe_free(firehose_dir);
            safe_free(file_message);
            safe_free(firehose_mbn);
            error_return();
        }
        else if (module_count == 1)
        {
            if (g_is_module_adb_entry_edl > 0)
            {
                switch_to_edl_mode_in_adb_way();
            }
        }
        else
        {
            dbg_time("There are multiple quectel modules in system, Please use <-s "
                     "/sys/bus/usb/devices/xx> specify which module you want to "
                     "upgrade!\n");
            dbg_time("The module's </sys/bus/usb/devices/xx> path was printed in the "
                     "previous log!\n");
            update_transfer_bytes(-1);
            safe_free(module_port_name);
            safe_free(module_sys_path);
            safe_free(usbmon_logfile);
            safe_free(firehose_dir);
            safe_free(file_message);
            safe_free(firehose_mbn);
            error_return();
        }
    }

__edl_retry:
    qusb_read_speed_atime(module_sys_path, &usb3_atime, &usb3_speed);
    while (edl_retry-- > 0)
    {
        usb_handle = qusb_noblock_open(module_sys_path, &idVendor, &idProduct, &interfaceNum);

        if (usb_handle)
        {
            clock_gettime(CLOCK_REALTIME, &usb3_atime);
        }
        else
        {
            sleep(1); // in reset sate, wait connect
            if (usb3_speed >= 5000 && access(module_sys_path, R_OK) && errno_nodev())
            {
                if (auto_find_quectel_modules(module_sys_path, MAX_PATH, "5c6/9008/", &usb3_atime) > 1)
                {
                    dbg_time("There are multiple quectel EDL modules in system!\n");
                    update_transfer_bytes(-1);
                    safe_free(module_port_name);
                    safe_free(module_sys_path);
                    safe_free(usbmon_logfile);
                    safe_free(firehose_dir);
                    safe_free(file_message);
                    safe_free(firehose_mbn);
                    error_return();
                }
            }
            continue;
        }

#if 0
        if (idVendor == 0x2c7c && interfaceNum > 1) {
            if (detect_and_judge_module_version(usb_handle)) {
                // update_transfer_bytes(-1);
                /* do not return here, this command will fail when modem is not ready */
                // error_return();
            }
        }
#endif

        if (interfaceNum == 1)
        {
            if ((idVendor == 0x2C7C) && (idProduct == 0x0800))
            {
                // although 5G module stay in dump mode, after send edl command, it also
                // can enter edl mode
                dbg_time("5G module stay in dump mode!\n");
            }
            else
            {
                break;
            }
            dbg_time("something went wrong???, why only one interface left\n");
        }

        switch_to_edl_mode(usb_handle);
        qusb_noblock_close(usb_handle);
        usb_handle = NULL;
        sleep(1); // wait usb disconnect and re-connect
    }

    if (usb_handle == NULL)
    {
        update_transfer_bytes(-1);
        safe_free(module_port_name);
        safe_free(module_sys_path);
        safe_free(usbmon_logfile);
        safe_free(firehose_dir);
        safe_free(file_message);
        safe_free(firehose_mbn);
        error_return();
    }

    if (usb2tcp_port)
    {
        retval = usb2tcp_main(usb_handle, usb2tcp_port, qusb_zlp_mode);
        qusb_noblock_close(usb_handle);
        safe_free(module_port_name);
        safe_free(module_sys_path);
        safe_free(usbmon_logfile);
        safe_free(firehose_dir);
        safe_free(file_message);
        safe_free(firehose_mbn);
        return retval;
    }

    start = get_now();
    retval = sahara_main(firehose_dir, firehose_mbn, usb_handle, idVendor == 0x05c6);

    if (!retval)
    {
        if (idVendor != 0x05C6)
        {
            sleep(1);
            stream_download(firehose_dir, usb_handle, qusb_zlp_mode);
            qusb_noblock_close(usb_handle);
            sleep(10); // EM05-G switching to download mode is slow and increases the waiting time
                       // to 10 seconds
            goto __edl_retry;
        }

    __firehose_main:
        retval = firehose_main(firehose_dir, usb_handle, qusb_zlp_mode);
        if (retval == 0)
        {
            get_duration(start);
        }
    }

    qusb_noblock_close(usb_handle);

    safe_free(firehose_dir);
    safe_free(module_port_name);
    safe_free(module_sys_path);
    safe_free(file_message);
    safe_free(firehose_mbn);

    dbg_time("Upgrade module %s.\n", retval == 0 ? "successfully" : "failed");
    if (loghandler) fclose(loghandler);
    if (retval) update_transfer_bytes(-1);
    if (usbmon_logfile) ql_stop_usbmon_log();

    return retval;
}

double get_now()
{
    struct timeval tv;
    gettimeofday(&tv, NULL);
    return (double)tv.tv_sec + (double)tv.tv_usec / 1000000;
}

void get_duration(double start) { dbg_time("THE TOTAL DOWNLOAD TIME IS %.3f s\n", (get_now() - start)); }

void set_transfer_allbytes(long long bytes)
{
    transfer_bytes = 0;
    all_bytes_to_transfer = bytes;
}

int update_progress_msg(int percent);
int update_progress_file(int percent);
/*
return percent
*/
int update_transfer_bytes(long long bytes_cur)
{
    static int last_percent = -1;
    int percent = 0;

    if (bytes_cur == -1 || bytes_cur == 0)
    {
        percent = bytes_cur;
    }
    else
    {
        transfer_bytes += bytes_cur;
        percent = (transfer_bytes * 100) / all_bytes_to_transfer;
    }

    if (percent != last_percent)
    {
        last_percent = percent;
#ifdef USE_IPC_FILE
        update_progress_file(percent);
#endif
#ifdef USE_IPC_MSG
        update_progress_msg(percent);
#endif
    }

    return percent;
}

void show_progress(void)
{
    static int percent = 0;

    if (all_bytes_to_transfer) percent = (transfer_bytes * 100) / all_bytes_to_transfer;
    dbg_time("upgrade progress %d%% %lld/%lld\n", percent, transfer_bytes, all_bytes_to_transfer);
}

#ifdef USE_IPC_FILE
#define IPC_FILE_ANDROID "/data/update.conf"
#define IPC_FILE_LINUX "/tmp/update.conf"
int update_progress_file(int percent)
{
    static int ipcfd = -1;
    char buff[16];

    if (ipcfd < 0)
    {
#ifdef ANDROID
        const char *ipc_file = IPC_FILE_ANDROID;
#else
        const char *ipc_file = IPC_FILE_LINUX;
#endif
        /* Have set umask previous, no need to call fchmod */
        ipcfd = open(ipc_file, O_TRUNC | O_CREAT | O_WRONLY | O_NONBLOCK, S_IRUSR | S_IWUSR | S_IRGRP | S_IWGRP | S_IROTH | S_IWOTH);
        if (ipcfd < 0)
        {
            dbg_time("Fail to open(O_WRONLY) %s: %s\n", ipc_file, strerror(errno));
            return -1;
        }
    }

    lseek(ipcfd, 0, SEEK_SET);
    snprintf(buff, sizeof(buff), "%d", percent);
    if (write(ipcfd, buff, strlen(buff)) < 0) dbg_time("fail to write upgrade progress into %s: %s\n", ipc_file, strerror(errno));

    if (percent == 100 || percent < 0) close(ipcfd);
    return 0;
}
#endif

#ifdef USE_IPC_MSG
#define MSGBUFFSZ 16
struct message
{
    long mtype;
    char mtext[MSGBUFFSZ];
};

#define MSG_FILE "/etc/passwd"
#define MSG_TYPE_IPC 1
static int msg_get()
{
    key_t key = ftok(MSG_FILE, 'a');
    int msgid = msgget(key, IPC_CREAT | 0644);

    if (msgid < 0)
    {
        dbg_time("msgget fail: key %d, %s\n", key, strerror(errno));
        return -1;
    }
    return msgid;
}

static int msg_rm(int msgid) { return msgctl(msgid, IPC_RMID, 0); }

static int msg_send(int msgid, long type, const char *msg)
{
    struct message info;
    info.mtype = type;
    snprintf(info.mtext, MSGBUFFSZ, "%s", msg);
    if (msgsnd(msgid, (void *)&info, MSGBUFFSZ, IPC_NOWAIT) < 0)
    {
        dbg_time("msgsnd faild: msg %s, %s\n", msg, strerror(errno));
        return -1;
    }
    return 0;
}

static int msg_recv(int msgid, struct message *info)
{
    if (msgrcv(msgid, (void *)info, MSGBUFFSZ, info->mtype, IPC_NOWAIT) < 0)
    {
        dbg_time("msgrcv faild: type %ld, %s\n", info->mtype, strerror(errno));
        return -1;
    }
    return 0;
}

/**
 * this function will not delete the msg queue
 */
int update_progress_msg(int percent)
{
    char buff[MSGBUFFSZ];
    int msgid = msg_get();
    if (msgid < 0) return -1;
    snprintf(buff, sizeof(buff), "%d", percent);

#ifndef IPC_TEST
    return msg_send(msgid, MSG_TYPE_IPC, buff);
#else
    msg_send(msgid, MSG_TYPE_IPC, buff);
    struct message info;
    info.mtype = MSG_TYPE_IPC;
    msg_recv(msgid, &info);
    printf("msg queue read: %s\n", info.mtext);
#endif
}
#endif
