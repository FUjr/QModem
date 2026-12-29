#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <signal.h>
#include <sys/wait.h>
#include <sys/stat.h>
#include <time.h>
#include <errno.h>
#include <fcntl.h>
#include <syslog.h>
#include <limits.h>
#include <json-c/json.h>
#include "sms_forwarder.h"

static volatile sig_atomic_t g_running = 1;
static sms_forwarder_config_t g_config;

static void signal_handler(int sig) {
    if (sig == SIGTERM || sig == SIGINT) {
        g_running = 0;
    }
}

static void setup_signals() {
    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_handler = signal_handler;
    sigemptyset(&sa.sa_mask);
    sigaction(SIGTERM, &sa, NULL);
    sigaction(SIGINT, &sa, NULL);

    memset(&sa, 0, sizeof(sa));
    sa.sa_handler = SIG_DFL;
    sigemptyset(&sa.sa_mask);
    sigaction(SIGCHLD, &sa, NULL);

    signal(SIGPIPE, SIG_IGN);
}

static int parse_config_file(const char *config_file, sms_forwarder_config_t *config) {
    FILE *fp = fopen(config_file, "r");
    if (!fp) {
        syslog(LOG_ERR, "Cannot open config file: %s", config_file);
        return -1;
    }

    fseek(fp, 0, SEEK_END);
    long size = ftell(fp);
    if (size < 0) {
        fclose(fp);
        syslog(LOG_ERR, "Failed to determine config file size");
        return -1;
    }
    fseek(fp, 0, SEEK_SET);

    char *json_string = malloc(size + 1);
    if (!json_string) {
        fclose(fp);
        syslog(LOG_ERR, "Memory allocation failed");
        return -1;
    }
    
    fread(json_string, 1, size, fp);
    json_string[size] = '\0';
    fclose(fp);

    json_object *root = json_tokener_parse(json_string);
    free(json_string);

    if (!root) {
        syslog(LOG_ERR, "Invalid JSON in config file");
        return -1;
    }

    // Initialize config structure
    memset(config, 0, sizeof(sms_forwarder_config_t));

    // Check if root is an array (new format) or object (old format)
    if (json_object_is_type(root, json_type_array)) {
        // New format: array of modem configurations
        int array_len = json_object_array_length(root);
        config->modem_count = (array_len > MAX_API_COUNT) ? MAX_API_COUNT : array_len;
        
        for (int i = 0; i < config->modem_count; i++) {
            json_object *modem_obj = json_object_array_get_idx(root, i);
            if (!modem_obj) continue;
            
            // Set defaults
            config->modems[i].poll_interval = 30;
            config->modems[i].delete_after_forward = 0;
            config->modems[i].api_count = 0;
            
            // Parse modem_port
            json_object *obj;
            const char *str_val;
            
            if (json_object_object_get_ex(modem_obj, "modem_port", &obj)) {
                str_val = json_object_get_string(obj);
                if (str_val) {
                    strncpy(config->modems[i].modem_port, str_val, sizeof(config->modems[i].modem_port) - 1);
                    config->modems[i].modem_port[sizeof(config->modems[i].modem_port) - 1] = '\0';
                }
            }
            
            if (json_object_object_get_ex(modem_obj, "poll_interval", &obj)) {
                config->modems[i].poll_interval = json_object_get_int(obj);
            }
            
            if (json_object_object_get_ex(modem_obj, "delete_after_forward", &obj)) {
                config->modems[i].delete_after_forward = json_object_get_boolean(obj);
            }
            
            // Parse apis array
            json_object *apis_array;
            if (json_object_object_get_ex(modem_obj, "apis", &apis_array) && json_object_is_type(apis_array, json_type_array)) {
                int api_array_len = json_object_array_length(apis_array);
                config->modems[i].api_count = (api_array_len > MAX_API_COUNT) ? MAX_API_COUNT : api_array_len;
                
                for (int j = 0; j < config->modems[i].api_count; j++) {
                    json_object *api_obj = json_object_array_get_idx(apis_array, j);
                    if (!api_obj) continue;
                    
                    if (json_object_object_get_ex(api_obj, "api_type", &obj)) {
                        str_val = json_object_get_string(obj);
                        if (str_val) {
                            strncpy(config->modems[i].apis[j].api_type, str_val, sizeof(config->modems[i].apis[j].api_type) - 1);
                            config->modems[i].apis[j].api_type[sizeof(config->modems[i].apis[j].api_type) - 1] = '\0';
                        }
                    }
                    
                    if (json_object_object_get_ex(api_obj, "api_config", &obj)) {
                        const char *api_config_str = json_object_to_json_string(obj);
                        if (api_config_str) {
                            strncpy(config->modems[i].apis[j].api_config, api_config_str, sizeof(config->modems[i].apis[j].api_config) - 1);
                            config->modems[i].apis[j].api_config[sizeof(config->modems[i].apis[j].api_config) - 1] = '\0';
                        }
                    }
                }
            }
        }
    } else {
        // Old format: single modem configuration - convert to new format
        config->modem_count = 1;
        config->modems[0].poll_interval = 30;
        config->modems[0].delete_after_forward = 0;
        config->modems[0].api_count = 1;
        
        json_object *obj;
        const char *str_val;
        
        if (json_object_object_get_ex(root, "modem_port", &obj)) {
            str_val = json_object_get_string(obj);
            if (str_val) {
                strncpy(config->modems[0].modem_port, str_val, sizeof(config->modems[0].modem_port) - 1);
                config->modems[0].modem_port[sizeof(config->modems[0].modem_port) - 1] = '\0';
            }
        }
        
        if (json_object_object_get_ex(root, "poll_interval", &obj)) {
            config->modems[0].poll_interval = json_object_get_int(obj);
        }
        
        if (json_object_object_get_ex(root, "api_type", &obj)) {
            str_val = json_object_get_string(obj);
            if (str_val) {
                strncpy(config->modems[0].apis[0].api_type, str_val, sizeof(config->modems[0].apis[0].api_type) - 1);
                config->modems[0].apis[0].api_type[sizeof(config->modems[0].apis[0].api_type) - 1] = '\0';
            }
        }
        
        if (json_object_object_get_ex(root, "api_config", &obj)) {
            const char *api_config_str = json_object_to_json_string(obj);
            if (api_config_str) {
                strncpy(config->modems[0].apis[0].api_config, api_config_str, sizeof(config->modems[0].apis[0].api_config) - 1);
                config->modems[0].apis[0].api_config[sizeof(config->modems[0].apis[0].api_config) - 1] = '\0';
            }
        }
        
        if (json_object_object_get_ex(root, "delete_after_forward", &obj)) {
            config->modems[0].delete_after_forward = json_object_get_boolean(obj);
        }
    }

    json_object_put(root);
    return 0;
}

