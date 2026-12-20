#!/usr/bin/env python3
"""
tools/kyaotik_stdio_bridge.py
==========================
Stdio-to-HTTP Model Context Protocol (MCP) Bridge for Kyaotik Unikernel.
Connects Claude Desktop (which uses stdio transport) to Kyaotik bare-metal WebMCP (:8080/mcp).

Settings (environment variables, or the first command-line argument for the URL):
  KYAOTIK_URL    node MCP endpoint, e.g. http://192.168.1.50:8080/mcp (or http://kyaotik.local:8080/mcp)
  KYAOTIK_TOKEN  agent token, only if you enrolled one (sent as "Authorization: Bearer <token>")
  (KAOS_URL / KAOS_TOKEN are still read when the new names are unset.)
"""

import sys
import json
import os
import urllib.request

TARGET_URL = sys.argv[1] if len(sys.argv) > 1 else os.environ.get("KYAOTIK_URL") or os.environ.get("KAOS_URL", "http://kyaotik.local:8080/mcp")
HEADERS = {"Content-Type": "application/json"}
_token = os.environ.get("KYAOTIK_TOKEN") or os.environ.get("KAOS_TOKEN")
if _token:
    HEADERS["Authorization"] = "Bearer " + _token

def main():
    while True:
        line = sys.stdin.readline()
        if not line:
            break
        line = line.strip()
        if not line:
            continue

        try:
            msg = json.loads(line)
        except Exception:
            continue

        # If it's a notification (no 'id'), no response should be sent back to client
        is_notification = ("id" not in msg)

        try:
            req = urllib.request.Request(
                TARGET_URL,
                data=line.encode("utf-8"),
                headers=HEADERS
            )
            with urllib.request.urlopen(req, timeout=600.0) as resp:  # generation tools can run for minutes
                if not is_notification:
                    data = resp.read().decode("utf-8")
                    try:
                        parsed = json.loads(data)
                        single_line = json.dumps(parsed, separators=(',', ':'))
                        sys.stdout.write(single_line + "\n")
                    except Exception:
                        clean = data.replace('\r', '').replace('\n', ' ')
                        sys.stdout.write(clean + "\n")
                    sys.stdout.flush()
        except Exception as e:
            if not is_notification:
                err_resp = {
                    "jsonrpc": "2.0",
                    "id": msg.get("id"),
                    "error": {
                        "code": -32603,
                        "message": f"KaOS node unreachable or error: {e}"
                    }
                }
                sys.stdout.write(json.dumps(err_resp) + "\n")
                sys.stdout.flush()

if __name__ == "__main__":
    main()
