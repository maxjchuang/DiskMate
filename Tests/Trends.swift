// Compiled only into the isolated test copy by agent.py.
func runTrendFixtures() throws {
    let t=Date(timeIntervalSince1970:1_800_000_000)
    let now=t.addingTimeInterval(300)
    let base=Pulse(date:t,free:50*GB,vm:2*GB,swap:GB)
    let last=Pulse(date:now,free:44*GB,vm:6*GB,swap:5*GB)
    var state=SpaceJournal(pulses:[base,last])
    state.frames=[
        SizeFrame(date:t,keys:["npm","go","downloads"],sizes:["npm":GB,"go":10*GB]),
        SizeFrame(date:now,keys:["npm","go","downloads","chat"],sizes:["npm":3*GB,"go":9*GB,"downloads":5*GB,"chat":GB])
    ]
    let rows=state.changes(1,at:now)
    precondition(rows.first?.root.id=="npm" && rows.first?.delta==2*GB)
    precondition(rows.first{$0.root.id=="downloads"}?.delta==nil)
    precondition(rows.first{$0.root.id=="chat"}?.delta==nil)
    precondition(rows.first{$0.root.id=="go"}?.delta == -GB)
    var recovered=state
    recovered.pulses.append(Pulse(date:now.addingTimeInterval(60),free:90*GB,vm:0,swap:0))
    let report=recovered.report(hours:24,at:now.addingTimeInterval(60))
    precondition((report["largestDrop"] as? JSONObject)?["bytes"] as? Int64==6*GB)
    precondition(report["freeDeltaBytes"] as? Int64==40*GB)
    let event=state.incident(at:now)!
    precondition(event.key=="drop" && event.evidence.contains("4.00 GB") && event.evidence.contains("npm"))
    state.alerts.append(event)
    precondition(state.incident(at:now)?.key=="dir:npm")
    state.frames=[]
    precondition(state.incident(at:now)==nil)
    precondition(state.changes(1,at:now.addingTimeInterval(4000)).isEmpty)
    var burst=SpaceJournal()
    for i in 0...5 {
        let sample=Pulse(date:t.addingTimeInterval(Double(i)*60),free:50*GB,vm:2*GB,swap:GB,
            writes:[AppLoad(name:"MockApp",bytes:201_000_000,processes:2)],interval:60)
        burst.pulses.append(sample)
    }
    let alert=burst.incident(at:now)!
    precondition(alert.key=="app:MockApp")
    burst.alerts.append(alert)
    precondition(burst.incident(at:now)==nil)
    precondition(burst.writers(since:t.addingTimeInterval(61),at:now).first!.bytes==603_000_000)
    precondition(burst.report(hours:1,at:now)["freeDeltaBytes"] as? Int64==0)
    let old=ProcessMeter(),fresh=ProcessMeter()
    old.values[42]=MeterValue(name:"Browser",memory:100,written:100,start:1)
    fresh.values[42]=MeterValue(name:"Browser",memory:300,written:160,start:1)
    fresh.values[43]=MeterValue(name:"Browser",memory:100,written:GB,start:2)
    let (memory,writes)=fresh.loads(previous:old)
    precondition(memory.first?.bytes==400 && memory.first?.processes==2 && writes.first?.bytes==60)
    fresh.values[42]=MeterValue(name:"Browser",memory:300,written:GB,start:3)
    precondition(fresh.loads(previous:old).1.isEmpty)
    precondition(fresh.loads(previous:nil).1.isEmpty)
    let store=URL(fileURLWithPath:home+"/fixture-store")
    try TrendStore.save(burst,at:now,root:store)
    let restored=TrendStore.read(at:now,root:store)
    precondition(restored.alerts.count==1 && restored.pulses.count==6)
    let future=now.addingTimeInterval(171*3600)
    try TrendStore.save(SpaceJournal(),at:future,root:store)
    precondition(TrendStore.read(at:now,root:store).pulses.isEmpty)
    let legacy=Snapshot(date:t,free:12*GB,sizes:["/System/Volumes/VM":7*GB])
    var seeded=SpaceJournal()
    TrendStore.seed(&seeded,checks:[legacy])
    precondition(seeded.pulses[0].swap==nil && seeded.pulses[0].vm==7*GB)
    precondition(seeded.pulses[0].memory.isEmpty && seeded.incident(at:now)==nil)
    let usage=Usage()
    for relative in ["Library/Application Support/LarkShell/sdk_storage/test/messages.db",
                     "Library/Application Support/LarkShell/sdk_storage/test/resources/files",
                     "Library/Caches/LarkShell/Cache"] {
        let item=LargeItem(path:home+"/"+relative,bytes:GB,directory:true,incomplete:false,
                           protectedContents:false,inode:1,modified:nil)
        let classified=classify(item,managed:[:],usage:usage)
        precondition(classified.level == .system && classified.target==nil && !classified.selectable)
    }
    func session(_ days:Int,_ pinned:Bool=false) -> FolderSession {
        FolderSession(id:String(days),updated:Int64(now.timeIntervalSince1970)-Int64(86400*days),title:nil,pinned:pinned,active:false,archived:false,child:false)
    }
    precondition(SessionRisk([session(1),session(55)],lastWrite:nil,now:now).level.hasPrefix("高风险"))
    precondition(SessionRisk([session(9)],lastWrite:nil,now:now).level.hasPrefix("中风险"))
    precondition(SessionRisk([session(31)],lastWrite:nil,now:now).level.hasPrefix("长期闲置"))
    precondition(SessionRisk([session(31)],lastWrite:now,now:now).level.hasPrefix("近期写入"))
    precondition(SessionRisk([session(31),session(42,true)],lastWrite:nil,now:now).level.hasPrefix("高风险"))
    precondition(SessionRisk([],lastWrite:nil,now:now).level.hasPrefix("信息不足"))
    var git=TreeRow(path:home+"/tree")
    git.activity=TreeActivity(commit:t,git:now,session:nil)
    git.pending=ReviewState(label:"MR #15",status:"进行中 · 未合入",target:"main",url:nil)
    precondition(!git.ready && git.gitFields["review"] as? String=="MR #15")
    precondition(git.activity.latest==now && git.mergeState.contains("未合入"))
    git.pending=nil
    precondition(git.mergeState=="无法核实")
    git.proof=MergeProof(number:15,source:"test",target:"main",tip:"123",url:nil)
    git.reason="未提交"
    precondition(git.mergeState=="已核实合入" && !git.ready)
    let oldWrite=now.addingTimeInterval(-45*86400)
    let sample=home+"/Documents/Codex/day/task"
    precondition(LargeIdle.days(path:sample,write:oldWrite,sessions:[session(30)],busy:false,partial:false,now:now)==30)
    precondition(LargeIdle.days(path:sample,write:now,sessions:[session(30)],busy:false,partial:false,now:now)==0)
    precondition(LargeIdle.days(path:sample,write:oldWrite,sessions:[session(30,true)],busy:false,partial:false,now:now)==nil)
    precondition(LargeIdle.days(path:sample,write:oldWrite,sessions:nil,busy:false,partial:false,now:now)==nil)
    precondition(LargeIdle.days(path:home,write:oldWrite,sessions:nil,busy:true,partial:false,now:now)==nil)
    precondition(LargeIdle.days(path:home,write:oldWrite,sessions:nil,busy:false,partial:true,now:now)==nil)
    let testRoot=home+"/idle"
    try fm.createDirectory(atPath:testRoot+"/nested",withIntermediateDirectories:true)
    try Data(repeating:77,count:65536).write(to:URL(fileURLWithPath:testRoot+"/nested/item"))
    let scan=ScanJob()
    scan.crawl(testRoot)
    let (entries,errors)=scan.take()
    precondition(errors==0 && entries.count==3 && entries.allSatisfy{$0.latestWrite != nil && $0.bytes==65536})
    print("OK recursive scan dates, idle thresholds, pinned sessions, busy and partial data")
    let picker=Sessions()
    func scratch(_ name:String,_ reason:String?=nil)->SessionItem {
        SessionItem(part:.scratch,ids:[name],title:name,path:home+"/"+name+"/work",cwd:home+"/"+name,
                    bytes:8192,last:Int64(Date().timeIntervalSince1970)-35*86400,archived:false,children:0,
                    inode:2,modified:1,lock:reason)
    }
    let available=scratch("available"),blocked=scratch("protected","有关联任务")
    picker.inventory.rows=[available,blocked]
    picker.toggle(available)
    picker.toggle(blocked)
    precondition(picker.chosen==[available] && picker.selected==[available.id])
    picker.toggle(available)
    precondition(picker.chosen.isEmpty)
    picker.toggle(available)
    picker.days=60
    precondition(picker.selected.isEmpty)
    print("OK direct session selection, exclusion and reset")
    let browser=LargeBrowser()
    func item(_ path:String,_ inode:ino_t) -> LargeItem {
        var item=LargeItem(path:path,bytes:GB,directory:true,incomplete:false,protectedContents:false,inode:inode,modified:t)
        item.level = .sensitive
        item.target=Target(name:"fixture",hint:"",path:path,action:.manual,icon:"",owner:"",slow:false)
        return item
    }
    let parent=item(home+"/folder",1),child=item(home+"/folder/child",2)
    browser.items=[parent,child]
    browser.toggle(parent)
    precondition(browser.chosen.count==1)
    browser.toggle(child)
    precondition(browser.selected==[child.path] && browser.nominal==GB)
    let replacement=ItemFacts(row:item(child.path,3),files:1,latest:t,processes:[],busy:false,sessions:nil,exclusive:nil,snapshot:GB)
    browser.reconcile(FolderReport(parent:replacement,children:[],skipped:0,measured:t))
    precondition(browser.selected.isEmpty)
    let live=ProcessMeter.read()
    precondition(live.values.count>0 && activeSwap()>=0)
    print("OK growth, missing samples, swap, write alerts, cooldown, PID reuse, retention, native processes",live.values.count)
}
