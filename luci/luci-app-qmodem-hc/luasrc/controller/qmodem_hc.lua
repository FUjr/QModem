module("luci.controller.qmodem_hc", package.seeall)
local http = require "luci.http"
local fs = require "nixio.fs"
local nixio = require "nixio"
local json = require("luci.jsonc")
local sys = require "luci.sys"
function index()
    --sim卡配置
	entry({"admin", "modem", "qmodem", "modem_sim"}, cbi("qmodem_hc/modem_sim"), luci.i18n.translate("SIM Config"), 23).leaf = true
	entry({"admin", "modem", "qmodem", "set_sim"}, post("setSIM"), nil).leaf = true
	entry({"admin", "modem", "qmodem", "get_sim"}, call("getSIM"), nil).leaf = true
end

function getSimSlot(sim_path)
    local sim_slot = fs.readfile(sim_path)
    if not sim_slot then
        return "UNKNOWN"
    end
    local current_slot = string.match(sim_slot, "%d")
    if current_slot == "0" then
        return "SIM2"
    elseif current_slot ~= nil then
        return "SIM1"
    else
        return "UNKNOWN"
    end
end

function getNextBootSlot()
    local res = sys.process.exec({ "/usr/sbin/fw_printenv", "-n", "sim2" }, true, false)
    local nextboot_slot = (res and res.stdout or ""):gsub("%s+", "")
    if nextboot_slot == "" then
        return "SIM1"
    else
        return "SIM2"
    end
end

function writeJsonResponse(current_slot, nextboot_slot)
    local result_json = {}
    result_json["current_slot"] = current_slot
    result_json["nextboot_slot"] = nextboot_slot
    luci.http.prepare_content("application/json")
    luci.http.write_json(result_json)
end

function getSIM()
    local sim_path = "/sys/class/gpio/sim/value"
    local current_slot = getSimSlot(sim_path)
    local nextboot_slot = getNextBootSlot()
    writeJsonResponse(current_slot, nextboot_slot)
end

function setSIM()
    local sim_gpio = "/sys/class/gpio/sim/value"
    local modem_gpio = "/sys/class/gpio/4g/value"
    local sim_slot = http.formvalue("slot")
    if sim_slot ~= "SIM1" and sim_slot ~= "SIM2" then
        luci.http.status(400, "Bad Request")
        luci.http.prepare_content("application/json")
        luci.http.write_json({ error = "invalid slot" })
        return
    end
    local pre_detect = getSimSlot(sim_gpio)

    local reset_module = 1
    if pre_detect == sim_slot then
        reset_module = 0
    end
    if sim_slot == "SIM1" then
        fs.writefile(sim_gpio, "1")
        sys.process.exec({ "/usr/sbin/fw_setenv", "sim2" }, false, false)
    else
        fs.writefile(sim_gpio, "0")
        sys.process.exec({ "/usr/sbin/fw_setenv", "sim2", "1" }, false, false)
    end
    if reset_module == 1 then
        fs.writefile(modem_gpio, "0")
        nixio.nanosleep(1, 0)
        fs.writefile(modem_gpio, "1")
    end
    local current_slot = getSimSlot(sim_gpio)
    local nextboot_slot = getNextBootSlot()
    writeJsonResponse(current_slot, nextboot_slot)
end
