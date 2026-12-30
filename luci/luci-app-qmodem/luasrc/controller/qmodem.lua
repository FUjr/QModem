-- Copyright 2024 Siriling <siriling@qq.com>
-- Copyright 2024 FJR <fjrcn@outlook.com>
module("luci.controller.qmodem", package.seeall)
local http = require "luci.http"
local fs = require "nixio.fs"
local json = require("luci.jsonc")
local sys = require "luci.sys"
uci = luci.model.uci.cursor()
local script_path="/usr/share/qmodem/"
local run_path="/tmp/run/qmodem/"
local modem_ctrl_path = "/usr/share/qmodem/modem_ctrl.sh"

local READ_ONLY_ACTIONS = {
	base_info = true,
	cell_info = true,
	get_at_cfg = true,
	get_copyright = true,
	get_current_band = true,
	get_current_band_capabilities = true,
	get_disabled_features = true,
	get_dns = true,
	get_imei = true,
	get_lockband = true,
	get_mode = true,
	get_neighborcell = true,
	get_network_prefer = true,
	get_reboot_caps = true,
	get_sim_slot = true,
	get_sim_switch_capabilities = true,
	get_sms = true,
	get_stats = true,
	info = true,
	network_info = true,
	sim_info = true,
}

local WRITE_ACTIONS = {
	clear_dial_log = true,
	do_reboot = true,
	send_at = true,
	set_imei = true,
	set_lockband = true,
	set_mode = true,
	set_neighborcell = true,
	set_network_prefer = true,
}

local function is_safe_dev_path(path)
	if type(path) ~= "string" then
		return false
	end
	if not path:match("^/dev/[A-Za-z0-9_./-]+$") then
		return false
	end
	if path:find("..", 1, true) or path:find("//", 1, true)
		or path:find("/./", 1, true) or path:sub(-2) == "/."
		or path:sub(-1) == "/" then
		return false
	end
	return true
end

local function field_contains_port(val, target)
	if type(val) == "string" then
		if val == target then
			return true
		end
		for token in val:gmatch("%S+") do
			if token == target then
				return true
			end
		end
	elseif type(val) == "table" then
		for _, item in ipairs(val) do
			if item == target then
				return true
			end
		end
	end
	return false
end

local function is_owned_at_port(at_port, cfg_id)
	if not is_safe_dev_path(at_port) then
		return false
	end
	local owned = false
	uci:foreach("qmodem", "modem-device", function(modem_device)
		if modem_device["state"] == "disabled" then
			return
		end
		if cfg_id and modem_device[".name"] ~= cfg_id then
			return
		end
		if field_contains_port(modem_device["at_port"], at_port)
			or field_contains_port(modem_device["ports"], at_port)
			or field_contains_port(modem_device["valid_at_ports"], at_port) then
			owned = true
			return false
		end
	end)
	return owned
end