static int check_dependencies() {
    // Check if curl is available
    if (system("which curl > /dev/null 2>&1") == 0) {
        return USE_CURL;
    }
    
    // Check if wget is available
    if (system("which wget > /dev/null 2>&1") == 0) {
        return USE_WGET;
    }
    
    syslog(LOG_WARNING, "Neither curl nor wget found, only custom scripts will work");
    return USE_NONE;
}

static char* read_sms_from_modem(const char *modem_port) {
    if (!modem_port || !modem_port[0]) {
        return NULL;
    }

    int pfd[2];
    if (pipe(pfd) < 0) {
        syslog(LOG_ERR, "Failed to create pipe for tom_modem");
        return NULL;
    }

    pid_t pid = fork();
    if (pid < 0) {
        close(pfd[0]);
        close(pfd[1]);
        syslog(LOG_ERR, "Failed to fork for tom_modem");
        return NULL;
    }
    if (pid == 0) {
        int devnull = open("/dev/null", O_WRONLY);
        signal(SIGPIPE, SIG_DFL);
        close(pfd[0]);
        if (pfd[1] != STDOUT_FILENO) {
            dup2(pfd[1], STDOUT_FILENO);
            close(pfd[1]);
        }
        if (devnull >= 0) {
            dup2(devnull, STDERR_FILENO);
            close(devnull);
        }
        char *argv_tm[] = { "tom_modem", "-d", (char *)modem_port, "-u", "-o", "u", NULL };
        execvp("tom_modem", argv_tm);
        _exit(127);
    }

    close(pfd[1]);
    size_t cap = SMS_BUFFER_SIZE;
    char *result = malloc(cap);
    if (!result) {
        close(pfd[0]);
        while (waitpid(pid, NULL, 0) < 0 && errno == EINTR) {}
        syslog(LOG_ERR, "Memory allocation failed");
        return NULL;
    }

    size_t total_read = 0;
    int overflow = 0;
    for (;;) {
        if (total_read + 1 >= cap) {
            if (cap >= SMS_MAX_BUFFER_SIZE) {
                char probe;
                ssize_t extra = read(pfd[0], &probe, 1);
                if (extra < 0 && errno == EINTR)
                    continue;
                if (extra > 0)
                    overflow = 1;
                break;
            }
            size_t new_cap = cap * 2;
            if (new_cap > SMS_MAX_BUFFER_SIZE)
                new_cap = SMS_MAX_BUFFER_SIZE;
            char *grown = realloc(result, new_cap);
            if (!grown) {
                syslog(LOG_ERR, "Memory reallocation failed for SMS buffer");
                overflow = 1;
                break;
            }
            result = grown;
            cap = new_cap;
        }
        ssize_t n = read(pfd[0], result + total_read, cap - total_read - 1);
        if (n < 0) {
            if (errno == EINTR)
                continue;
            break;
        }
        if (n == 0)
            break;
        total_read += (size_t)n;
    }

    result[total_read] = '\0';
    close(pfd[0]);
    int status = 0;
    while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {}

    if (overflow) {
        syslog(LOG_ERR, "tom_modem SMS JSON exceeded max buffer size (%d bytes) for %s",
               SMS_MAX_BUFFER_SIZE, modem_port);
        free(result);
        return NULL;
    }

    if (!WIFEXITED(status) || WEXITSTATUS(status) != 0 || total_read == 0) {
        if (!WIFEXITED(status) || WEXITSTATUS(status) != 0)
            syslog(LOG_ERR, "tom_modem exited abnormally for %s", modem_port);
        free(result);
        return NULL;
    }

    return result;
}

