<!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.0 Transitional//EN" "http://www.w3.org/TR/xhtml1/DTD/xhtml1-transitional.dtd">
<html xmlns="http://www.w3.org/1999/xhtml">
<head>
<meta http-equiv="X-UA-Compatible" content="IE=Edge" />
<meta http-equiv="Content-Type" content="text/html; charset=utf-8" />
<meta http-equiv="Pragma" content="no-cache" />
<meta http-equiv="Expires" content="-1" />
<link rel="shortcut icon" href="images/favicon.png" />
<link rel="icon" href="images/favicon.png" />
<title>软件中心 - sing-box</title>
<link rel="stylesheet" type="text/css" href="index_style.css" />
<link rel="stylesheet" type="text/css" href="form_style.css" />
<link rel="stylesheet" type="text/css" href="css/element.css" />
<link rel="stylesheet" type="text/css" href="res/softcenter.css" />
<script type="text/javascript" src="/js/jquery.js"></script>
<script type="text/javascript" src="/state.js"></script>
<script type="text/javascript" src="/help.js"></script>
<script type="text/javascript" src="/general.js"></script>
<script type="text/javascript" src="/popup.js"></script>
<script type="text/javascript" src="/res/softcenter.js"></script>
<style type="text/css">
	.singbox-note { line-height: 1.7; margin: 8px 4px 14px 4px; }
	.singbox-status-ok { color: #7fff7f; font-weight: bold; }
	.singbox-status-warn { color: #ffcc66; font-weight: bold; }
	.singbox-status-danger { color: #ff7777; font-weight: bold; }
	.singbox-status-off { color: #d0d0d0; font-weight: bold; }
	.singbox-actions { padding: 16px 0 4px 0; text-align: center; line-height: 38px; }
	.singbox-actions input { margin: 0 4px; }
	.singbox-log { width: 98%; height: 280px; resize: vertical; font-family: "Lucida Console", Monaco, monospace; font-size: 11px; }
	.singbox-core-log { height: 240px; }
	.singbox-secret { width: 94%; }
	.singbox-select { min-width: 260px; max-width: 96%; }
	.singbox-inline-note { color: #FCB77A; margin-left: 5px; }
	.singbox-secret-state { color: #c9c9c9; margin-left: 6px; }
	.singbox-clear-secret { margin-top: 5px; display: inline-block; }
	.singbox-action-state { display: inline-block; min-height: 18px; line-height: 18px; word-break: break-all; }
	.singbox-last-error { display: inline-block; max-width: 560px; word-break: break-all; }
</style>
<script type="text/javascript">
var singboxStatusTimer = null;
var singboxLogTimer = null;
var singboxCoreLogTimer = null;
var singboxStatusActive = false;
var singboxLogActive = false;
var singboxCoreLogActive = false;
var singboxState = {
	savedUrl1: false,
	savedUrl2: false,
	selected: "auto",
	nodeCount: 0,
	action: null
};

function menu_hook(title, tab) {
	tabtitle[tabtitle.length - 1] = new Array("", "sing-box");
	tablink[tablink.length - 1] = new Array("", "Module_singbox.asp");
}

function byId(id) {
	return document.getElementById(id);
}

function setText(id, value) {
	var element = byId(id);
	var text = value === null || typeof value === "undefined" ? "" : String(value);
	if (!element) {
		return;
	}
	if (typeof element.textContent !== "undefined") {
		element.textContent = text;
	} else {
		element.innerText = text;
	}
}

function normalValue(value) {
	if (value === null || typeof value === "undefined" || value === "null") {
		return "";
	}
	return String(value);
}

function cleanText(value, maxLength) {
	var text = normalValue(value).replace(/[\x00-\x1f\x7f]/g, " ");
	if (maxLength && text.length > maxLength) {
		text = text.substring(0, maxLength) + "…";
	}
	return text;
}

function init() {
	show_menu(menu_hook);
	buildHourOptions();
	toggleScheduleRow();
	loadConfig(true);
	pollStatus();
	pollLog();
	pollCoreLog();
}

function cleanupTimers() {
	if (singboxStatusTimer) {
		clearTimeout(singboxStatusTimer);
	}
	if (singboxLogTimer) {
		clearTimeout(singboxLogTimer);
	}
	if (singboxCoreLogTimer) {
		clearTimeout(singboxCoreLogTimer);
	}
}

if (window.addEventListener) {
	window.addEventListener("unload", cleanupTimers, false);
} else if (window.attachEvent) {
	window.attachEvent("onunload", cleanupTimers);
}

function buildHourOptions() {
	var select = byId("singbox_update_hour");
	var hour;
	if (!select || select.options.length) {
		return;
	}
	for (hour = 0; hour < 24; hour++) {
		select.options.add(new Option((hour < 10 ? "0" : "") + hour + ":00", String(hour)));
	}
}

function configureSecret(index, saved) {
	var input = byId("singbox_sub_url_" + index);
	var clearBox = byId("singbox_sub_url_" + index + "_clear");
	input.value = "";
	input.disabled = false;
	input.setAttribute("placeholder", saved ? "已保存（留空保持不变）" : "请输入 HTTPS 订阅地址");
	clearBox.checked = false;
	clearBox.disabled = !saved;
	setText("singbox_sub_url_" + index + "_state", saved ? "已保存并隐藏" : "尚未保存");
}

function secretEdited(index) {
	var clearBox = byId("singbox_sub_url_" + index + "_clear");
	if (byId("singbox_sub_url_" + index).value) {
		clearBox.checked = false;
	}
}

function toggleSecretClear(index) {
	var input = byId("singbox_sub_url_" + index);
	var clearBox = byId("singbox_sub_url_" + index + "_clear");
	if (clearBox.checked) {
		input.value = "";
		input.disabled = true;
	} else {
		input.disabled = false;
	}
}

function loadConfig(refreshNodes) {
	$.ajax({
		type: "GET",
		url: "/_api/singbox_",
		dataType: "json",
		cache: false,
		timeout: 10000,
		success: function(data) {
			var dbus = data && data.result && data.result[0] ? data.result[0] : {};
			var mode = normalValue(dbus.singbox_mode);
			var level = normalValue(dbus.singbox_log_level);
			var hour = normalValue(dbus.singbox_update_hour);
			singboxState.savedUrl1 = normalValue(dbus.singbox_sub_url_1_set) === "1";
			singboxState.savedUrl2 = normalValue(dbus.singbox_sub_url_2_set) === "1";
			singboxState.selected = normalValue(dbus.singbox_selected) || "auto";
			byId("singbox_enable").checked = normalValue(dbus.singbox_enable) === "1";
			byId("singbox_mode").value = mode === "global" || mode === "direct" ? mode : "china_direct";
			byId("singbox_udp_enable").checked = normalValue(dbus.singbox_udp_enable) === "1";
			byId("singbox_log_level").value = level === "debug" || level === "info" || level === "error" ? level : "warn";
			byId("singbox_auto_update").checked = normalValue(dbus.singbox_auto_update) === "1";
			byId("singbox_update_hour").value = /^(?:[0-9]|1[0-9]|2[0-3])$/.test(hour) ? hour : "4";
			setText("singbox_plugin_version", normalValue(dbus.singbox_version) || "0.1.1");
			configureSecret(1, singboxState.savedUrl1);
			configureSecret(2, singboxState.savedUrl2);
			toggleScheduleRow();
			/* Actual subscription URLs use a separate DBus prefix and are never returned by this GET. */
			if (refreshNodes) {
				loadNodes(singboxState.selected);
			}
			if (!singboxState.action) {
				setButtons(false);
			}
		},
		error: function() {
			setButtons(true);
			showActionMessage("读取插件设置失败，请确认软件中心服务正常后刷新页面。", "danger");
			if (refreshNodes) {
				loadNodes("auto");
			}
		}
	});
}

function addNodeOption(select, label, value) {
	var option = new Option(cleanText(label, 96), cleanText(value, 80));
	select.options.add(option);
}

function loadNodes(desired) {
	$.ajax({
		type: "GET",
		url: "/_temp/singbox_nodes.json",
		dataType: "json",
		cache: false,
		timeout: 10000,
		success: function(data) {
			var select = byId("singbox_selected");
			var nodes = data && data.nodes && data.nodes.length ? data.nodes : [];
			var used = {};
			var matched = false;
			var i;
			var tag;
			var type;
			select.options.length = 0;
			for (i = 0; i < nodes.length && i < 257; i++) {
				tag = cleanText(nodes[i] && nodes[i].tag, 80);
				type = cleanText(nodes[i] && nodes[i].type, 24);
				if (!tag || used["$" + tag]) {
					continue;
				}
				used["$" + tag] = true;
				addNodeOption(select, tag === "auto" ? "自动选择（urltest）" : tag + (type ? "  [" + type + "]" : ""), tag);
				if (tag === desired) {
					matched = true;
				}
			}
			if (!used["$auto"]) {
				addNodeOption(select, "自动选择（urltest）", "auto");
				if (desired === "auto") {
					matched = true;
				}
			}
			if (!matched && desired && desired !== "auto") {
				addNodeOption(select, "当前已选：" + cleanText(desired, 64) + "（节点列表中暂不可用）", desired);
			}
			select.value = desired || "auto";
			if (select.selectedIndex < 0) {
				select.value = "auto";
			}
			singboxState.nodeCount = data && !isNaN(parseInt(data.count, 10)) ? parseInt(data.count, 10) : Math.max(nodes.length - 1, 0);
			setText("singbox_node_count", String(singboxState.nodeCount));
		},
		error: function() {
			var select = byId("singbox_selected");
			select.options.length = 0;
			addNodeOption(select, "自动选择（尚无节点列表）", "auto");
			if (desired && desired !== "auto") {
				addNodeOption(select, "当前已选：" + cleanText(desired, 64), desired);
				select.value = desired;
			}
			singboxState.nodeCount = 0;
			setText("singbox_node_count", "0");
		}
	});
}

function toggleScheduleRow() {
	var row = byId("singbox_schedule_row");
	if (row) {
		row.style.display = byId("singbox_auto_update").checked ? "" : "none";
	}
}

function effectiveUrlExists(index) {
	var entered = $.trim(byId("singbox_sub_url_" + index).value || "");
	var clearChecked = byId("singbox_sub_url_" + index + "_clear").checked;
	if (clearChecked) {
		return false;
	}
	if (entered) {
		return true;
	}
	return index === 1 ? singboxState.savedUrl1 : singboxState.savedUrl2;
}

function validateUrlInput(index) {
	var value = $.trim(byId("singbox_sub_url_" + index).value || "");
	if (!value || byId("singbox_sub_url_" + index + "_clear").checked) {
		return true;
	}
	if (/\r|\n/.test(value) || !/^https?:\/\//i.test(value)) {
		alert("订阅地址 " + index + " 必须是单行的 HTTP 或 HTTPS 地址。");
		byId("singbox_sub_url_" + index).focus();
		return false;
	}
	return true;
}

function collectFields(action) {
	var fields = {};
	var url1 = $.trim(byId("singbox_sub_url_1").value || "");
	var url2 = $.trim(byId("singbox_sub_url_2").value || "");
	var clear1 = byId("singbox_sub_url_1_clear").checked;
	var clear2 = byId("singbox_sub_url_2_clear").checked;
	if (!validateUrlInput(1) || !validateUrlInput(2)) {
		return null;
	}
	if (action === "update-subscription" && !effectiveUrlExists(1) && !effectiveUrlExists(2)) {
		alert("请先填写至少一个订阅地址。已保存的地址保持隐藏，不需要重复填写。");
		return null;
	}
	if (action !== "update-subscription" && byId("singbox_auto_update").checked && !effectiveUrlExists(1) && !effectiveUrlExists(2)) {
		alert("启用自动更新前，请先保存至少一个订阅地址。");
		return null;
	}
	if (clear1) {
		fields.sbx_sub_url_1 = "";
		fields.singbox_sub_url_1_set = "0";
	} else if (url1) {
		fields.sbx_sub_url_1 = url1;
		fields.singbox_sub_url_1_set = "1";
	}
	if (clear2) {
		fields.sbx_sub_url_2 = "";
		fields.singbox_sub_url_2_set = "0";
	} else if (url2) {
		fields.sbx_sub_url_2 = url2;
		fields.singbox_sub_url_2_set = "1";
	}
	/* Updating a subscription must not silently apply enable, routing or UDP changes. */
	if (action !== "update-subscription") {
		fields.singbox_enable = byId("singbox_enable").checked ? "1" : "0";
		fields.singbox_mode = byId("singbox_mode").value;
		fields.singbox_selected = byId("singbox_selected").value || "auto";
		fields.singbox_udp_enable = byId("singbox_udp_enable").checked ? "1" : "0";
		fields.singbox_log_level = byId("singbox_log_level").value;
		fields.singbox_auto_update = byId("singbox_auto_update").checked ? "1" : "0";
		fields.singbox_update_hour = byId("singbox_update_hour").value;
	}
	return fields;
}

function setButtons(disabled) {
	var ids = ["singbox_apply", "singbox_update", "singbox_restart", "singbox_stop", "singbox_clear_log"];
	var i;
	for (i = 0; i < ids.length; i++) {
		byId(ids[i]).disabled = disabled;
	}
}

function showActionMessage(message, kind) {
	var element = byId("singbox_action_state");
	element.className = "singbox-action-state " + (kind === "ok" ? "singbox-status-ok" : kind === "danger" ? "singbox-status-danger" : kind === "warn" ? "singbox-status-warn" : "singbox-status-off");
	setText("singbox_action_state", message);
}

function countMarkers(text) {
	var matches = String(text || "").match(/XU6J03M6/g);
	return matches ? matches.length : 0;
}

function actionLabel(action) {
	if (action === "apply") { return "保存并应用"; }
	if (action === "update-subscription") { return "更新订阅"; }
	if (action === "restart") { return "重启服务"; }
	if (action === "stop") { return "停止服务"; }
	if (action === "clear-log") { return "清空日志"; }
	return "管理操作";
}

function runAction(action) {
	var fields = {};
	if (singboxState.action) {
		return;
	}
	if (action === "stop" && !confirm("确定停止 sing-box 吗？停止流程会先撤销本插件自己的透明代理规则。")) {
		return;
	}
	if (action === "clear-log" && !confirm("确定清空 sing-box 管理日志和核心日志吗？")) {
		return;
	}
	if (action === "apply" || action === "update-subscription" || action === "restart") {
		fields = collectFields(action);
		if (fields === null) {
			return;
		}
		if ((action === "apply" || action === "restart") && fields.singbox_enable === "1" && singboxState.nodeCount === 0) {
			if (!confirm("当前节点数为 0，启用或重启很可能失败并保持直连。仍要继续吗？")) {
				return;
			}
		}
	}
	setButtons(true);
	showActionMessage("正在准备“" + actionLabel(action) + "”…", "warn");
	$.ajax({
		type: "GET",
		url: "/_temp/singbox_log.txt",
		dataType: "text",
		cache: false,
		timeout: 8000,
		success: function(text) {
			postAction(action, fields, String(text || ""));
		},
		error: function(xhr) {
			if (xhr && xhr.status === 404) {
				postAction(action, fields, "");
			} else {
				setButtons(false);
				showActionMessage("无法建立日志基线，操作未提交；请刷新页面后重试。", "danger");
			}
		}
	});
}

function postAction(action, fields, baselineText) {
	var requestId = parseInt(Math.random() * 100000000, 10);
	var postData = {
		"id": requestId,
		"method": "singbox_config.sh",
		"params": [action],
		"fields": fields || {}
	};
	singboxState.action = {
		name: action,
		baselineCount: countMarkers(baselineText),
		baselineLength: baselineText.length,
		baselineText: baselineText,
		postedAt: (new Date()).getTime(),
		acknowledged: false
	};
	$.ajax({
		type: "POST",
		url: "/_api/",
		data: JSON.stringify(postData),
		dataType: "json",
		cache: false,
		timeout: 15000,
		success: function(response) {
			if (!response || String(response.result) !== String(requestId)) {
				failAction("软件中心没有确认请求，操作状态未知；请先查看日志。", true);
				return;
			}
			if (singboxState.action) {
				singboxState.action.acknowledged = true;
				singboxState.action.postedAt = (new Date()).getTime();
			}
			showActionMessage("“" + actionLabel(action) + "”已提交，等待后台完成标记…", "warn");
			kickLog(100);
			kickCoreLog(300);
		},
		error: function() {
			failAction("提交响应失败，操作是否执行未知；请勿立即重复点击，先查看日志和运行状态。", true);
		}
	});
}

function failAction(message, uncertain) {
	singboxState.action = null;
	setButtons(false);
	showActionMessage(message, uncertain ? "warn" : "danger");
	kickStatus(200);
	kickLog(300);
	kickCoreLog(500);
}

function finishAction() {
	var finished = singboxState.action;
	if (!finished) {
		return;
	}
	singboxState.action = null;
	setButtons(false);
	showActionMessage("“" + actionLabel(finished.name) + "”后台处理完成；请核对运行状态和日志。", "ok");
	loadConfig(true);
	kickStatus(100);
	kickLog(300);
	kickCoreLog(300);
}

function inspectActionCompletion(text) {
	var action = singboxState.action;
	var elapsed;
	var markerCount;
	var complete = false;
	if (!action || !action.acknowledged) {
		return;
	}
	elapsed = (new Date()).getTime() - action.postedAt;
	if (elapsed > 360000) {
		failAction("等待后台完成超过 6 分钟。后台可能仍在工作，请勿连续重复操作，先查看日志和状态。", true);
		return;
	}
	markerCount = countMarkers(text);
	if (action.name === "clear-log") {
		complete = elapsed >= 400 && markerCount > 0;
	} else if (markerCount > action.baselineCount) {
		complete = true;
	} else if (text.length < action.baselineLength && markerCount > 0) {
		complete = true;
	}
	if (complete) {
		finishAction();
	}
}

function parseStatus(response) {
	var value = response ? response.result : null;
	if (value && typeof value === "object") {
		return value;
	}
	if (typeof value === "string") {
		try {
			return JSON.parse(value);
		} catch (ignore) {
			return null;
		}
	}
	return null;
}

function networkLabel(value) {
	var network = normalValue(value);
	if (network.indexOf("attached-tcp-udp:") === 0) {
		return "TCP 与 UDP 已接管（" + cleanText(network.substring(17), 24) + "）";
	}
	if (network.indexOf("attached-tcp-only:") === 0) {
		return "仅 TCP 已接管，UDP 直连（" + cleanText(network.substring(18), 24) + "）";
	}
	if (network === "direct" || network === "") {
		return "直连（未挂载代理规则）";
	}
	return cleanText(network, 80);
}

function renderStatus(status) {
	var running = status && (status.running === 1 || status.running === "1");
	var network = status ? normalValue(status.network) : "";
	var health = status ? normalValue(status.health) : "";
	var runtime = byId("singbox_runtime");
	if (health === "recovery-required") {
		runtime.className = "singbox-status-danger";
		setText("singbox_runtime", "配置事务未完成，已阻止自动重挂；请重新应用设置");
	} else if (health === "direct-bypass" && !running && network === "direct") {
		runtime.className = "singbox-status-ok";
		setText("singbox_runtime", "直连旁路（核心和规则未运行）");
	} else if (health === "fail-open" && !running && network === "direct") {
		runtime.className = "singbox-status-danger";
		setText("singbox_runtime", "核心异常，已故障直通（当前直连）");
	} else if (running && network.indexOf("attached-") === 0) {
		runtime.className = "singbox-status-ok";
		setText("singbox_runtime", "运行中（PID " + cleanText(status.pid, 16) + "）");
	} else if (running) {
		runtime.className = "singbox-status-warn";
		setText("singbox_runtime", "核心运行中，网络保持直连");
	} else if (network && network !== "direct") {
		runtime.className = "singbox-status-danger";
		setText("singbox_runtime", "核心未运行，但检测到异常网络状态");
	} else {
		runtime.className = "singbox-status-off";
		setText("singbox_runtime", "未运行（直连）");
	}
	setText("singbox_network", networkLabel(network));
	setText("singbox_core_version", status && status.core_version ? cleanText(status.core_version, 80) : "未检测到");
	setText("singbox_runtime_detail", status && status.runtime_status ? cleanText(status.runtime_status, 80) : "stopped");
	setText("singbox_last_error", status && status.last_error ? cleanText(redactLog(status.last_error), 300) : "无");
	if (status && !isNaN(parseInt(status.node_count, 10))) {
		singboxState.nodeCount = parseInt(status.node_count, 10);
		setText("singbox_node_count", String(singboxState.nodeCount));
	}
}

function kickStatus(delay) {
	if (singboxStatusTimer) {
		clearTimeout(singboxStatusTimer);
	}
	singboxStatusTimer = setTimeout(pollStatus, delay || 0);
}

function pollStatus() {
	var requestId;
	var postData;
	if (singboxStatusActive) {
		return;
	}
	singboxStatusActive = true;
	requestId = parseInt(Math.random() * 100000000, 10);
	postData = {"id": requestId, "method": "singbox_status.sh", "params": [], "fields": {}};
	$.ajax({
		type: "POST",
		url: "/_api/",
		data: JSON.stringify(postData),
		dataType: "json",
		cache: false,
		timeout: 10000,
		success: function(response) {
			var status = parseStatus(response);
			if (status) {
				renderStatus(status);
			} else {
				var runtime = byId("singbox_runtime");
				runtime.className = "singbox-status-danger";
				setText("singbox_runtime", "状态响应无法解析");
			}
		},
		error: function() {
			var runtime = byId("singbox_runtime");
			runtime.className = "singbox-status-danger";
			setText("singbox_runtime", "状态查询失败");
		},
		complete: function() {
			singboxStatusActive = false;
			kickStatus(singboxState.action ? 2000 : 5000);
		}
	});
}

function redactLog(text) {
	var safe = String(text || "").replace(/XU6J03M6/g, "");
	safe = safe.replace(/\bhttps?:\/\/[^\s<>"']+/gi, "[订阅地址已隐藏]");
	safe = safe.replace(/\b(?:ss|vmess|vless|trojan|hysteria2|hy2|tuic|anytls|socks|socks5):\/\/[^\s<>"']+/gi, "[节点链接已隐藏]");
	safe = safe.replace(/("(?:password|token|uuid|private_key|auth|authorization)"\s*:\s*")[^"]*"/gi, "$1[敏感值已隐藏]\"");
	safe = safe.replace(/\b(password|passwd|token|authorization)=([^\s&]+)/gi, "$1=[敏感值已隐藏]");
	return safe;
}

function renderLog(text) {
	var area = byId("singbox_log");
	area.value = redactLog(text);
	area.scrollTop = area.scrollHeight;
}

function kickLog(delay) {
	if (singboxLogTimer) {
		clearTimeout(singboxLogTimer);
	}
	singboxLogTimer = setTimeout(pollLog, delay || 0);
}

function pollLog() {
	if (singboxLogActive) {
		return;
	}
	singboxLogActive = true;
	$.ajax({
		type: "GET",
		url: "/_temp/singbox_log.txt",
		dataType: "text",
		cache: false,
		timeout: 10000,
		success: function(text) {
			var raw = String(text || "");
			renderLog(raw);
			inspectActionCompletion(raw);
		},
		error: function(xhr) {
			if (xhr && xhr.status === 404 && !byId("singbox_log").value) {
				byId("singbox_log").value = "暂无日志。";
			}
		},
		complete: function() {
			singboxLogActive = false;
			kickLog(singboxState.action ? 500 : 2500);
		}
	});
}

function renderCoreLog(text) {
	var area = byId("singbox_core_log");
	var raw = String(text || "");
	var truncated = false;
	var maxDisplayLength = 262144;
	var safe;
	if (raw.length > maxDisplayLength) {
		raw = raw.substring(raw.length - maxDisplayLength);
		truncated = true;
	}
	safe = redactLog(raw);
	if (truncated) {
		safe = "[仅显示内核日志最后 256 KiB]\n" + safe;
	}
	area.value = safe;
	area.scrollTop = area.scrollHeight;
}

function kickCoreLog(delay) {
	if (singboxCoreLogTimer) {
		clearTimeout(singboxCoreLogTimer);
	}
	singboxCoreLogTimer = setTimeout(pollCoreLog, delay || 0);
}

function pollCoreLog() {
	if (singboxCoreLogActive) {
		return;
	}
	singboxCoreLogActive = true;
	$.ajax({
		type: "GET",
		url: "/_temp/singbox_core.log",
		dataType: "text",
		cache: false,
		timeout: 10000,
		success: function(text) {
			renderCoreLog(String(text || ""));
		},
		error: function(xhr) {
			if (xhr && xhr.status === 404 && !byId("singbox_core_log").value) {
				byId("singbox_core_log").value = "暂无内核日志（核心启动后生成）。";
			}
		},
		complete: function() {
			singboxCoreLogActive = false;
			kickCoreLog(singboxState.action ? 1000 : 4000);
		}
	});
}
</script>
</head>
<body id="app" skin="ASUSWRT" onload="init();">
<div id="TopBanner"></div>
<div id="Loading" class="popup_bg"></div>
<iframe name="hidden_frame" id="hidden_frame" src="" width="0" height="0" frameborder="0"></iframe>
<table class="content" align="center" cellpadding="0" cellspacing="0">
	<tr>
		<td width="17">&nbsp;</td>
		<td valign="top" width="202">
			<div id="mainMenu"></div>
			<div id="subMenu"></div>
		</td>
		<td valign="top">
			<div id="tabMenu" class="submenuBlock"></div>
			<table width="98%" border="0" align="left" cellpadding="0" cellspacing="0">
				<tr><td align="left" valign="top">
					<table width="760px" border="0" cellpadding="5" cellspacing="0" class="FormTitle">
						<tr><td bgcolor="#4D595D" valign="top">
							<div>&nbsp;</div>
							<div class="formfonttitle">sing-box <span style="font-size:12px;">插件版本：<span id="singbox_plugin_version">0.1.1</span></span></div>
							<div style="float:right; width:15px; height:25px; margin-top:-20px;">
								<img onclick="reload_Soft_Center();" align="right" style="cursor:pointer; position:absolute; margin-left:-30px; margin-top:-25px;" title="返回软件中心" src="/images/backprev.png" onmouseover="this.src='/images/backprevclick.png'" onmouseout="this.src='/images/backprev.png'" alt="返回" />
							</div>
							<div style="margin:10px 0 10px 5px;" class="splitLine"></div>
							<div class="SimpleNote singbox-note">
								适配目标：RT-AX86U Pro、Merlin 3006.102.7_2、Koolshare 软件中心 1.9.56。仅处理主 LAN 的 IPv4；IPv6、路由器自身流量和系统 DNS 均保持原路径。<br />
								TCP 使用 REDIRECT；UDP 仅在内核 TPROXY 支持可用且已启用时接管，否则自动保持直连。插件只维护自己的链、规则和策略路由，核心异常时监护脚本会尝试回到直连。<br />
								本插件为非官方社区项目，与 sing-box/SagerNet 上游无隶属或背书关系。
							</div>
							<table width="100%" border="0" align="center" cellpadding="4" cellspacing="0" class="FormTable">
								<tr>
									<th>运行状态</th>
									<td><span id="singbox_runtime" class="singbox-status-off">检测中</span></td>
								</tr>
								<tr>
									<th>网络接管</th>
									<td><span id="singbox_network">检测中</span></td>
								</tr>
								<tr>
									<th>后台状态</th>
									<td><span id="singbox_runtime_detail">检测中</span></td>
								</tr>
								<tr>
									<th>核心版本</th>
									<td><span id="singbox_core_version">检测中</span></td>
								</tr>
								<tr>
									<th>节点数量</th>
									<td><span id="singbox_node_count">0</span></td>
								</tr>
								<tr>
									<th>最近错误</th>
									<td><span id="singbox_last_error" class="singbox-last-error">无</span></td>
								</tr>
								<tr>
									<th>当前操作</th>
									<td><span id="singbox_action_state" class="singbox-action-state singbox-status-off">空闲</span></td>
								</tr>
							</table>

							<div style="margin:16px 0 6px 0;" class="formfontdesc">基础设置</div>
							<table width="100%" border="0" align="center" cellpadding="4" cellspacing="0" class="FormTable">
								<tr>
									<th>启用插件</th>
									<td><input type="checkbox" id="singbox_enable" /> <span class="singbox-inline-note">首次安装默认关闭</span></td>
								</tr>
								<tr>
									<th>代理模式</th>
									<td>
										<select id="singbox_mode" class="input_option singbox-select">
											<option value="china_direct">中国大陆直连，其余代理（推荐）</option>
											<option value="global">全局代理</option>
											<option value="direct">完全直连</option>
										</select>
									</td>
								</tr>
								<tr>
									<th>当前节点</th>
									<td><select id="singbox_selected" class="input_option singbox-select"><option value="auto">自动选择（urltest）</option></select></td>
								</tr>
								<tr>
									<th>UDP 代理</th>
									<td><input type="checkbox" id="singbox_udp_enable" /> <span class="singbox-inline-note">需要 TPROXY；不可用时 UDP 自动直连</span></td>
								</tr>
								<tr>
									<th>核心日志等级</th>
									<td>
										<select id="singbox_log_level" class="input_option">
											<option value="debug">debug</option>
											<option value="info">info</option>
											<option value="warn" selected="selected">warn</option>
											<option value="error">error</option>
										</select>
									</td>
								</tr>
							</table>

							<div style="margin:16px 0 6px 0;" class="formfontdesc">订阅设置</div>
				<div class="SimpleNote singbox-note">首次使用顺序：填写订阅地址 → 点击“立即更新订阅” → 选择节点 → 启用并“保存应用”。为避免在页面中回显敏感地址，已保存的订阅不会重新填入输入框。留空表示保持不变；如需删除，请勾选对应的“删除已保存地址”。订阅只允许 HTTP/HTTPS，后端下载时启用 TLS 校验。</div>
							<table width="100%" border="0" align="center" cellpadding="4" cellspacing="0" class="FormTable">
								<tr>
									<th>订阅地址 1</th>
									<td>
										<input type="password" id="singbox_sub_url_1" class="input_ss_table singbox-secret" value="" autocomplete="new-password" autocorrect="off" autocapitalize="off" spellcheck="false" oninput="secretEdited(1);" />
										<span id="singbox_sub_url_1_state" class="singbox-secret-state">读取中</span><br />
										<label class="singbox-clear-secret"><input type="checkbox" id="singbox_sub_url_1_clear" disabled="disabled" onchange="toggleSecretClear(1);" /> 删除已保存地址 1</label>
									</td>
								</tr>
								<tr>
									<th>订阅地址 2</th>
									<td>
										<input type="password" id="singbox_sub_url_2" class="input_ss_table singbox-secret" value="" autocomplete="new-password" autocorrect="off" autocapitalize="off" spellcheck="false" oninput="secretEdited(2);" />
										<span id="singbox_sub_url_2_state" class="singbox-secret-state">读取中</span><br />
										<label class="singbox-clear-secret"><input type="checkbox" id="singbox_sub_url_2_clear" disabled="disabled" onchange="toggleSecretClear(2);" /> 删除已保存地址 2</label>
									</td>
								</tr>
								<tr>
									<th>自动更新订阅</th>
									<td><input type="checkbox" id="singbox_auto_update" onchange="toggleScheduleRow();" /> <span class="singbox-inline-note">每天一次</span></td>
								</tr>
								<tr id="singbox_schedule_row">
									<th>更新时间</th>
									<td><select id="singbox_update_hour" class="input_option"></select></td>
								</tr>
							</table>

							<div class="singbox-actions">
								<input class="button_gen" id="singbox_apply" type="button" value="保存并应用" disabled="disabled" onclick="runAction('apply');" />
								<input class="button_gen" id="singbox_update" type="button" value="立即更新订阅" disabled="disabled" onclick="runAction('update-subscription');" />
								<input class="button_gen" id="singbox_restart" type="button" value="重启服务" disabled="disabled" onclick="runAction('restart');" />
								<input class="button_gen" id="singbox_stop" type="button" value="停止服务" disabled="disabled" onclick="runAction('stop');" />
								<input class="button_gen" id="singbox_clear_log" type="button" value="清空日志" disabled="disabled" onclick="runAction('clear-log');" />
							</div>
							<div class="singbox-note">“立即更新订阅”只保存订阅地址并更新节点；启用、模式、节点、UDP 和定时设置需点击“保存并应用”。</div>
							<div style="margin:14px 0 6px 0;" class="formfontdesc">管理日志</div>
							<textarea id="singbox_log" class="singbox-log" readonly="readonly" wrap="off" autocomplete="off" autocorrect="off" autocapitalize="off" spellcheck="false"></textarea>
							<div style="margin:14px 0 6px 0;" class="formfontdesc">内核日志</div>
							<textarea id="singbox_core_log" class="singbox-log singbox-core-log" readonly="readonly" wrap="off" autocomplete="off" autocorrect="off" autocapitalize="off" spellcheck="false"></textarea>
						</td></tr>
					</table>
				</td></tr>
			</table>
		</td>
		<td width="10" align="center" valign="top"></td>
	</tr>
</table>
<div id="footer"></div>
</body>
</html>
