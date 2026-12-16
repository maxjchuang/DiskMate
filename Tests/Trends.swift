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
        precondition(classified.level == .system && classified.target==nil && !classified.canUnlock)
    }
    let live=ProcessMeter.read()
    precondition(live.values.count>0 && activeSwap()>=0)
    print("OK growth, missing samples, swap, write alerts, cooldown, PID reuse, retention, native processes",live.values.count)
}
