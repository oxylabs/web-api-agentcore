"""Check the gateway without a model: list the tools and run one search through it."""

import sys

from gateway import gateway_client, load_state

state = load_state()
with gateway_client(state) as client:
    names = [tool.tool_name for tool in client.list_tools_sync()]
    print(f"{len(names)} tools:", ", ".join(names))
    if "oxylabs___search" not in names:
        sys.exit("The Oxylabs tools are missing. Check the target's status and statusReasons.")

    result = client.call_tool_sync("check-1", "oxylabs___search", {"query": "Oxylabs Web API"})
    text = " ".join(block.get("text", "") for block in result["content"])
    if result["status"] != "success" or '"results"' not in text:
        sys.exit(f"The search did not return results:\n{text[:500]}")
    print("Search through the gateway works:", text[:200], "...")