static int delete_sms_from_modem(const char *modem_port, int *indices, int count) {
    if (!modem_port || !modem_port[0] || !indices || count <= 0) {
        return 0;
    }

    for (int i = 0; i < count; i++) {
        char idx_buf[32];
        snprintf(idx_buf, sizeof(idx_buf), "%d", indices[i]);

        pid_t pid = fork();
        if (pid < 0) {
            syslog(LOG_WARNING, "Failed to fork for deleting SMS at index %d", indices[i]);
            continue;
        }
        if (pid == 0) {
            int devnull = open("/dev/null", O_WRONLY);
            signal(SIGPIPE, SIG_DFL);
            if (devnull >= 0) {
                dup2(devnull, STDOUT_FILENO);
                dup2(devnull, STDERR_FILENO);
                close(devnull);
            }
            char *argv_tm[] = { "tom_modem", "-d", (char *)modem_port, "-u", "-o", "d", "-i", idx_buf, NULL };
            execvp("tom_modem", argv_tm);
            _exit(127);
        }

        int status = 0;
        while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {}
        if (!WIFEXITED(status) || WEXITSTATUS(status) != 0) {
            syslog(LOG_WARNING, "Failed to delete SMS at index %d from modem", indices[i]);
        } else {
            syslog(LOG_INFO, "Successfully deleted SMS at index %d from modem", indices[i]);
        }
    }

    return 0;
}

