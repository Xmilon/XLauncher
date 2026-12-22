# The MCP server for Claude, without an iPhone: what it lets through, and its answers.
import importlib.machinery, importlib.util, os, sys
sys.dont_write_bytecode = True
path = os.path.join(os.path.dirname(os.path.realpath(__file__)), "../tools/phone-mcp")
loader = importlib.machinery.SourceFileLoader("phone_mcp", path)
mcp = importlib.util.module_from_spec(importlib.util.spec_from_loader("phone_mcp", loader))
loader.exec_module(mcp)

assert mcp.problem(["tap 0.5 0.5", "type hello world"]) is None
for bad in (None, [], [""], "home", ["shot /etc/x"], ["install a.ipa"], ["serve"], ["home\nshot /etc/x"], [3]):
    assert mcp.problem(bad), bad
ran = []
mcp.phone = lambda *commands: (ran.append(commands), (False, "not on the screen"))[1]
result = mcp.answer({"method": "tools/call", "params": {"name": "act", "arguments": {"commands": ["tap Send"]}}})
assert result["isError"] and result["content"][0]["text"] == "not on the screen"
assert ran[0][0] == "tap Send" and len(ran) == 2 # the second run shows where it stopped
assert mcp.answer({"method": "tools/call", "params": {"name": "act", "arguments": {"commands": ["shot x"]}}})["isError"] and len(ran) == 2
assert mcp.answer({"method": "nothing"}) is None
print("phone-mcp: ok")
