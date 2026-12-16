import Foundation

struct AppLoad:Codable {
    let name:String
    let bytes:Int64
    let processes:Int
}
struct MeterValue {
    let name:String
    let memory:Int64
    let written:Int64
    let start:UInt64
}
final class ProcessMeter {
    var values=[Int32:MeterValue]()
    let clock=monitorClock()
    var skipped=0
    static func read() -> ProcessMeter {
        let meter=ProcessMeter()
        meter.skipped=Int(collectProcesses(Unmanaged.passUnretained(meter).toOpaque()) { context,pid,start,path,memory,written in
            guard let context,let path,let raw=String(validatingUTF8:path) else {return}
            let meter=Unmanaged<ProcessMeter>.fromOpaque(context).takeUnretainedValue()
            let main=raw.range(of:".app/Contents/").map{String(raw[..<$0.lowerBound])} ?? raw
            let name=String((main as NSString).lastPathComponent.prefix(60)).components(separatedBy:.controlCharacters).joined()
            guard !name.isEmpty,memory>=0,written>=0 else {return}
            meter.values[pid]=MeterValue(name:name,memory:memory,written:written,start:start)
        })
        return meter
    }
    func loads(previous:ProcessMeter?) -> ([AppLoad],[AppLoad]) {
        var mem=[String:Int64](),written=[String:Int64](),counts=[String:Int]()
        for (pid,value) in values {
            counts[value.name,default:0]+=1
            mem[value.name,default:0]+=value.memory
            guard let previous else {continue}
            if let old=previous.values[pid],old.start==value.start,old.name==value.name {
                written[value.name,default:0]+=max(0,value.written-old.written)
            } else if value.start>previous.clock && value.start<=clock {
                written[value.name,default:0]+=value.written
            }
        }
        func rank(_ data:[String:Int64],limit:Int)->[AppLoad] {
            data.filter{$0.value>0}.sorted{$0.value>$1.value}.prefix(limit).map{
                AppLoad(name:$0.key,bytes:$0.value,processes:counts[$0.key] ?? 0)
            }
        }
        return (rank(mem,limit:6),rank(written,limit:12))
    }
}

struct Pulse:Codable {
    let date:Date
    let free:Int64
    let vm:Int64?
    let swap:Int64?
    var memory=[AppLoad]()
    var writes=[AppLoad]()
    var interval:Double?
    var skipped=0
    var legacy=false
}
struct SizeFrame:Codable {
    let date:Date
    let keys:[String]
    let sizes:[String:Int64]
    var imported:Bool?
}
struct SpaceIncident:Codable {
    let date:Date
    let key:String
    let title:String
    let evidence:String
}
struct Growth {
    let root:WatchRoot
    let date:Date
    let bytes:Int64?
    let baseline:Date?
    let delta:Int64?
}
struct SpaceJournal:Codable {
    var pulses=[Pulse]()
    var frames=[SizeFrame]()
    var alerts=[SpaceIncident]()