local function exec_stdout(cmd, args)
	local argv = { cmd }
	for _, a in ipairs(args or {}) do
		argv[#argv + 1] = tostring(a)
	end
	local res = sys.process.exec(argv, true, false)
	if res and res.stdout then
		return res.stdout
	end
	return ""
end

function index()
    if not nixio.fs.access("/etc/config/qmodem") then
        return
    end
	entry({"admin", "modem"}, firstchild(), _("Modem"), 25).dependent=false
	entry({"admin", "modem", "qmodem"}, alias("admin", "modem", "qmodem", "modem_info"), luci.i18n.translate("QModem"), 100).dependent = true
	--模块信息
	entry({"admin", "modem", "qmodem", "modem_info"}, template("qmodem/modem_info"), luci.i18n.translate("QModem Information"),2).leaf = true
	entry({"admin", "modem", "qmodem", "get_modem_cfg"}, call("getModemCFG"), nil).leaf = true
	entry({"admin", "modem", "qmodem", "modem_ctrl"}, call("modemCtrl")).leaf = true
	--拨号配置
	entry({"admin", "modem", "qmodem", "dial_overview"},cbi("qmodem/dial_overview"),luci.i18n.translate("Dial Overview"),3).leaf = true
	entry({"admin", "modem", "qmodem", "dial_config"}, cbi("qmodem/dial_config")).leaf = true
	entry({"admin", "modem", "qmodem", "modems_dial_overview"}, call("getOverviews"), nil).leaf = true
	--模块调试
	entry({"admin", "modem", "qmodem", "modem_debug"},template("qmodem/modem_debug"),luci.i18n.translate("Advance Modem Settings"),4).leaf = true
	entry({"admin", "modem", "qmodem", "send_at_command"}, post("sendATCommand"), nil).leaf = true

	--Qmodem设置
	entry({"admin", "modem", "qmodem", "settings"}, cbi("qmodem/settings"), luci.i18n.translate("QModem Settings"),100).leaf = true
	entry({"admin", "modem", "qmodem", "slot_config"}, cbi("qmodem/slot_config")).leaf = true
	entry({"admin", "modem", "qmodem", "modem_config"}, cbi("qmodem/modem_config")).leaf = true
end

function translate_modem_info(result)
	if type(result) ~= "table" then
		return {}
	end
	local modem_info = result["modem_info"]
	if type(modem_info) ~= "table" then
		return {}
	end
	local response = {}
	for k,entry in pairs(modem_info) do
		if type(entry) == "table" then
			local key = entry["key"]
			local full_name = entry["full_name"]
			if full_name then
				full_name = luci.i18n.translate(full_name)
			elseif key then
				full_name = luci.i18n.translate(key)
			end
			entry["full_name"] = full_name
			if entry["class"] then
				entry["class"] = luci.i18n.translate(entry["class"])
			end
			table.insert(response, entry)
		end
	end
	return response
end

function modemCtrl()
	local action = http.formvalue("action")
	local cfg_id = http.formvalue("cfg")
	local params = http.formvalue("params")
	local translate = http.formvalue("translate")

	if type(action) ~= "string" or type(cfg_id) ~= "string"
		or (params ~= nil and type(params) ~= "string")
		or not action:match("^[a-z0-9_]+$") or not cfg_id:match("^[A-Za-z0-9_]+$")
		or (not READ_ONLY_ACTIONS[action] and not WRITE_ACTIONS[action]) then
		http.status(400, "Bad Request")
		http.prepare_content("application/json")
		http.write_json({ error = "invalid action or cfg" })
		return
	end

	if uci:get("qmodem", cfg_id) ~= "modem-device"
		or uci:get("qmodem", cfg_id, "state") == "disabled" then
		http.status(400, "Bad Request")
		http.prepare_content("application/json")
		http.write_json({ error = "invalid modem instance" })
		return
	end

	if WRITE_ACTIONS[action] then
		if http.getenv("REQUEST_METHOD") ~= "POST" then
			http.status(405, "Method Not Allowed")
			http.prepare_content("application/json")
			http.write_json({ error = "POST required" })
			return
		end
		if not luci.dispatcher.test_post_security or not luci.dispatcher.test_post_security() then
			return
		end
	end

	if action == "send_at" then
		local parsed = params and json.parse(params)
		if type(parsed) ~= "table"
			or not is_owned_at_port(parsed.port, cfg_id)
			or type(parsed.at) ~= "string"
			or #parsed.at == 0 or #parsed.at > 2048
			or parsed.at:find("[\r\n%z]") then
			http.status(400, "Bad Request")
			http.prepare_content("application/json")
			http.write_json({ error = "invalid AT port or command" })
			return
		end
	end

	local args = { action, cfg_id }
	if params then
		args[#args + 1] = params
	end
	local result = exec_stdout(modem_ctrl_path, args)
	if translate == "1" then
		local modem_more_info = json.parse(result)
		modem_more_info = translate_modem_info(modem_more_info)
		result = json.stringify(modem_more_info)
	end
	luci.http.prepare_content("application/json")
	luci.http.write(result)
end

--[[
@Description 执行AT命令
@Params
	at_port AT串口
	at_command AT命令
]]
function at(at_port,at_command)
	if not is_owned_at_port(at_port) then
		return ""
	end
	if type(at_command) ~= "string" or #at_command == 0 or #at_command > 2048 or at_command:find("[\r\n%z]") then
		return ""
	end
	local result = exec_stdout("/bin/sh", {
		"-c",
		". \"$1\" && at \"$2\" \"$3\"",
		"_",
		script_path .. "modem_util.sh",
		at_port,
		at_command
	})
	result = string.gsub(result, "\r", "")
	return result
end


--[[
@Description 获取模组信息
]]
function getOverviews()
	-- 获取所有模组
	local modems={}
	local logs={}
	uci:foreach("qmodem", "modem-device", function (modem_device)
		section_name = modem_device[".name"]
		modem_name = modem_device["name"] or luci.i18n.translate("Unknown")
		alias = modem_device["alias"]
		modem_state = modem_device["state"]
		if modem_state == "disabled" then
			return
		end
--模组信息部分
		local result = exec_stdout(modem_ctrl_path, { "base_info", section_name })
		local json_result = json.parse(result)
		local modem_info = (type(json_result) == "table" and type(json_result["modem_info"]) == "table") and json_result["modem_info"] or {}
		tmp_info = {}
		if alias then
			title = alias .. "("..modem_name..")"
		else
			title = modem_name
		end
		name = {
			type = "plain_text",
			key = "name",
			value = title
		}
		table.insert(tmp_info, name)
		for k,v in pairs(modem_info) do
			full_name = v["full_name"]
			if full_name then
				v["full_name"] = luci.i18n.translate(full_name)
			end
			table.insert(tmp_info, v)
		end
		table.insert(modems, tmp_info)
	--拨号日志部分
	log_path = run_path..section_name.."_dir/dial_log"
	if fs.access(log_path) then
		log_msg = fs.readfile(log_path)
		modem_log = {}
		modem_log["log_msg"] = log_msg
		modem_log["section_name"] = section_name
		if alias then
			modem_log["name"] = alias .. "("..modem_name..")"
		else
			modem_log["name"] = modem_name
		end
		table.insert(logs, modem_log)
	end
	end)
	
	-- 设置值
	local data={}
	data["modems"]=modems
	data["logs"]=logs
	luci.http.prepare_content("application/json")
	luci.http.write_json(data)
end

function getModemCFG()

	local cfgs={}
	local translation={}

	uci:foreach("qmodem", "modem-device", function (modem_device)
		modem_state = modem_device["state"]
		if modem_state == "disabled" then
			return
		end
		--获取模组的备注
		local network=modem_device["modem"]
		local alias=modem_device["alias"]
		local config_name=modem_device[".name"]
		--设置模组AT串口
		local cfg = modem_device[".name"]
		if modem_device["at_port"] ~= nil then
			local at_port=modem_device["at_port"]
			local name=(modem_device["name"] or "unknown"):upper()
			local config = {}
			if alias then
				config["name"] = alias .. "("..name..")"
			else
				config["name"] = name
			end
			config["at_port"] = at_port
			config["cfg"] = cfg
			table.insert(cfgs, config)
		end
	end)

	-- 设置值
	local data={}
	data["cfgs"]=cfgs
	data["translation"]=translation

	-- 写入Web界面
	luci.http.prepare_content("application/json")
	luci.http.write_json(data)
end



function sendATCommand()
	local at_port = http.formvalue("port")
	local at_command = http.formvalue("command")

	if not is_owned_at_port(at_port)
		or type(at_command) ~= "string"
		or #at_command == 0 or #at_command > 2048
		or at_command:find("[\r\n%z]") then
		http.status(400, "Bad Request")
		http.prepare_content("application/json")
		http.write_json({ error = "invalid AT port or command" })
		return
	end

	local response={}
	response["response"]=at(at_port,at_command)
	response["time"]=os.date("%Y-%m-%d %H:%M:%S")

	-- 写入Web界面
	luci.http.prepare_content("application/json")
	luci.http.write_json(response)
end
