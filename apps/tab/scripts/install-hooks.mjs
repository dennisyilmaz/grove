#!/usr/bin/env node
import { copyFileSync, existsSync, readFileSync, writeFileSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";

const binary = process.argv[2];
const remove = process.argv.includes("--remove");
if (!binary) {
  console.error("usage: install-hooks.mjs <path to Grove binary> [--remove]");
  process.exit(1);
}
const path = join(homedir(), ".claude", "settings.json");
const settings = existsSync(path) ? JSON.parse(readFileSync(path, "utf8")) : {};
if (existsSync(path)) copyFileSync(path, `${path}.grove-tab-backup`);
settings.hooks ??= {};
const mine = (entry) =>
  (entry?.hooks ?? []).some(
    (h) => typeof h?.command === "string" && h.command.includes("Grove' --hook "),
  );
for (const event of ["PermissionRequest", "Stop", "UserPromptSubmit"]) {
  const kept = (settings.hooks[event] ?? []).filter((entry) => !mine(entry));
  if (!remove) {
    const hook = { type: "command", command: `'${binary}' --hook ${event}` };
    if (event === "PermissionRequest") hook.timeout = 3600;
    kept.push({ hooks: [hook] });
  }
  if (kept.length > 0) settings.hooks[event] = kept;
  else delete settings.hooks[event];
}
writeFileSync(path, `${JSON.stringify(settings, null, 2)}\n`);
console.log(remove ? "Grove hooks removed" : `Grove hooks point at ${binary}`);
