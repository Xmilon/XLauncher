"""Tests tools/agent without an iPhone: a stand-in for phone-control answers, signed with a key made here."""
import base64, hashlib, importlib.machinery, importlib.util, json, os, stat, subprocess, sys, tempfile, threading, time

loader = importlib.machinery.SourceFileLoader("agent", os.path.join(os.path.dirname(__file__), "../tools/agent"))
sys.dont_write_bytecode = True
agent = importlib.util.module_from_spec(importlib.util.spec_from_loader("agent", loader))
loader.exec_module(agent)

STAND_IN = '''#!/usr/bin/env python3
import base64, hashlib, json, os, subprocess, sys, time
action, given = sys.argv[3], sys.argv[4]
if action == "cancel":
    open(os.environ["WORK"] + "/cancelled", "w").write(given)
    sys.exit()
sent = open(given + "/request.json", "rb").read()
request = json.loads(sent)
print("delivered", flush=True)
if request["title"] == "wait": time.sleep(15)
behavior = "answered" if request["kind"] == "questions" else "allow"
key = "answers" if behavior == "answered" or request["title"] == "wrong key" else "approvals"
said = json.dumps({"id": request["id"], "nonce": request["nonce"], "request": hashlib.sha256(sent).hexdigest(), "behavior": behavior, "answers": {"Which?": "A, B"}}).encode()
signature = subprocess.run(["openssl", "dgst", "-sha256", "-sign", os.environ["WORK"] + "/" + key], input=said, capture_output=True).stdout
print(json.dumps({"payload": base64.b64encode(said).decode(), "signature": base64.b64encode(signature).decode()}), flush=True)
'''

with tempfile.TemporaryDirectory() as work:
    device = {"name": "Test"}
    for name in ("answers", "approvals"):
        subprocess.run(["openssl", "ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", f"{work}/{name}"], check=True)
        device[name] = subprocess.run(["openssl", "ec", "-in", f"{work}/{name}", "-pubout"], capture_output=True, text=True, check=True).stdout

    def answer(request, sent, key, **changes):
        said = json.dumps({"id": request["id"], "nonce": request["nonce"], "request": hashlib.sha256(sent).hexdigest(), "behavior": "allow", "answers": {}, **changes}).encode()
        signature = subprocess.run(["openssl", "dgst", "-sha256", "-sign", f"{work}/{key}"], input=said, capture_output=True, check=True).stdout
        return json.dumps({"payload": base64.b64encode(said).decode(), "signature": base64.b64encode(signature).decode()})

    request = {"id": "a", "nonce": "n", "kind": "permission", "expires": time.time() + 60}
    sent = b"the request"
    good = answer(request, sent, "approvals")
    assert agent.checked(good, request, sent, device)["behavior"] == "allow"
    assert agent.checked(answer(request, sent, "answers", behavior="deny"), request, sent, device)["behavior"] == "deny"
    # Nothing else may count as a yes.
    assert not agent.checked(answer(request, sent, "answers"), request, sent, device), "a permission without Face ID"
    assert not agent.checked(good, request, b"another request", device), "another request"
    assert not agent.checked(good, {**request, "nonce": "m"}, sent, device), "used again"
    assert not agent.checked(good, request, sent, device, now=request["expires"] + 1), "too late"
    assert not agent.checked(good, {**request, "kind": "questions"}, sent, device), "an answer of another kind"
    changed = json.loads(good); changed["payload"] = base64.b64encode(base64.b64decode(changed["payload"]).replace(b'"answers": {}', b'"answers": {"x": "y"}')).decode()
    for bad in (json.dumps(changed), "", "{}", "[]", '{"payload": "!", "signature": ""}'):
        assert not agent.checked(bad, request, sent, device), bad

    event = {"session_id": "s", "hook_event_name": "PermissionRequest", "tool_name": "Bash", "tool_input": {"command": "ls"}, "cwd": "/x/project"}
    asked = {"tool_name": "AskUserQuestion", "tool_input": {"questions": []}}
    assert agent.call_of(asked) == agent.call_of({**asked, "tool_input": {"questions": [], "answers": {"Q": "A"}}}) != agent.call_of(event)
    assert agent.request_for(event)["detail"] == "ls" and agent.request_for(event)["place"] == "project"
    assert agent.decision(event, None) is None and agent.decision(event, {"error": "x"}) is None
    assert agent.decision(asked, {"behavior": "answered", "answers": {"Q": "A"}})["hookSpecificOutput"]["decision"]["updatedInput"] == {"questions": [], "answers": {"Q": "A"}}

    # The whole way, through the service.
    with open(f"{work}/control", "w") as file: file.write(STAND_IN)
    os.chmod(f"{work}/control", 0o700)
    home = f"{work}/home/.local/share/xlauncher-tools"
    os.makedirs(home)
    with open(f"{home}/agent.json", "w") as file: json.dump(device, file)
    environment = {**os.environ, "HOME": f"{work}/home", "XDG_RUNTIME_DIR": work, "XL_CONTROL": f"{work}/control", "WORK": work}
    service = subprocess.Popen([sys.executable, loader.path, "serve"], env=environment, stdout=subprocess.PIPE, text=True)
    try:
        assert service.stdout.readline() == "Ready.\n"
        agent.SOCKET = f"{work}/xlauncher-agent.sock"
        assert stat.S_IMODE(os.stat(agent.SOCKET).st_mode) & 0o077 == 0, "others can reach the socket"
        ask = lambda title, kind="permission", **more: agent.send({"kind": kind, "agent": "Test", "title": title, **more})
        assert ask("yes")["behavior"] == "allow"
        assert ask("which", "questions")["answers"] == {"Which?": "A, B"}
        assert "error" in ask("wrong key")
        assert ask("note", "notice")["behavior"] == "delivered"
        # Answered in the terminal: only that call is taken back, and a subagent's stays when the main turn ends.
        def in_background(*about):
            said = []
            thread = threading.Thread(target=lambda: said.append(ask("wait", about=about)), daemon=True)
            thread.start(); time.sleep(0.5)
            return thread, said
        first, main, sub = in_background("s", "1", True), in_background("s", "2", True), in_background("s", "3", False)
        other = in_background("t", "1", True)
        def over(call): agent.send({"done": ["s", call]}); time.sleep(1); return [not t.is_alive() for t, _ in (first, main, sub, other)]
        assert over("1") == [True, False, False, False] and first[1] == [None]
        assert over(None) == [True, True, False, False] and main[1] == [None]
        assert over("3") == [True, True, True, False]
        threading.Timer(0.5, over, ["4"]).start()
        assert ask("yes", delay=30, about=["s", "4", True]) is None, "answered before the iPhone rang"
        for _ in range(50):
            if os.path.exists(f"{work}/cancelled"): break
            time.sleep(0.1)
        else: raise AssertionError("not taken back from the iPhone")
        lines = [{"id": 1, "method": "tools/list"}, {"id": 2, "method": "tools/call", "params": {"name": "ask", "arguments": {"questions": [{"question": "Which?"}]}}}, {"id": 3, "method": "tools/call", "params": {"name": "ask"}}]
        said = subprocess.run([sys.executable, loader.path, "mcp"], input="\n".join(map(json.dumps, lines)), capture_output=True, text=True, env=environment, timeout=20).stdout.splitlines()
        assert json.loads(said[1])["result"]["content"][0]["text"] == '{"Which?": "A, B"}', said[1]
        assert json.loads(said[2])["result"]["isError"]
    finally:
        service.terminate(); service.wait()
print("agent: ok")
