#!/usr/bin/env python3
"""Adds the sonarqube MCP server to OpenCode's global config, keeping comments and other entries.

The entry holds no secret: it reads the token from the SONARQUBE_TOKEN environment variable.
"""
import json
import os
import shutil
import stat
import sys
import time

NAME = "sonarqube"
ENTRY = {
    "type": "remote",
    "url": "http://127.0.0.1:2501/mcp",
    "headers": {"Authorization": "Bearer {env:SONARQUBE_TOKEN}"},
    "oauth": False,
}


def die(message):
    print(f"ERROR: {message}", file=sys.stderr)
    sys.exit(1)


def scan(text):
    """Returns (text without comments and trailing commas, offset of the '{' that opens mcp.servers)."""
    out, stack = [], []
    last_string = key = servers_at = None
    i, n = 0, len(text)
    while i < n:
        ch = text[i]
        if ch == '"':
            j = i + 1
            while j < n and text[j] != '"':
                j += 2 if text[j] == "\\" else 1
            if j >= n:
                raise ValueError("unterminated string")
            last_string = text[i + 1:j]
            out.append(text[i:j + 1])
            i = j + 1
            continue
        if text.startswith("//", i):
            j = text.find("\n", i)
            i = n if j < 0 else j
            continue
        if text.startswith("/*", i):
            j = text.find("*/", i + 2)
            if j < 0:
                raise ValueError("unterminated comment")
            i = j + 2
            continue
        if ch == ":":
            key = last_string
        elif ch in "{[":
            stack.append(key)
            if ch == "{" and stack == [None, "mcp", "servers"]:
                servers_at = i
            key = None
        elif ch in "}]":
            if not stack:
                raise ValueError("unbalanced brackets")
            stack.pop()
            k = len(out) - 1
            while k >= 0 and out[k].isspace():
                k -= 1
            if k >= 0 and out[k] == ",":  # JSONC allows a trailing comma, JSON does not
                del out[k]
            key = None
        elif ch == ",":
            key = None
        out.append(ch)
        i += 1
    return "".join(out), servers_at


def parse(text):
    return json.loads(scan(text)[0])


def main():
    path = os.path.realpath(
        os.environ.get("OPENCODE_CONFIG") or os.path.expanduser("~/.config/opencode/opencode.json")
    )
    try:
        with open(path) as handle:
            text = handle.read()
        stripped, at = scan(text)
        config = json.loads(stripped)
    except (OSError, ValueError) as error:
        die(f"cannot read {path}: {error}; nothing was changed")

    mcp = config.get("mcp") if isinstance(config, dict) else None
    servers = mcp.get("servers") if isinstance(mcp, dict) else None
    if at is None or not isinstance(servers, dict):
        die(f"mcp.servers not found in {path}; nothing was changed. Add the entry by hand (see README).")
    if NAME in servers:
        differs = "" if servers[NAME] == ENTRY else " (it differs from the expected entry; left unchanged)"
        print(f"already configured: {path}{differs}")
        return

    line_end = text.find("\n", at)
    rest = text[at + 1:line_end].strip() if line_end >= 0 else "inline"
    if rest and not rest.startswith("//"):
        die(f'"servers": {{ is not on a line of its own in {path}; nothing was changed. '
            "Add the entry by hand (see README).")

    newline = "\r\n" if "\r\n" in text else "\n"
    line_start = text.rfind("\n", 0, at) + 1
    line = text[line_start:at]
    indent = line[:len(line) - len(line.lstrip())]
    block = json.dumps({NAME: ENTRY}, indent=2).splitlines()[1:-1]
    if servers:
        block[-1] += ","
    patched = (text[:line_end + 1] + newline.join(indent + part for part in block) + newline
               + text[line_end + 1:])

    servers[NAME] = ENTRY
    try:
        if parse(patched) != config:
            raise ValueError("the patched file would not match the intended configuration")
    except ValueError as error:
        die(f"refusing to write {path}: {error}; nothing was changed")

    backup = f"{path}.bak_sonarqube_{time.strftime('%Y%m%d%H%M%S')}"
    shutil.copy2(path, backup)
    mode = stat.S_IMODE(os.stat(path).st_mode)
    temporary = f"{path}.tmp_sonarqube"
    with os.fdopen(os.open(temporary, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "w") as handle:
        handle.write(patched)
    os.chmod(temporary, mode)
    os.replace(temporary, path)

    print(f"Added the {NAME} MCP server to {path}")
    print(f"Backup: {backup}")
    print("OpenCode reloads the config by itself, but the entry reads the token from SONARQUBE_TOKEN in")
    print("the environment of the OpenCode background service. To put it there:")
    print("  1. run 'make token-env' and paste the printed line into your shell (add it to ~/.zshrc to keep it)")
    print("  2. run 'opencode service restart' from that shell, when no session is mid-task")
    print("Check with 'opencode mcp list': sonarqube should be 'connected' ('needs authentication' means")
    print("the service does not have the token; see README). Repeat both steps after 'make generate-token'.")


if __name__ == "__main__":
    main()