    // Use only comparable values within the time window, never fill missing
    // measurements with zero. Display actual coverage for new installations.
    func growth(from start:Date,until end:Date) -> [Growth] {
        var first=[String:(Date,Int64)](),latest=[String:SizeFrame]()
        for frame in frames where frame.date>=start && frame.date<=end {
            for key in frame.keys {
                if first[key]==nil,let value=frame.sizes[key] {first[key]=(frame.date,value)}
                latest[key]=frame
            }
        }
        return WatchRoot.all.compactMap{ root -> Growth? in
            guard let frame=latest[root.id] else {return nil}
            let n=frame.sizes[root.id]
            var delta:Int64?,baseline:Date?
            if let f=first[root.id],let n,f.0<frame.date {
                delta=n-f.1
                baseline=f.0
            }
            return Growth(root:root,date:frame.date,bytes:n,baseline:baseline,delta:delta)
        }.sorted{($0.delta ?? Int64.min)>($1.delta ?? Int64.min)}
    }
    func changes(_ hours:Int,at now:Date) -> [Growth] {
        growth(from:now.addingTimeInterval(-Double(hours)*3600),until:now)
    }
    func window(_ hours:Int,at now:Date) -> [Pulse] {
        let start=now.addingTimeInterval(-Double(hours)*3600)
        return pulses.filter{$0.date>=start && $0.date<=now}
    }
    func writers(since start:Date,at now:Date) -> [AppLoad] {
        var bytes=[String:Int64](),counts=[String:Int]()
        for p in pulses.reversed() where p.date<=now {
            if p.date<=start {break}
            guard let duration=p.interval, duration>0,duration<=100,
                  p.date.timeIntervalSince(start)+0.5>=duration else {continue}
            for w in p.writes {
                bytes[w.name,default:0]+=w.bytes
                counts[w.name]=max(w.processes,counts[w.name] ?? 0)
            }
        }
        return bytes.sorted{$0.value>$1.value}.prefix(6).map{AppLoad(name:$0.key,bytes:$0.value,processes:counts[$0.key] ?? 0)}
    }
    func explain(_ first:Pulse,_ last:Pulse,changes:[Growth]) -> String {
        let loss=first.free-last.free
        guard last.date>first.date else {return "已开始记录，等待下一次采样。"}
        var parts=[String]()
        if loss>0 {parts.append("可用空间减少 "+amount(loss))}
        else if loss<0 {parts.append("可用空间增加 "+amount(-loss))}
        else {parts.append("可用空间持平")}
        var known:Int64=0
        if let previous=first.vm,let current=last.vm,current-previous>=10_000_000 {
            let delta=current-previous
            known+=delta
            parts.append("虚拟内存卷增长 "+amount(delta))
        }
        if let previous=first.vm,let current=last.vm,previous-current>=GB {
            parts.append("虚拟内存卷缩小 "+amount(previous-current))
        }
        let evidence=changes.filter{($0.delta ?? 0)>=1_000_000}
        for row in evidence.prefix(3) {
            let delta=row.delta ?? 0
            known+=delta
            parts.append(row.root.name+" 增长 "+amount(delta))
        }
        if loss>0 && known<loss/2+1 {
            parts.append(known==0 ? "暂时没有足够的目录或虚拟内存证据":"现有采样只能解释部分变化")
        }
        return parts.joined(separator:"。")+"。"
    }
    // A reboot or a large cleanup can conceal a serious earlier drop in the net figure.
    func largestDrop(_ points:[Pulse]) -> (Pulse,Pulse)? {
        guard var peak=points.first else {return nil}
        var start=peak,low=peak
        for p in points.dropFirst() {
            if p.free>peak.free {peak=p}
            if peak.free-p.free>start.free-low.free {start=peak; low=p}
        }
        return start.free-low.free>=100_000_000 ? (start,low):nil
    }
    func summary(hours:Int,at now:Date) -> String {
        let span=window(hours,at:now)
        guard let first=span.first,let last=span.last else {return "此时段尚无磁盘采样。"}
        return explain(first,last,changes:changes(hours,at:now))
    }
    func recentPeak(at now:Date) -> Pulse? {
        pulses.reversed().prefix{now.timeIntervalSince($0.date)<=900}.filter{!$0.legacy && $0.date<=now}.max{$0.free<$1.free}
    }
    func incident(at now:Date) -> SpaceIncident? {
        guard let current=pulses.last,!current.legacy,now.timeIntervalSince(current.date)<120 else {return nil}
        func allowed(_ key:String) -> Bool {
            !alerts.contains{$0.key==key && now.timeIntervalSince($0.date)<1800}
        }
        let recent=writers(since:now.addingTimeInterval(-300),at:now)
        if let peak=recentPeak(at:now),peak.free-current.free>=5*GB,allowed("drop") {
            var why=explain(peak,current,changes:growth(from:peak.date,until:now))
            if let app=current.memory.first,let before=peak.vm,let after=current.vm,after-before>=GB {
                why+=" 当前内存占用最高的是 "+app.name+"，尚不能确定交换空间归属。"
            }
            if let writer=recent.first,writer.bytes>=100_000_000 {
                why+=" 近 5 分钟 "+writer.name+" 写入 "+amount(writer.bytes)+"，写入量可能含覆盖。"
            }
            return SpaceIncident(date:now,key:"drop",title:"15 分钟内空间骤降",evidence:why)
        }
        if let app=recent.first(where:{$0.bytes>=GB && allowed("app:"+$0.name)}) {
            return SpaceIncident(date:now,key:"app:"+app.name,title:app.name+" 短时大量写入",
                evidence:"近 5 分钟记录到写入 "+amount(app.bytes)+"，含覆盖写入。请对照可用空间和目录净增长。")
        }
        if let row=growth(from:now.addingTimeInterval(-900),until:now).first(where:{
            ($0.delta ?? 0)>=GB && allowed("dir:"+$0.root.id)
        }) {
            return SpaceIncident(date:now,key:"dir:"+row.root.id,title:row.root.name+" 增长较快",
                evidence:"15 分钟内目录占用净增 "+amount(row.delta ?? 0)+"。"+row.root.display)
        }
        return nil
    }
}

