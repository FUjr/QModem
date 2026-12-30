local uci = require "luci.model.uci".cursor()
local dispatcher = require "luci.dispatcher"
local json = require "luci.jsonc"

local api_cache = {}
local api_dirty = {}

local function get_api_config(map, section)
    if api_cache[section] == nil then
        local raw = map:get(section, "api_config")
        local parsed = raw and json.parse(raw)
        local cfg = type(parsed) == "table" and parsed or {}
        local saved_type = map:get(section, "api_type")
        if saved_type == "feishu" then
            cfg.feishu_webhook_url = cfg.feishu_webhook_url or cfg.webhook_url or cfg.webhook_key
            cfg.webhook_url = nil
        elseif saved_type == "pushdeer" then
            cfg.pushkey = cfg.pushkey or cfg.push_key
            cfg.server = cfg.server or cfg.endpoint
            cfg.webhook_url = nil
        elseif saved_type ~= "webhook" then
            cfg.webhook_url = nil
        end
        api_cache[section] = cfg
    end
    return api_cache[section]
end

local function bind_api_option(opt, key)
    opt.cfgvalue = function(self, section)
        local cfg = get_api_config(self.map, section)
        return cfg[key]
    end
    opt.write = function(self, section, value)
        local cfg = get_api_config(self.map, section)
        cfg[key] = value
        api_dirty[section] = true
        return true
    end
    opt.remove = function(self, section)
        local cfg = get_api_config(self.map, section)
        if cfg[key] ~= nil then
            cfg[key] = nil
            api_dirty[section] = true
            return true
        end
    end
    return opt
end

m = Map("sms_forwarder", translate("SMS Forward Advanced Configuration"))
m.redirect = dispatcher.build_url("admin", "modem", "qmodem", "sms_forward")
m.description = translate("Advanced SMS Forward configuration with type-specific options.")

function m.on_before_save(self)
    for section, dirty in pairs(api_dirty) do
        if dirty then
            local selected_type = self:get(section, "api_type")
            local cfg = get_api_config(self, section)
            local out = {}
            if selected_type == "tgbot" then
                out.bot_token = cfg.bot_token or ""
                out.chat_id = cfg.chat_id or ""
            elseif selected_type == "webhook" then
                out.webhook_url = cfg.webhook_url or ""
                out.request_method = cfg.request_method or "GET"
                if cfg.format and cfg.format ~= "" then out.format = cfg.format end
                if cfg.headers and cfg.headers ~= "" then out.headers = cfg.headers end
            elseif selected_type == "serverchan" then
                out.token = cfg.token or ""
                if cfg.channel and cfg.channel ~= "" then out.channel = cfg.channel end
                out.noip = (cfg.noip == "1" or cfg.noip == true) and "1" or "0"
                if cfg.openid and cfg.openid ~= "" then out.openid = cfg.openid end
            elseif selected_type == "pushdeer" then
                out.pushkey = cfg.pushkey or ""
                if cfg.server and cfg.server ~= "" then out.server = cfg.server end
            elseif selected_type == "feishu" then
                out.webhook_url = cfg.feishu_webhook_url or ""
            elseif selected_type == "custom" then
                out.script_path = cfg.script_path or ""
            else
                out = cfg
            end
            self:set(section, "api_config", json.stringify(out))
        end
    end
end

s2 = m:section(NamedSection, arg[1], "sms_forward_instance", translate("SMS Forward Instances"))
s2.addremove = true
s2.anonymous = true

instance_enable = s2:option(Flag, "enable", translate("Enable"))
instance_enable.default = "0"

modem_cfg = s2:option(ListValue, "modem_cfg", translate("Modem Config"))
modem_cfg.rmempty = false

uci:foreach("qmodem", "modem-device", function(section)
    if section.state == "disabled" then
        return
    end
    local name = section.alias or section.name or section[".name"]
    if section.alias and section.name then
        name = section.alias .. " (" .. section.name .. ")"
    end
    modem_cfg:value(section[".name"], name)
end)

poll_interval = s2:option(Value, "poll_interval", translate("Poll Interval (seconds)"))
poll_interval.datatype = "range(5,600)"
poll_interval.default = "30"
poll_interval.description = translate("Polling interval in seconds (5-600)")

api_type = s2:option(ListValue, "api_type", translate("API Type"))
api_type:value("tgbot", translate("Telegram Bot"))
api_type:value("webhook", translate("Webhook"))
api_type:value("serverchan", translate("ServerChan"))
api_type:value("pushdeer", translate("PushDeer"))
api_type:value("feishu", translate("Feishu Bot"))
api_type:value("custom", translate("Custom Script"))
api_type.default = "webhook"
local orig_api_type_write = api_type.write
api_type.write = function(self, section, value)
    get_api_config(self.map, section)
    api_dirty[section] = true
    orig_api_type_write(self, section, value)
    return true