static sms_message_t* parse_sms_json(const char *json_str, int *count) {
    json_object *root = json_tokener_parse(json_str);
    if (!root) {
        syslog(LOG_ERR, "Failed to parse SMS JSON");
        return NULL;
    }
    
    json_object *msg_array;
    if (!json_object_object_get_ex(root, "msg", &msg_array) ||
        !json_object_is_type(msg_array, json_type_array)) {
        json_object_put(root);
        return NULL;
    }
    
    int array_len = json_object_array_length(msg_array);
    if (array_len == 0) {
        json_object_put(root);
        *count = 0;
        return NULL;
    }
    
    sms_message_t *messages = calloc(array_len, sizeof(sms_message_t));
    if (!messages) {
        json_object_put(root);
        syslog(LOG_ERR, "Memory allocation failed for messages");
        *count = 0;
        return NULL;
    }
    int parsed_count = 0;
    
    for (int i = 0; i < array_len; i++) {
        json_object *msg_obj = json_object_array_get_idx(msg_array, i);
        if (!msg_obj || !json_object_is_type(msg_obj, json_type_object))
            continue;
        json_object *field;
        const char *str_val;
        sms_message_t *msg = &messages[parsed_count];
        
        memset(msg, 0, sizeof(sms_message_t));
        
        if (json_object_object_get_ex(msg_obj, "index", &field)) {
            msg->index = json_object_get_int(field);
        }
        
        if (json_object_object_get_ex(msg_obj, "sender", &field)) {
            str_val = json_object_get_string(field);
            if (str_val) {
                strncpy(msg->sender, str_val, sizeof(msg->sender) - 1);
                msg->sender[sizeof(msg->sender) - 1] = '\0';
            }
        }
        
        if (json_object_object_get_ex(msg_obj, "timestamp", &field)) {
            msg->timestamp = json_object_get_int64(field);
        }
        
        if (json_object_object_get_ex(msg_obj, "content", &field)) {
            str_val = json_object_get_string(field);
            if (str_val) {
                strncpy(msg->content, str_val, sizeof(msg->content) - 1);
                msg->content[sizeof(msg->content) - 1] = '\0';
            }
        }
        
        if (json_object_object_get_ex(msg_obj, "reference", &field)) {
            msg->reference = json_object_get_int(field);
        }
        
        if (json_object_object_get_ex(msg_obj, "total", &field)) {
            msg->total = json_object_get_int(field);
        }
        
        if (json_object_object_get_ex(msg_obj, "part", &field)) {
            msg->part = json_object_get_int(field);
        }
        parsed_count++;
    }
    
    json_object_put(root);
    if (parsed_count == 0) {
        free(messages);
        *count = 0;
        return NULL;
    }
    *count = parsed_count;
    return messages;
}

