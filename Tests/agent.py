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
    # Simulate the app lifecycle in this build only. Retain the real lsof checks.
    policy=source/"LarkCache.swift"
    swift=policy.read_text()
    a=swift.index('        if usage.bundles.contains')
    b=swift.index('        if usage.contains(root)',a)
    policy.write_text(swift[:a]+'''        if metadata(home+"/running") != nil {return running}
        if metadata(home+"/restart") != nil && children(root).contains(where:{$0.hasPrefix(".diskmate-")}) {return running}
'''+swift[b:])
    change("LargeItems.swift","readonly ? 0:5,minimumBytes,token,pointer","readonly ? 0:5,1,token,pointer")
    fixtures=Path(__file__).with_name("Trends.swift").read_text()+Path(__file__).with_name("ManualGit.swift").read_text()
    change("WorktreeGit.swift","        let options=[",'''        if path==home+"/manual-fixture" || path==home+"/main-fixture/.git" {
            return try fakeGit(path,arguments,mutation)
        }
        let options=[''')
    with (source/"LargeItems.swift").open("a") as f:
        f.write("\n"+fixtures)
    change("main.swift","// Route headless","try runTrendFixtures()\n// Route headless")
    change("main.swift","try runTrendFixtures()", 'if CommandLine.arguments.contains("--test-trends") {try runTrendFixtures();try checkManualGit();exit(0)}')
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
        # Deliberately stale parent sizes. No payloads or arbitrary paths are accepted by MCP.
        case=home/"Documents/Codex/2026-01-01/mock"
        for kind,n in [("work",8192),("outputs",65536)]:
            (case/kind).mkdir(parents=True)
            (case/kind/"artifact.bin").write_bytes(os.urandom(n))
        (case/"secret-link").symlink_to(home/"manual")
        (home/"support").mkdir(exist_ok=True)
        sizes={str(case.parent):2400000000,str(case):2400000000,str(case/"outputs"):1100000000}
        (home/"support/Large.json").write_text(json.dumps(sizes))
        import sqlite3
        (home/".codex").mkdir()
        with sqlite3.connect(home/".codex/state_5.sqlite") as db:
            db.execute("CREATE TABLE threads(cwd TEXT,created_at INT, updated_at INT, recency_at INT, archived_at INT, title TEXT, name TEXT, is_pinned INT, id TEXT, agent_nickname TEXT, archived INT, rollout_path TEXT)")
            db.execute("INSERT INTO threads VALUES (?,1,2,3,NULL,'PRIVATE TITLE',NULL,1,'sample-id',NULL,0,'')",(str(case),))
        items=tool("large",{})["items"]
        folder=next(x["id"] for x in items if x["path"].endswith("/mock"))
        day=next(x["id"] for x in items if x["path"].endswith("/2026-01-01"))
        assert tool("large",{"id":day,"snapshot":True})["total"]==1
        with (case/"work/artifact.bin").open("rb"):
            result=tool("large",{"id":folder})
            assert "PRIVATE TITLE" not in json.dumps(result)
            assert result["item"]["partial"] and result["skipped"]==1 and result["item"]["inUse"],result
            assert result["item"]["relatedSessionCount"]==1
            assert [x["name"] for x in result["items"]]==["outputs","work"]
            assert all(not x["eligible"] for x in result["items"])
            assert result["items"][1]["inUse"] and not result["items"][0]["inUse"]
            assert result["items"][0]["deltaBytes"]<0
            nested=result["items"][1]["id"]
        work=cli("large","--id",nested,"--titles")
        assert work["item"]["sessionTitles"]==["PRIVATE TITLE"]
        assert work["item"]["pinnedCount"]==1
        assert work["sessions"][0]["id"]=="sample-id" and work["sessions"][0]["title"]=="PRIVATE TITLE"
        assert work["item"]["sessionRisk"]=="高风险 · 保留"
        assert work["item"]["role"]=="Codex 工作文件"
        assert work["total"]==1 and work["items"][0]["name"]=="artifact.bin"
        assert tool("large",{"id":work["items"][0]["id"]})["total"]==0
        tool("large",{"id":folder+"/../manual"},True)
        tool("large",{"id":folder+"-0000000000000000"},True)
        tool("plan",{"ids":[folder]},True)
        old=home/"old"
        old.mkdir()
        f=old/"payload"
        f.write_bytes(os.urandom(8192))
        past=time.time()-35*86400
        os.utime(f,(past,past))
        os.utime(old,(past,past))
        sizes.update({str(old):8192,str(f):8192})
        (home/"support/Large.json").write_text(json.dumps(sizes))
        aged=tool("large",{"days":30})
        assert aged["total"]==2 and all(x["idleDays"]==35 for x in aged["items"]),aged
        parent=next(i["id"] for i in aged["items"] if i["directory"])
        assert cli("large","--id",parent,"--days","30")["total"]==1
        os.utime(f,None)
        assert tool("large",{"days":30})["total"]==0
        assert cli("large","--id",parent,"--days","30")["total"]==0
        print("OK direct children, ranking, live size, scoped activity, omitted links, private titles and ID isolation")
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
        # Only Chromium cache leaves in matching account profiles may be processed.
        profile=home/"Library/Caches/LarkShell/iron/users"/account/"profile_main"
        http=profile/"Cache/Cache_Data"
        code=profile/"Code Cache/js"
        def populate(folder):
            (folder/"index-dir").mkdir(parents=True)
            for file in ["index","index-dir/the-real-index","0000000000000001_0"]:
                (folder/file).write_bytes(os.urandom(16384))
        populate(http)
        populate(code)
        other=profile/"Code Cache/other"
        populate(other)
        contents={home/"Library"/item:(home/"Library"/item).read_bytes() for item in files}
        for name in ["Cookies","Local Storage/leveldb/CURRENT","Service Worker/ScriptCache/index",
                     "Service Worker/CacheStorage/index.txt","IndexedDB/records.db"]:
            f=home/"Library/Application Support/LarkShell/iron/users"/account/"profile_main"/name
            f.parent.mkdir(exist_ok=True,parents=True)
            f.write_bytes(os.urandom(128))
            contents[f]=f.read_bytes()
        def assert_protected():
            assert all(f.read_bytes()==v for f,v in contents.items())
            assert (other/"index").is_file()
            assert not list((home/"Library/Caches/LarkShell").glob(".diskmate-*"))
        (home/"running").touch()
        assert not any(row["eligible"] for row in tool("lark",{})["candidates"])
        cli("plan","--ids","lark-http",ok=False)
        (home/"running").unlink()
        default=cli("plan","--target","2GB")
        assert not any(x["id"].startswith("lark-") for x in default["items"])
        cli("plan","--ids","lark-web",ok=False)
        options=tool("lark",{})["candidates"]
        assert {x["id"] for x in options if x["eligible"]}=={"lark-code","lark-http"},options
        assert account not in json.dumps(options)
        (http/"attachments").mkdir()
        cli("plan","--ids","lark-http",ok=False)
        (http/"attachments").rmdir()
        link=http/"0000000000000002_0"
        link.symlink_to(next(iter(contents)))
        cli("plan","--ids","lark-http",ok=False)
        link.unlink()
        os.link(next(iter(contents)),link)
        cli("plan","--ids","lark-http",ok=False)
        link.unlink()
        with (code/"index").open("rb"):
            cli("plan","--ids","lark-code",ok=False)
        print("OK running client, protected accounts, hard links, unknown folders and occupied caches")
        key=tool("plan",{"ids":["lark-http"]})["plan"]
        (http/"0000000000000001_0").write_bytes(os.urandom(16384))
        cli("execute","--plan",key,"--confirm",ok=False)
        assert (http/"index").exists()
        assert_protected()
        key=cli("plan","--ids","lark-code")["plan"]
        (home/"restart").touch()
        result=cli("execute","--plan",key,"--confirm",ok=False)
        assert result["results"][0]["ok"] is False and (code/"index").is_file(),result
        (home/"restart").unlink()
        assert_protected()
        key=tool("plan",{"ids":["lark-http"]})["plan"]
        report=tool("execute",{"plan":key,"confirm":True})
        assert report["nominalBytes"]==49152 and not http.exists() and code.exists()
        assert_protected()
        key=cli("plan","--ids","lark-code")["plan"]
        cli("execute","--plan",key,"--confirm")
        assert not code.exists()
        assert_protected()
        print("OK changed cache rejection, staged rollback, explicit scoped cleanup and unchanged chats/files")
        # Archived scratch with a blocked goal is a manual candidate, never its conversation.
        import uuid
        uid=str(uuid.uuid4())
        log=home/".codex/archived_sessions"/("rollout-2026-01-01T00-00-00-"+uid+".jsonl")
        log.parent.mkdir()
        log.write_bytes(b"fixture")
        for path in [log,case/"work/artifact.bin",case/"work"]:
            os.utime(path,(past,past))
        with sqlite3.connect(home/".codex/state_5.sqlite") as db:
            db.execute("ALTER TABLE threads ADD COLUMN daybreak_enabled INT DEFAULT 0")
            db.execute("ALTER TABLE threads ADD COLUMN attached_thread_parent_id TEXT")
            db.execute("CREATE TABLE thread_spawn_edges(parent_thread_id TEXT,child_thread_id TEXT)")
            db.execute("UPDATE threads SET archived=1,is_pinned=0,id=?,rollout_path=?",(uid,str(log)))
        with sqlite3.connect(home/".codex/goals_1.sqlite") as db:
            db.execute("CREATE TABLE thread_goals(thread_id TEXT,status TEXT,updated_at_ms INT)")
            db.execute("INSERT INTO thread_goals VALUES (?,'blocked',?)",(uid,int(past*1000)))
        inventory=tool("sessions",{})["items"]
        candidate=next(row for row in inventory if row["kind"]=="工作文件")
        assert candidate["eligible"] and "warning" in candidate,inventory
        assert all(not x["eligible"] for x in inventory if x["kind"]=="会话记录")
        cid=candidate["id"]
        tool("plan",{"ids":[cid],"target":1},True)
        key=tool("plan",{"ids":[cid]})["plan"]
        # An embedded repository affects manual review, never agent eligibility.
        repo=case/"work"/"example"
        repo.mkdir()
        def git(*args):
            subprocess.run(["/usr/bin/git","-c","user.name=Example","-c","user.email=test@example.invalid",
                            "-c","core.hooksPath=/dev/null","-c","commit.gpgsign=false","-C",repo,*args],
                           check=True,capture_output=True,env={**os.environ,"GIT_CONFIG_GLOBAL":"/dev/null"})
        git("init","-b","main")
        (repo/"file").write_text("sample")
        git("add","file")
        git("commit","-m","test")
        git("update-ref","refs/remotes/origin/main","HEAD")
        git("symbolic-ref","refs/remotes/origin/HEAD","refs/remotes/origin/main")
        def archived_repo():
            for path in (case/"work").rglob("*"):
                os.utime(path,(past,past))
            os.utime(case/"work",(past,past))
            info=tool("sessions",{"id":cid})["items"][0]
            assert info["manualReviewOnly"] and not info["eligible"] and not info.get("lock"),info
            return info
        assert not archived_repo()["repositoryRisk"]
        (repo/"file").write_text("new work")
        assert archived_repo()["repositoryRisk"]
        git("commit","-am","extra")
        assert archived_repo()["repositoryRisk"]
        tool("plan",{"ids":[cid]},True)
        files=tool("sessions",{"id":cid,"files":True})
        assert all(not row["relative"].startswith("example/") for row in files["items"])
        assert (repo/"file").read_text()=="new work"
        print("OK merged, dirty and unmerged embedded repositories, manual-only review and file scope")
        with sqlite3.connect(home/".codex/goals_1.sqlite") as db:
            db.execute("UPDATE thread_goals SET status='active'")
        tool("execute",{"plan":key,"confirm":True},True)
        assert log.exists() and (case/"work").exists() and (case/"outputs").exists()
        print("OK blocked goal, archived scratch only, reject resumed goals and target-based cleanup")
        server.stdin.close()
        assert server.wait(timeout=5)==0
        print("OK occupancy recheck, stale plan rejection, isolated cleanup, history and replay")
