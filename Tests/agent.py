"""Build a separate copy with only disposable fixtures in the catalog. macOS arm64."""
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time

def change(name, old, new):
    p = source / name
    text = p.read_text()
    assert text.count(old) == 1
    p.write_text(text.replace(old, new))

def cli(*args, ok=True):
    p = subprocess.run([binary, *args], capture_output=True, text=True, timeout=90)
    assert (p.returncode == 0 if ok else p.returncode == 1), (p.stdout, p.stderr)
    return json.loads(p.stdout)

def rpc(method, params, n=None):
    message = dict(jsonrpc="2.0", method=method, params=params)
    if n is not None:
        message["id"] = n
    server.stdin.write(json.dumps(message)+"\n")
    server.stdin.flush()
    if n is not None:
        reply = json.loads(server.stdout.readline())
        assert reply["id"] == n, reply
        return reply["result"]

def tool(name, args, error=False):
    r = rpc("tools/call", dict(name="diskmate_"+name, arguments=args), 3)
    assert r["isError"] == error, r
    if not error:
        assert json.loads(r["content"][0]["text"]) == r["structuredContent"]
        return r["structuredContent"]

with tempfile.TemporaryDirectory(prefix=".diskmate-test-",dir=Path.home()) as tmp:
    base=Path(tmp).resolve()
    source=base/"Source"
    shutil.copytree(Path(__file__).resolve().parents[1]/"Source",source)
    home=base/"fake-home"
    home.mkdir()
    change("Catalog.swift", "let home = fm.homeDirectoryForCurrentUser.path", 'let home = '+json.dumps(str(home)))
    change("Agent.swift",'fm.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("YuLiang")','URL(fileURLWithPath:home+"/support")')
    change("Catalog.swift","func catalog() -> [Target] {",'''func catalog() -> [Target] {
        ["good","project","link","busy","manual"].map {
            Target(name:$0,hint:"fixture",path:home+"/"+$0,action:$0=="manual" ? .view:.cache,icon:"",owner:"",slow:false)
        }
    }
    func unusedCatalog() -> [Target] {''')
    fixtures=Path(__file__).with_name("Trends.swift").read_text()
    with (source/"LargeItems.swift").open("a") as f:
        f.write("\n"+fixtures)
    change("main.swift","// Route headless","try runTrendFixtures()\n// Route headless")
    change("main.swift","try runTrendFixtures()", 'if CommandLine.arguments.contains("--test-trends") {try runTrendFixtures();exit(0)}')
    change("build.sh","-O -whole-module-optimization","-Onone")
    subprocess.run(["zsh",source/"build.sh"],check=True)
    binary=base/"DiskMate.app/Contents/Resources/diskmate"
    subprocess.run([binary,"--test-trends"], check=True)
    for name in ("good","project","busy","manual"):
        (home/name).mkdir()
        (home/name/"sample").write_bytes(os.urandom(81920))
    (home/"project"/".git").mkdir()
    (home/"link").symlink_to(home/"manual")
    with (home/"busy"/"sample").open("rb") as held:
        server=subprocess.Popen([binary,"mcp"],stdin=subprocess.PIPE,stdout=subprocess.PIPE,text=True)
        info=rpc("initialize",dict(protocolVersion="2025-06-18",capabilities={},clientInfo={"name":"test","version":"1"}),0)
        assert info["protocolVersion"]=="2025-06-18"
        rpc("notifications/initialized",{})
        assert len(rpc("tools/list",{},1)["tools"])==11
        tool("trends", {"hours":2},True)
        assert tool("trends",{"hours":168})["sampleCount"]==0
        account="1"*32
        files=["Application Support/LarkShell/iron/users/user/profile_main/Service Worker/CacheStorage/file",
               "Caches/LarkShell/cache","Application Support/LarkShell/sdk_storage/"+account+"/messages.db",
               "Application Support/LarkShell/sdk_storage/"+account+"/resources/images/pic",
               "Application Support/LarkShell/unknown/user-record"]
        for item in files:
            file=home/"Library"/item
            file.parent.mkdir(parents=True,exist_ok=True)
            file.write_bytes(os.urandom(32768))
        breakdown=tool("lark",{})
        assert not breakdown["partial"] and len(breakdown["items"])==5,breakdown
        assert all(not x["eligible"] and x["bytes"]==32768 for x in breakdown["items"]),breakdown
        assert account not in json.dumps(breakdown)
        print("OK Feishu classification, read-only and account privacy")
        scan=tool("scan",{})
        rows={x["name"]:x for x in scan["items"]}
        assert set(rows)=={"good","link","project","manual","busy"},rows
        assert [k for k,v in rows.items() if v["eligible"]]==["good"],rows
        print("OK scan, busy file, symlink, repository marker and view-only target")
        cli("plan","--target","0",ok=False)
        cli("plan","--ids","../anything",ok=False)
        cli("plan","--ids",rows["manual"]["id"],ok=False)
        tool("plan",{"ids":[rows["good"]["id"],rows["busy"]["id"]]},True)
        assert "plan" not in cli("plan","--minimum-free","1")
        assert "plan" not in tool("plan",{"minimumFree":1})
        plan=cli("plan","--target","1GB")["plan"]
        root=home/"support/Agent"
        f=root/(plan+".plan")
        assert f.exists()
        cli("execute","--plan",plan,ok=False)
        tool("execute",{"plan":plan,"confirm":1},True)
        tool("execute",{"plan":plan,"confirm":True,"path":str(home)},True)
        rpc("tools/call",dict(name="diskmate_execute",arguments={"plan":plan,"confirm":True}))
        rpc("ping",{},6)
        assert f.exists()
        raw=json.loads(f.read_text())
        raw["created"]-=601
        data=json.dumps(raw).encode()
        expired=hashlib.sha256(data).hexdigest()
        (root/(expired+".plan")).write_bytes(data)
        cli("execute","--plan",expired,"--confirm",ok=False)
        f.write_bytes(b"{}")
        cli("execute","--plan",plan,"--confirm",ok=False)
        print("OK target met, invalid arguments, notifications, confirmation, expiry and tampering")
        plan=tool("plan",{"ids":[rows["good"]["id"]]})["plan"]
        with (home/"good"/"sample").open("rb"):
            cli("execute","--plan",plan,"--confirm",ok=False)
        (home/"good"/"new").write_bytes(os.urandom(40960))
        tool("execute",{"plan":plan,"confirm":True},True)
        assert (home/"good"/"sample").is_file()
        plan=cli("plan","--ids",rows["good"]["id"])["plan"]
        result=tool("execute",{"plan":plan,"confirm":True})
        assert result["ok"] and result["nominalBytes"]>0 and not (home/"good").exists()
        assert result["afterFreeBytes"]-result["beforeFreeBytes"]==result["actualDeltaBytes"]
        assert cli("history")["executions"][0]==result
        cli("execute","--plan",plan,"--confirm",ok=False)
        for name in ("project","busy","manual","link"):
            assert (home/name/"sample").exists()
        server.stdin.close()
        assert server.wait(timeout=5)==0
        print("OK occupancy recheck, stale plan rejection, isolated cleanup, history and replay")