static int find_and_process_sms_groups(sms_message_t *messages, int count, processed_sms_t **processed, int *processed_count) {
    *processed = NULL;
    *processed_count = 0;
    
    if (!messages || count == 0) {
        return 0;
    }
    
    // Track which messages have been processed
    int *processed_flags = calloc(count, sizeof(int));
    if (!processed_flags) {
        syslog(LOG_ERR, "Memory allocation failed for processed flags");
        return -1;
    }
    
    processed_sms_t *temp_processed = malloc(count * sizeof(processed_sms_t));
    if (!temp_processed) {
        free(processed_flags);
        syslog(LOG_ERR, "Memory allocation failed for processed messages");
        return -1;
    }
    
    int temp_count = 0;
    
    // First, process single part messages
    for (int i = 0; i < count; i++) {
        if (processed_flags[i] || messages[i].total > 1) {
            continue;
        }
        
        // Single part message
        temp_processed[temp_count].content = malloc(strlen(messages[i].content) + 1);
        if (!temp_processed[temp_count].content) {
            syslog(LOG_ERR, "Memory allocation failed for single SMS content");
            continue;
        }
        strcpy(temp_processed[temp_count].content, messages[i].content);
        strcpy(temp_processed[temp_count].sender, messages[i].sender);
        temp_processed[temp_count].timestamp = messages[i].timestamp;
        
        temp_processed[temp_count].indices = malloc(sizeof(int));
        if (temp_processed[temp_count].indices) {
            temp_processed[temp_count].indices[0] = messages[i].index;
            temp_processed[temp_count].index_count = 1;
        } else {
            temp_processed[temp_count].index_count = 0;
        }
        
        processed_flags[i] = 1;
        temp_count++;
    }
    
    // Then, process multipart messages
    for (int i = 0; i < count; i++) {
        if (processed_flags[i] || messages[i].total <= 1) {
            continue;
        }
        
        int ref = messages[i].reference;
        char *sender = messages[i].sender;
        int total_parts = messages[i].total;
        
        // Collect all parts for this reference and sender
        sms_message_t *parts = malloc(total_parts * sizeof(sms_message_t));
        if (!parts) {
            syslog(LOG_ERR, "Memory allocation failed for SMS parts");
            continue;
        }
        
        int found_parts = 0;
        for (int j = 0; j < count; j++) {
            if (processed_flags[j]) continue;
            
            if (messages[j].reference == ref && 
                strcmp(messages[j].sender, sender) == 0 &&
                messages[j].total == total_parts) {
                if (found_parts < total_parts) {
                    parts[found_parts++] = messages[j];
                }
            }
        }
        
        if (found_parts == total_parts) {
            // Sort parts by part number
            for (int x = 0; x < found_parts - 1; x++) {
                for (int y = x + 1; y < found_parts; y++) {
                    if (parts[x].part > parts[y].part) {
                        sms_message_t temp = parts[x];
                        parts[x] = parts[y];
                        parts[y] = temp;
                    }
                }
            }
            
            // Concatenate content
            int total_len = 0;
            for (int k = 0; k < found_parts; k++) {
                total_len += strlen(parts[k].content);
            }
            
            temp_processed[temp_count].content = malloc(total_len + 1);
            if (temp_processed[temp_count].content) {
                temp_processed[temp_count].content[0] = '\0';
                for (int k = 0; k < found_parts; k++) {
                    strcat(temp_processed[temp_count].content, parts[k].content);
                }
                
                strcpy(temp_processed[temp_count].sender, parts[0].sender);
                temp_processed[temp_count].timestamp = parts[0].timestamp;
                
                // Store indices for deletion
                temp_processed[temp_count].indices = malloc(found_parts * sizeof(int));
                if (temp_processed[temp_count].indices) {
                    for (int k = 0; k < found_parts; k++) {
                        temp_processed[temp_count].indices[k] = parts[k].index;
                    }
                    temp_processed[temp_count].index_count = found_parts;
                } else {
                    temp_processed[temp_count].index_count = 0;
                }
                
                // Mark all parts as processed
                for (int j = 0; j < count; j++) {
                    if (messages[j].reference == ref && 
                        strcmp(messages[j].sender, sender) == 0 &&
                        messages[j].total == total_parts) {
                        processed_flags[j] = 1;
                    }
                }
               
                temp_count++;
            }
        }
        
        free(parts);
    }
    
    free(processed_flags);
    
    if (temp_count > 0) {
        *processed = temp_processed;
        *processed_count = temp_count;
    } else {
        free(temp_processed);
    }
    
    return 0;
}