// One bounded file per hour. Updating the current hour never rewrites a week of samples.
enum TrendStore {
    static let folder=Agent.support.appendingPathComponent("Trends",isDirectory:true)
    static func bucket(_ date:Date) -> Int {Int(date.timeIntervalSince1970/3600)}
    static func read(at now:Date,root:URL=folder) -> SpaceJournal {
        var result=SpaceJournal()
        let end=bucket(now)
        guard root.resolvingSymlinksInPath().path==root.path else {return result}
        for i in (end-168)...end {
            let file=root.appendingPathComponent("\(i).json")
            guard let s=metadata(file.path),s.st_mode & S_IFMT==S_IFREG,s.st_size<4_000_000,
                  let data=try? Data(contentsOf:file),
                  let part=try? JSONDecoder().decode(SpaceJournal.self,from:data) else {continue}
            result.pulses+=part.pulses.filter{bucket($0.date)==i && $0.date<=now}
            result.frames+=part.frames.filter{bucket($0.date)==i && $0.date<=now}
            result.alerts+=part.alerts.filter{bucket($0.date)==i && $0.date<=now}
        }
        return result
    }
    static func seed(_ source:inout SpaceJournal,checks:[Snapshot]) {
        let first=source.pulses.first?.date ?? .distantFuture
        let old=checks.filter{$0.date<first}.sorted{$0.date<$1.date}
        source.pulses.insert(contentsOf:old.map {Pulse(date:$0.date,free:$0.free,vm:$0.sizes["/System/Volumes/VM"],swap:nil,legacy:true)},at:0)
        let rows=old.map { sample -> SizeFrame in
            var values=[String:Int64]()
            for r in WatchRoot.fast+WatchRoot.slow {values[r.id]=sample.sizes[r.path]}
            return SizeFrame(date:sample.date,keys:Array(values.keys),sizes:values,imported:true)
        }
        source.frames.insert(contentsOf:rows,at:0)
    }
    static func load() -> SpaceJournal {
        var result=read(at:Date())
        seed(&result,checks:(try? Agent.snapshot("Checks.json",[Snapshot].self)) ?? [])
        return result
    }
    static func save(_ journal:SpaceJournal,at date:Date,root:URL=folder) throws {
        guard root.resolvingSymlinksInPath().path==root.path else {throw Problem("监控目录异常")}
        try fm.createDirectory(at:root,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        let i=bucket(date)
        let part=SpaceJournal(pulses:journal.pulses.filter{!$0.legacy && bucket($0.date)==i},
            frames:journal.frames.filter{$0.imported != true && bucket($0.date)==i},alerts:journal.alerts.filter{bucket($0.date)==i})
        let file=root.appendingPathComponent("\(i).json")
        try JSONEncoder().encode(part).write(to:file,options:.atomic)
        for name in children(root.path) where matches(name,#"^[0-9]+\.json$"#) {
            if let hour=Int(name.dropLast(5)),hour<i-168 {
                let path=root.appendingPathComponent(name).path
                if let s=metadata(path),s.st_mode & S_IFMT==S_IFREG,s.st_uid==getuid() {_=unlink(path)}
            }
        }
    }
}
