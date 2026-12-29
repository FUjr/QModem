#!/bin/sh
# QModem SMS → Feishu message card webhook
# Version: 2025-11-02
# author: XRSec <github.com/XRSec>

API_CONFIG="$1"
# {"webhook_key":"xxxxxx"}


# 飞书 webhook
WEBHOOK="https://open.feishu.cn/open-apis/bot/v2/hook/"

# 设备 / 应用信息
DEVICE_NAME="自定义"
APP_NAME="QModem"
CALL_TYPE="SMS"
TITLE="短信通知"
WEBHOOK_TARGET=$(printf '%s' "$API_CONFIG" | jq -r '([.webhook_url, .webhook_key] | map(select(type == "string" and length > 0)) | first) // empty' 2>/dev/null)
if [ -z "$WEBHOOK_TARGET" ]; then
  echo "Error: Missing required Feishu webhook URL or key"
  exit 1
fi
case "$WEBHOOK_TARGET" in
  http://*|https://*) WEBHOOK="$WEBHOOK_TARGET" ;;
  *) WEBHOOK="${WEBHOOK}${WEBHOOK_TARGET}" ;;
esac
case "$WEBHOOK" in
  http://*|https://*) ;;
  *)
    echo "Error: Invalid Feishu webhook URL"
    exit 1
    ;;
esac

# 从环境变量读取短信信息
FROM="${SMS_SENDER:-unknown}"
RECEIVE_TIME="${SMS_TIME:-$(date '+%Y-%m-%d %H:%M:%S')}"
MSG="${SMS_CONTENT:-<empty>}"

# Truncate message length safely by Unicode codepoint and build RFC 8259 JSON via jq
MAX_LEN=800
JSON_PAYLOAD=$(jq -c -n \
  --arg device "$DEVICE_NAME" \
  --arg app "$APP_NAME" \
  --arg call_type "$CALL_TYPE" \
  --arg title "$TITLE" \
  --arg receive_time "$RECEIVE_TIME" \
  --arg from "$FROM" \
  --arg msg "$MSG" \
  --argjson max_len "$MAX_LEN" \
  '($msg | if length > $max_len then .[0:$max_len] + "..." else . end) as $body |
  {
    msg_type: "interactive",
    card: {
      header: {
        template: "blue",
        title: {
          content: ("💬" + $device),
          tag: "plain_text"
        }
      },
      elements: [
        {
          tag: "div",
          fields: [
            { is_short: true, text: { tag: "lark_md", content: ("**🕙接收时间：** " + $receive_time) } },
            { is_short: true, text: { tag: "lark_md", content: ("**📞来源号码：** " + $from) } }
          ]
        },
        {
          tag: "div",
          fields: [
            { is_short: true, text: { tag: "lark_md", content: ("**📱设备名称：** " + $device) } },
            { is_short: true, text: { tag: "lark_md", content: ("**📲App应用名：** " + $app) } }
          ]
        },
        {
          tag: "div",
          fields: [
            { is_short: true, text: { tag: "lark_md", content: ("**📞通话类型：** " + $call_type) } },
            { is_short: true, text: { tag: "lark_md", content: ("**📢通知标题：** " + $title) } }
          ]
        },
        {
          tag: "div",
          fields: [
            { is_short: true, text: { tag: "lark_md", content: ("**📝通知内容：** " + $body) } }
          ]
        }
      ]
    }
  }') || {
  echo "Error: Failed to build Feishu JSON payload"
  exit 1
}

# Log to syslog (single attempt; retries are controlled by sms_forwarder_next)
logger -t sms_forward "📩 短信来自 ${FROM}，长度 ${#MSG} 字符，准备推送到飞书..."

RESPONSE=$(curl -sS -f --connect-timeout 10 -m 15 -X POST -H "Content-Type: application/json" \
  --data-binary "${JSON_PAYLOAD}" "${WEBHOOK}" 2>&1)
STATUS=$?

if [ "$STATUS" -ne 0 ]; then
  logger -t sms_forward "Feishu HTTP request failed (${FROM}, rc=${STATUS}): ${RESPONSE}"
  printf '%s\n' "$RESPONSE"
  exit 1
fi

if ! printf '%s' "$RESPONSE" | jq -e '
  type == "object" and (
    (has("code") and .code == 0 and ((has("StatusCode") | not) or .StatusCode == 0))
    or
    (has("StatusCode") and .StatusCode == 0 and ((has("code") | not) or .code == 0))
  )
' >/dev/null 2>&1; then
  logger -t sms_forward "Feishu API error (${FROM}): ${RESPONSE}"
  printf '%s\n' "$RESPONSE"
  exit 1
fi

logger -t sms_forward "✅ 成功转发短信至飞书 (${FROM})"
printf '%s\n' "$RESPONSE"
exit 0