static int execute_callback(const char *api_type, const char *api_config, 
                           const char *sender, time_t timestamp, const char *content) {
    
    char time_str[32];
    struct tm *tm_info = localtime(&timestamp);
    if (tm_info) {
        strftime(time_str, sizeof(time_str), "%Y-%m-%d %H:%M:%S", tm_info);
    } else {
        snprintf(time_str, sizeof(time_str), "1970-01-01 00:00:00");
    }
    
    // Set environment variables
    setenv("SMS_SENDER", sender, 1);
    setenv("SMS_TIME", time_str, 1);
    setenv("SMS_CONTENT", content, 1);
    
    char script_path[PATH_MAX] = {0};
    char *argv_exec[3] = { script_path, NULL, NULL };

    if (!api_type || !api_type[0]) {
        syslog(LOG_ERR, "Missing api_type");
        return -1;
    }

    if (strcmp(api_type, "custom_script") == 0) {
        json_object *config_obj = json_tokener_parse(api_config ? api_config : "");
        if (!config_obj) {
            syslog(LOG_ERR, "Invalid API config JSON");
            return -1;
        }

        json_object *script_obj;
        const char *sp = NULL;
        if (json_object_object_get_ex(config_obj, "script_path", &script_obj)) {
            sp = json_object_get_string(script_obj);
        }
        if (!sp || !sp[0]) {
            json_object_put(config_obj);
            syslog(LOG_ERR, "Missing script_path in custom_script config");
            return -1;
        }
        char resolved[PATH_MAX];
        if (!realpath(sp, resolved) ||
            (strncmp(resolved, "/usr/bin/", 9) != 0 &&
             strncmp(resolved, "/usr/share/sms_forwarder/", 25) != 0 &&
             strncmp(resolved, "/etc/qmodem/", 12) != 0) ||
            access(resolved, X_OK) != 0) {
            json_object_put(config_obj);
            syslog(LOG_ERR, "Disallowed or non-executable custom_script path");
            return -1;
        }
        int n = snprintf(script_path, sizeof(script_path), "%s", resolved);
        json_object_put(config_obj);
        if (n < 0 || (size_t)n >= sizeof(script_path)) {
            syslog(LOG_ERR, "custom_script path truncated");
            return -1;
        }
    } else {
        for (const char *p = api_type; *p; p++) {
            unsigned char ch = (unsigned char)*p;
            if (!((ch >= 'A' && ch <= 'Z') || (ch >= 'a' && ch <= 'z') ||
                  (ch >= '0' && ch <= '9') || ch == '_' || ch == '-')) {
                syslog(LOG_ERR, "Invalid api_type: %s", api_type);
                return -1;
            }
        }
        int n = snprintf(script_path, sizeof(script_path), "/usr/bin/sms_forward_%s.sh", api_type);
        if (n < 0 || (size_t)n >= sizeof(script_path)) {
            syslog(LOG_ERR, "api_type path truncated");
            return -1;
        }
        argv_exec[1] = (char *)(api_config ? api_config : "");
    }

    sigset_t block_set, old_set;
    sigemptyset(&block_set);
    sigaddset(&block_set, SIGCHLD);
    sigprocmask(SIG_BLOCK, &block_set, &old_set);

    pid_t pid = fork();
    if (pid < 0) {
        sigprocmask(SIG_SETMASK, &old_set, NULL);
        syslog(LOG_ERR, "fork() failed for callback script: %s", script_path);
        return -1;
    }
    if (pid == 0) {
        sigprocmask(SIG_SETMASK, &old_set, NULL);
        signal(SIGPIPE, SIG_DFL);
        execv(script_path, argv_exec);
        _exit(127);
    }

    int status = 0;
    while (waitpid(pid, &status, 0) < 0) {
        if (errno != EINTR) {
            sigprocmask(SIG_SETMASK, &old_set, NULL);
            syslog(LOG_ERR, "waitpid() failed for callback script: %s", script_path);
            return -1;
        }
    }
    sigprocmask(SIG_SETMASK, &old_set, NULL);

    if (!WIFEXITED(status) || WEXITSTATUS(status) != 0) {
        syslog(LOG_ERR, "Failed to execute callback script: %s", script_path);
        return -1;
    }
    
    syslog(LOG_INFO, "SMS forwarded successfully via %s", api_type);
    return 0;
}

