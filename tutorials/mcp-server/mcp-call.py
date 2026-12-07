#!/usr/bin/env python3
"""Call the OpenShift MCP server without an AI client.

  python3 mcp-call.py list                      print the tool names
  python3 mcp-call.py call TOOL 'JSON ARGS'     call one tool and print the reply
  python3 mcp-call.py list --no-token           send no bearer token

Reads MCP_URL, MCP_TOKEN and MCP_WORK from the environment. The token is never printed.
"""
import json
import os
import ssl
import sys
import urllib.error
import urllib.request

url = os.environ["MCP_URL"]
token = os.environ.get("MCP_TOKEN", "")
ctx = ssl.create_default_context(cafile=os.path.join(os.environ["MCP_WORK"], "ingress-ca.crt"))


def post(body, session=None, auth=True):
    headers = {"Content-Type": "application/json", "Accept": "application/json, text/event-stream"}
    if auth and token:
        headers["Authorization"] = "Bearer " + token
    if session:
        headers["Mcp-Session-Id"] = session
    req = urllib.request.Request(url, json.dumps(body).encode(), headers)
    try:
        resp = urllib.request.urlopen(req, context=ctx, timeout=60)
    except urllib.error.HTTPError as err:
        print("HTTP %d %s" % (err.code, err.reason))
        sys.exit(1)
    text = resp.read().decode()
    session = resp.headers.get("Mcp-Session-Id") or session
    message = None
    for line in text.splitlines():
        if line.startswith("data:"):
            message = json.loads(line[5:])
    if message is None and text.strip():
        message = json.loads(text)
    return session, message


args = [a for a in sys.argv[1:] if a != "--no-token"]
auth = "--no-token" not in sys.argv
session, _ = post({"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {
    "protocolVersion": "2025-03-26", "capabilities": {}, "clientInfo": {"name": "mcp-call", "version": "1"}}}, auth=auth)
post({"jsonrpc": "2.0", "method": "notifications/initialized"}, session, auth)

if args[0] == "list":
    _, reply = post({"jsonrpc": "2.0", "id": 2, "method": "tools/list"}, session, auth)
    tools = reply["result"]["tools"]
    for tool in sorted(tools, key=lambda t: t["name"]):
        hints = tool.get("annotations", {})
        print("%-32s readOnly=%s destructive=%s" % (tool["name"], hints.get("readOnlyHint"), hints.get("destructiveHint")))
    print("%d tools" % len(tools))
else:
    _, reply = post({"jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": {
        "name": args[1], "arguments": json.loads(args[2]) if len(args) > 2 else {}}}, session, auth)
    if "error" in reply:
        print("error:", reply["error"].get("message"))
    else:
        result = reply["result"]
        print("isError=%s" % result.get("isError", False))
        for item in result.get("content", []):
            print(item.get("text", "")[:600])
