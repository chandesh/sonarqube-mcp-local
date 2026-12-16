#!/usr/bin/env python3
"""End-to-end check of the local SonarQube + MCP stack. Prints statuses and counts, never secrets.

--connection stops before the analysis checks, so it also passes on a project never scanned.
"""
import json
import os
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SONAR = "http://127.0.0.1:2500"
MCP = "http://127.0.0.1:2501"
WRITE_TOOLS = {"change_sonar_issue_status", "change_security_hotspot_status"}
SNIPPET = "import hashlib\n\n\ndef digest(data):\n    return hashlib.md5(data).hexdigest()\n"


def fail(message):
    print(f"FAIL: {message}")
    sys.exit(1)


def env_file():
    with open(os.path.join(ROOT, ".env")) as handle:
        return dict(line.rstrip("\n").split("=", 1) for line in handle if "=" in line)


def http(url, token=None, body=None, headers=None):
    data = json.dumps(body).encode() if body is not None else None
    request = urllib.request.Request(url, data=data, headers=headers or {})
    if token:
        request.add_header("Authorization", f"Bearer {token}")
    try:
        with urllib.request.urlopen(request, timeout=180) as response:
            return response.status, response.headers, response.read().decode()
    except urllib.error.HTTPError as error:
        return error.code, error.headers, error.read().decode()
    except OSError as error:
        fail(f"{url.split('?')[0]} unreachable ({error}); is the stack up? run: make start")


def sonar(path, token=None):
    status, _, text = http(SONAR + path, token)
    try:
        return status, json.loads(text)
    except ValueError:
        return status, {}


def rpc(token, method, params=None, request_id=None, session=None):
    """One JSON-RPC call over Streamable HTTP; the reply is plain JSON or the last SSE data line."""
    body = {"jsonrpc": "2.0", "method": method}
    if request_id is not None:
        body["id"] = request_id
    if params is not None:
        body["params"] = params
    headers = {"Content-Type": "application/json", "Accept": "application/json, text/event-stream"}
    if session:
        headers["Mcp-Session-Id"] = session
    status, reply_headers, text = http(MCP + "/mcp", token, body, headers)
    if status >= 400:
        fail(f"MCP {method} -> HTTP {status}")
    if "text/event-stream" in (reply_headers.get("Content-Type") or ""):
        events = [line[5:].strip() for line in text.splitlines() if line.startswith("data:")]
        text = events[-1] if events else ""
    payload = json.loads(text) if text.strip() else {}
    if "error" in payload:
        fail(f"MCP {method}: {payload['error'].get('message')}")
    return payload.get("result", {}), reply_headers.get("Mcp-Session-Id") or session


def tool_text(result):
    return "\n".join(part.get("text", "") for part in result.get("content", []))


def mcp_read_only():
    """Reads the mode from the running container, so a write opt-in is checked as actually deployed."""
    container = subprocess.run(
        ["docker", "compose", "ps", "-q", "mcp"], cwd=ROOT, capture_output=True, text=True
    ).stdout.strip()
    if not container:
        fail("mcp service is not running; run: make start")
    env = subprocess.run(
        ["docker", "inspect", "--format", "{{range .Config.Env}}{{println .}}{{end}}", container],
        capture_output=True,
        text=True,
    ).stdout.splitlines()
    return "SONARQUBE_READ_ONLY=true" in env


def main():
    env = env_file()
    token = env["SONARQUBE_TOKEN"]
    key = os.environ.get("SONAR_PROJECT_KEY") or env["SONAR_PROJECT_KEY"]
    quoted = urllib.parse.quote(key, safe="")

    status, body = sonar("/api/system/status")
    if body.get("status") != "UP":
        fail(f"SonarQube status is {body.get('status', status)}")
    print("SonarQube: UP")

    status, _, text = http(MCP + "/info")
    version = json.loads(text).get("version") if status == 200 else None
    if not version:
        fail(f"MCP /info -> HTTP {status}")
    print(f"MCP: {version}")

    read_only = mcp_read_only()
    _, session = rpc(token, "initialize", {
        "protocolVersion": "2025-06-18",
        "capabilities": {},
        "clientInfo": {"name": "sonar-verify", "version": "1"},
    }, 1)
    rpc(token, "notifications/initialized", session=session)
    listed, _ = rpc(token, "tools/list", {}, 2, session)
    tools = {tool["name"] for tool in listed.get("tools", [])}
    if "search_sonar_issues_in_projects" not in tools:
        fail("MCP does not offer search_sonar_issues_in_projects")
    offered_writes = sorted(WRITE_TOOLS & tools)
    if read_only and offered_writes:
        fail(f"read-only mode but write tools are offered: {', '.join(offered_writes)}")
    if not read_only and not offered_writes:
        fail("writes were opted in but no write tool is offered")
    print(f"tools: {len(tools)} ({'read-only' if read_only else 'writes enabled'})")

    result, _ = rpc(token, "tools/call", {"name": "search_my_sonarqube_projects", "arguments": {}}, 3, session)
    if result.get("isError") or key not in tool_text(result):
        fail(f"MCP (as the agent user) does not list project {key}")

    if "analyze_code_snippet" in tools:
        result, _ = rpc(token, "tools/call", {"name": "analyze_code_snippet", "arguments": {
            "projectKey": key, "fileContent": SNIPPET, "language": "python"}}, 4, session)
        if result.get("isError"):
            fail("analyze_code_snippet failed for the restricted agent user: "
                 + tool_text(result)[:300].replace("\n", " ")
                 + " -- decide: grant the missing permission, or drop 'analysis' from SONARQUBE_TOOLSETS")
        if "python:S4790" not in tool_text(result):
            fail("analyze_code_snippet did not report the weak hash (python:S4790) in the probe snippet")
        print("snippet analysis: ok")
    else:
        print("snippet analysis: not offered")

    if "--connection" in sys.argv[1:]:
        print("verify (connection): OK")
        return

    deadline = time.time() + 120
    while True:
        status, body = sonar(f"/api/ce/component?component={quoted}", token)
        if status != 200:
            fail(f"project {key} is not readable by the agent (HTTP {status})")
        current = (body.get("current") or {}).get("status")
        if not body.get("queue"):
            if current is None:
                fail(f"{key} has never been analysed; run: make demo")
            if current == "SUCCESS":
                break
            if current in ("FAILED", "CANCELED"):
                fail(f"last analysis of {key} is {current}")
        if time.time() > deadline:
            fail(f"analysis of {key} not finished within 120s (last: {current}); run: make demo")
        time.sleep(2)

    _, body = sonar(f"/api/issues/search?components={quoted}&resolved=false&ps=1", token)
    issues = body.get("total", 0)
    _, body = sonar(f"/api/issues/search?components={quoted}&resolved=false"
                    "&impactSoftwareQualities=SECURITY&ps=1", token)
    security = body.get("total", 0)
    _, body = sonar(f"/api/hotspots/search?project={quoted}&ps=1", token)
    hotspots = body.get("paging", {}).get("total", 0)
    print(f"issues: {issues}")
    print(f"security issues: {security}")
    print(f"hotspots: {hotspots}")
    if issues == 0:
        fail("the scan produced no issues")
    if security + hotspots == 0:
        fail("the scan produced no security finding (vulnerability or hotspot)")
    print("verify: OK")


if __name__ == "__main__":
    main()
