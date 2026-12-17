#!/usr/bin/python3 -I
# Хук Claude Code → Dynamic Island. Читает событие из stdin, решает, что показать в острове,
# и открывает ссылку dynamicisland://claude/<action>. В журнал пишутся только имена событий.
import json, os, subprocess, sys, time, urllib.parse

try:
    d = json.load(sys.stdin)
except Exception:
    d = {}

ev = d.get("hook_event_name", "")
tool = d.get("tool_name", "") or ""
ti = d.get("tool_input") or {}
action, text = None, None

if ev == "UserPromptSubmit":
    action = "working"
elif ev == "PostToolUse":
    # wrap_up — последний шаг хода; после него «ваш ход» должен остаться.
    action = None if tool.endswith("wrap_up") else "working"
elif ev == "PreToolUse":
    if tool == "AskUserQuestion":
        action, text = "attention", "Has a question"
    elif tool == "ExitPlanMode":
        action, text = "attention", "Plan ready"
    elif tool.endswith("wrap_up") and isinstance(ti, dict) and (ti.get("ask") or ti.get("blocked")):
        action, text = "attention", "Your turn"
    else:
        action = "working"
elif ev == "PermissionRequest":
    action, text = "attention", "Needs permission"
elif ev == "Notification":
    action, text = "attention", "Needs you"
elif ev == "Stop":
    action = "done"
elif ev == "SessionEnd":
    action = "idle"

log = os.path.expanduser("~/Library/Logs/DynamicIsland/claude-hooks.log")
try:
    os.makedirs(os.path.dirname(log), exist_ok=True)
    if os.path.exists(log) and os.path.getsize(log) > 200_000:
        os.remove(log)
    with open(log, "a") as f:
        f.write(f"{time.strftime('%Y-%m-%d %H:%M:%S')} [{(d.get('session_id') or '-')[:8]}] {ev} {tool} -> {action} {text or ''}\n")
except Exception:
    pass

if action:
    sid = (d.get("session_id") or "default")[:16]
    url = f"dynamicisland://claude/{action}?s=" + urllib.parse.quote(sid)
    if text:
        url += "&text=" + urllib.parse.quote(text)
    subprocess.run(["/usr/bin/open", "-g", url], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