static void process_sms_messages(modem_config_t *modem_config) {
    char *sms_json = read_sms_from_modem(modem_config->modem_port);
    if (!sms_json) {
        return;
    }
    
    int count;
    sms_message_t *messages = parse_sms_json(sms_json, &count);
    free(sms_json);
    
    if (!messages || count == 0) {
        return;
    }
    
    processed_sms_t *processed = NULL;
    int processed_count = 0;
    
    if (find_and_process_sms_groups(messages, count, &processed, &processed_count) == 0 && processed) {
        // Process all SMS messages
        for (int i = 0; i < processed_count; i++) {
            int success_count = 0;
            
            // Try to forward through all configured APIs
            for (int j = 0; j < modem_config->api_count; j++) {
                int ret = execute_callback(modem_config->apis[j].api_type, modem_config->apis[j].api_config,
                                processed[i].sender, processed[i].timestamp, processed[i].content);
                if (ret == 0) {
                    success_count++;
                }
            }
            
            // Delete SMS messages if at least one forwarding was successful and delete option is enabled
            if (success_count > 0 && modem_config->delete_after_forward && processed[i].indices) {
                delete_sms_from_modem(modem_config->modem_port, processed[i].indices, processed[i].index_count);
            }
            
            // Cleanup
            if (processed[i].content) {
                free(processed[i].content);
            }
            if (processed[i].indices) {
                free(processed[i].indices);
            }
        }
        
        free(processed);
    }
    
    free(messages);
}

int main(int argc, char *argv[]) {
    printf("SMS Forwarder starting...\n");
    fflush(stdout);
    
    if (argc != 2) {
        fprintf(stderr, "Usage: %s <config_file>\n", argv[0]);
        return 1;
    }
    
    printf("Opening syslog...\n");
    fflush(stdout);
    openlog("sms_forwarder", LOG_PID, LOG_DAEMON);
    
    printf("Parsing config file: %s\n", argv[1]);
    fflush(stdout);
    
    // Parse configuration
    if (parse_config_file(argv[1], &g_config) < 0) {
        syslog(LOG_ERR, "Failed to parse config file: %s", argv[1]);
        printf("Failed to parse config file\n");
        return 1;
    }
    
    printf("Config parsed successfully\n");
    printf("Found %d modem(s) to monitor:\n", g_config.modem_count);
    for (int i = 0; i < g_config.modem_count; i++) {
        printf("  Modem %d: %s (poll: %ds, APIs: %d, delete: %s)\n", 
               i + 1, g_config.modems[i].modem_port, g_config.modems[i].poll_interval,
               g_config.modems[i].api_count, g_config.modems[i].delete_after_forward ? "yes" : "no");
        for (int j = 0; j < g_config.modems[i].api_count; j++) {
            printf("    API %d: %s\n", j + 1, g_config.modems[i].apis[j].api_type);
        }
    }
    fflush(stdout);
    
    // Check dependencies
    printf("Checking dependencies...\n");
    fflush(stdout);
    check_dependencies();
    
    // Setup signal handlers
    printf("Setting up signal handlers...\n");
    fflush(stdout);
    setup_signals();
    
    syslog(LOG_INFO, "SMS Forwarder started with config: %s, monitoring %d modems", argv[1], g_config.modem_count);
    printf("Entering main loop...\n");
    fflush(stdout);
    
    // Main loop
    while (g_running) {
        for (int i = 0; i < g_config.modem_count; i++) {
            process_sms_messages(&g_config.modems[i]);
        }
        
        // Find the minimum poll interval among all modems
        int min_poll_interval = 5;
        if (g_config.modem_count > 0) {
            min_poll_interval = g_config.modems[0].poll_interval > 0 ? g_config.modems[0].poll_interval : 5;
            for (int i = 1; i < g_config.modem_count; i++) {
                int pi = g_config.modems[i].poll_interval > 0 ? g_config.modems[i].poll_interval : 5;
                if (pi < min_poll_interval) {
                    min_poll_interval = pi;
                }
            }
        }
        
        fflush(stdout);
        sleep((unsigned int)min_poll_interval);
    }
    
    syslog(LOG_INFO, "SMS Forwarder stopped");
    closelog();
    return 0;
}
