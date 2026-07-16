"use strict";

const fs = require("fs");
const path = require("path");

const pagePath = path.join(__dirname, "..", "plugin", "singbox", "webs", "Module_singbox.asp");
const page = fs.readFileSync(pagePath, "utf8");
const blocks = [];
const scriptPattern = /<script\b([^>]*)>([\s\S]*?)<\/script>/gi;
let match;

while ((match = scriptPattern.exec(page)) !== null) {
  if (!/\bsrc\s*=/.test(match[1])) {
    blocks.push(match[2]);
  }
}

if (!blocks.length) {
  throw new Error("no inline JavaScript found");
}
new Function(blocks.join("\n"));

const required = [
  '<body id="app" skin="ASUSWRT" onload="init();">',
  'url: "/_api/singbox_"',
  'url: "/_api/"',
  '"method": "singbox_config.sh"',
  '"method": "singbox_status.sh"',
  '/_temp/singbox_nodes.json',
  '/_temp/singbox_log.txt',
  'type="password" id="singbox_sub_url_1"',
  'type="password" id="singbox_sub_url_2"',
  "fields.sbx_sub_url_1",
  "fields.sbx_sub_url_2",
  "dbus.singbox_sub_url_1_set",
  "dbus.singbox_sub_url_2_set",
  'if (action !== "update-subscription")',
  'health === "direct-bypass"',
  '直连旁路（核心和规则未运行）',
  'health === "fail-open"',
  '核心异常，已故障直通（当前直连）',
  '本插件为非官方社区项目，与 sing-box/SagerNet 上游无隶属或背书关系',
  'XU6J03M6',
];
for (const token of required) {
  if (!page.includes(token)) {
    throw new Error(`missing WebUI contract token: ${token}`);
  }
}

if (/type="text"[^>]+id="singbox_sub_url_/.test(page)) {
  throw new Error("subscription URL input must not be plain text");
}
if (/normalValue\(dbus\.singbox_sub_url_[12]\)/.test(page)) {
  throw new Error("the public singbox API must not return actual subscription URLs");
}
console.log(`OK: WebUI JavaScript compiled (${blocks.length} inline block)`);
