local uci = require "luci.model.uci".cursor()
local dispatcher = require "luci.dispatcher"
local fs = require "nixio.fs"

m = Map("sms_forwarder", translate("SMS Forwarder Configuration"))
m.redirect = dispatcher.build_url("admin", "modem", "qmodem", "sms_forward")

-- 添加说明信息
m.description = translate("Configure SMS forwarding to various notification services")


-- 检查sms_forwarder守护进程是否存在
local daemon_exists = fs.access("/usr/bin/sms_forwarder_next") or fs.access("/usr/bin/sms_forwarder")
if not daemon_exists then
    s_warning = m:section(SimpleSection)
    s_warning.template = "cbi/nullsection" 
    local warning_html = "<div class='alert-message warning'>" ..
        "<strong>" .. translate("Warning") .. ":</strong> " ..
        translate("SMS Forwarder binary not found at /usr/bin/sms_forwarder_next. Please install the sms-forwarder-next package.") ..
        "</div>"
    s_warning.render = function(self, section)
        return warning_html
    end
end

-- SMS转发总开关
s = m:section(NamedSection, "sms_forward", "sms_forward", translate("SMS Forward Service"))
s.addremove = false

enable = s:option(Flag, "enable", translate("Enable SMS Forward Service"))
enable.default = "0"
enable.rmempty = false
enable.description = translate("Enable the SMS forward daemon service. When enabled, the daemon will start automatically.")

-- 全局配置选项
log_level = s:option(ListValue, "log_level", translate("Log Level"))
log_level:value("error", translate("Error"))
log_level:value("warn", translate("Warning"))
log_level:value("info", translate("Info"))
log_level:value("debug", translate("Debug"))
log_level.default = "info"
log_level.description = translate("Set the logging verbosity level for the SMS daemon.")

-- SMS转发实例配置
s2 = m:section(TypedSection, "sms_forward_instance", translate("SMS Forward Instances"))
s2.addremove = true
s2.anonymous = true
s2.template = "cbi/tblsection"
s2.extedit = dispatcher.build_url("admin", "modem", "qmodem", "sms_forward_extedit", "%s")
s2.description = translate("Configure SMS forwarding instances for different modems and services")

-- 实例启用开关
instance_enable = s2:option(Flag, "enable", translate("Enable"))
instance_enable.width = "8%"
instance_enable.default = "0"

-- Bind modem config
modem_cfg = s2:option(ListValue, "modem_cfg", translate("Modem Config"))
modem_cfg.width = "18%"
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

-- 轮询间隔
poll_interval = s2:option(Value, "poll_interval", translate("Poll Interval (seconds)"))
poll_interval.width = "12%"
poll_interval.datatype = "range(5,600)"
poll_interval.default = "30"
poll_interval.description = translate("Polling interval in seconds (5-600)")

-- API类型
api_type = s2:option(ListValue, "api_type", translate("API Type"))
api_type.width = "15%"
api_type:value("tgbot", translate("Telegram Bot"))
api_type:value("webhook", translate("Webhook"))
api_type:value("serverchan", translate("ServerChan"))
api_type:value("pushdeer", translate("PushDeer"))
api_type:value("feishu", translate("Feishu Bot"))
api_type:value("custom", translate("Custom Script"))
api_type.default = "webhook"

if fs.stat("/tmp/sms_forwarder_combined.json") then
--读取 /tmp/sms_forwarder_combined.json 的内容并展示（只读）
    c = s:option(TextValue, "_c", translate("SMS Forwarder Configuration"))
    c.readonly = true
    c.rows = 15

    v = fs.readfile("/tmp/sms_forwarder_combined.json")
    c.cfgvalue = function()
        return v
    end
end
return m