end

-- Telegram Bot
tg_bot_token = bind_api_option(s2:option(Value, "tg_bot_token", translate("Bot Token")), "bot_token")
tg_bot_token:depends("api_type", "tgbot")
tg_bot_token.placeholder = "123456:ABC-DEF1234ghIkl"

tg_chat_id = bind_api_option(s2:option(Value, "tg_chat_id", translate("Chat ID")), "chat_id")
tg_chat_id:depends("api_type", "tgbot")
tg_chat_id.placeholder = "123456789"

-- Webhook
webhook_url = bind_api_option(s2:option(Value, "webhook_url", translate("Webhook URL")), "webhook_url")
webhook_url:depends("api_type", "webhook")
webhook_url.placeholder = "https://example.com/webhook"
webhook_url.description = translate("Supports placeholders: {SENDER}, {CONTENT}, {TIME}")

webhook_headers = bind_api_option(s2:option(Value, "webhook_headers", translate("Headers (optional)")), "headers")
webhook_headers:depends("api_type", "webhook")
webhook_headers.placeholder = "Authorization: Bearer token"

webhook_format = bind_api_option(s2:option(Value, "webhook_format", translate("Message Format (optional)")), "format")
webhook_format:depends("api_type", "webhook")
webhook_format.placeholder = '{"sender":"{SENDER}","time":"{TIME}","content":"{CONTENT}"}'
webhook_format.description = translate("Custom format using placeholders: {SENDER}, {CONTENT}, {TIME}")

webhook_request_method = bind_api_option(s2:option(ListValue, "webhook_request_method", translate("Request Method")), "request_method")
webhook_request_method:depends("api_type", "webhook")
webhook_request_method:value("GET", "GET")
webhook_request_method:value("POST", "POST")

-- ServerChan
serverchan_token = bind_api_option(s2:option(Value, "serverchan_token", translate("Token")), "token")
serverchan_token:depends("api_type", "serverchan")
serverchan_token.placeholder = "SCT123456TCxyz... / sctp123t... / scx-123-..."
serverchan_token.description = translate("ServerChan SendKey (Turbo SCT..., SC3 sctp..., or Max scx-...)")

serverchan_channel = bind_api_option(s2:option(Value, "serverchan_channel", translate("Channel (optional)")), "channel")
serverchan_channel:depends("api_type", "serverchan")
serverchan_channel.placeholder = "9|66"
serverchan_channel.description = translate("Message channel, use | to separate multiple channels")

serverchan_noip = bind_api_option(s2:option(Flag, "serverchan_noip", translate("Hide IP")), "noip")
serverchan_noip:depends("api_type", "serverchan")
serverchan_noip.description = translate("Hide caller IP address")

serverchan_openid = bind_api_option(s2:option(Value, "serverchan_openid", translate("OpenID (optional)")), "openid")
serverchan_openid:depends("api_type", "serverchan")
serverchan_openid.placeholder = "openid1,openid2"
serverchan_openid.description = translate("OpenID for message forwarding, use comma to separate multiple IDs")

-- PushDeer
pushdeer_push_key = bind_api_option(s2:option(Value, "pushdeer_push_key", translate("Push Key")), "pushkey")
pushdeer_push_key:depends("api_type", "pushdeer")
pushdeer_push_key.placeholder = "PDU123456T..."
pushdeer_push_key.description = translate("PushDeer Push Key from http://pushdeer.com")

pushdeer_endpoint = bind_api_option(s2:option(Value, "pushdeer_endpoint", translate("Server (optional)")), "server")
pushdeer_endpoint:depends("api_type", "pushdeer")
pushdeer_endpoint.placeholder = "https://api2.pushdeer.com"
pushdeer_endpoint.description = translate("Custom PushDeer API endpoint, leave empty to use default")

-- Feishu
feishu_webhook_url = bind_api_option(s2:option(Value, "feishu_webhook_url", translate("Webhook URL")), "feishu_webhook_url")
feishu_webhook_url:depends("api_type", "feishu")
feishu_webhook_url.placeholder = "https://open.feishu.cn/open-apis/bot/v2/hook/xxxxx"
feishu_webhook_url.description = translate("Feishu webhook URL from your bot configuration")

-- Custom Script
custom_script_path = bind_api_option(s2:option(Value, "custom_script_path", translate("Script Path")), "script_path")
custom_script_path:depends("api_type", "custom")
custom_script_path.placeholder = "/usr/share/sms_forwarder/sms_forward_custom.sh"

return m
