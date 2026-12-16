import SwiftUI
import UserNotifications

extension Notification.Name {
    static let showTrends=Notification.Name("DiskMate.showTrends")
}

// Background queues are independent so a large checkout cannot delay swap
// sampling or a web-cache alert. Only the sampling queue owns the mutable log.
final class SpaceMonitor:ObservableObject {
    @Published private(set) var journal=SpaceJournal()
    @Published private(set) var failure:String?
    @Published private(set) var sampling=false
    private let queue=DispatchQueue(label:"DiskMate.trends",qos:.utility)
    private let quick=DispatchQueue(label:"DiskMate.small",qos:.utility)
    private let deep=DispatchQueue(label:"DiskMate.large",qos:.background)
    private let lark=DispatchQueue(label:"DiskMate.lark",qos:.utility)
    private var state=SpaceJournal()
    private var previous:ProcessMeter?
    private var previousDate:Date?
    private var pending=Set<String>()
    private var due=[String:Date]()
    private var loaded=false

    func refreshLark() {
        queue.async {
            self.due["lark"] = .distantPast
            self.schedule("lark",roots:WatchRoot.lark,on:self.lark,seconds:300,force:false)
        }
    }

    func sample(force:Bool=false) {
        queue.async {
            if !self.loaded {
                self.state=TrendStore.load()
                self.loaded=true
            }
            let now=Date()
            guard let d=Disk.read() else {
                DispatchQueue.main.async { self.failure="无法读取磁盘" }
                return
            }
            if self.previousDate.map({now.timeIntervalSince($0)>=10}) ?? true {
                let swap=activeSwap()
                let meter=ProcessMeter.read()
                let gap=self.previousDate.map{now.timeIntervalSince($0)}
                let prior=(gap ?? 999)>100 ? nil:self.previous
                let loads=meter.loads(previous:prior)
                let sample=Pulse(date:now,free:d.free,vm:d.vm>=0 ? d.vm:nil,swap:swap>=0 ? swap:nil,
                                 memory:loads.0,writes:loads.1,interval:prior==nil ? nil:gap,skipped:meter.skipped)
                self.previous=meter
                self.previousDate=now
                self.state.pulses.append(sample)
                self.publish(now)
            }
            let peak=self.state.recentPeak(at:now)?.free ?? d.free
            let urgent=force || (peak-d.free>=5*GB && !self.state.alerts.contains{
                $0.key=="drop" && now.timeIntervalSince($0.date)>5 && now.timeIntervalSince($0.date)<1800
            })
            self.schedule("lark",roots:WatchRoot.lark,on:self.lark,seconds:300,force:urgent)
            for root in WatchRoot.fast {
                self.schedule(root.id,roots:[root],on:self.quick,seconds:300,force:urgent)
            }
            for root in WatchRoot.slow {
                self.schedule(root.id,roots:[root],on:self.deep,seconds:2400,force:false)
            }
        }
    }
    private func schedule(_ key:String,roots:[WatchRoot],on worker:DispatchQueue,seconds:Double,force:Bool) {
        let now=Date()
        let last=state.frames.last(where:{$0.keys.contains(roots[0].id)})?.date
        let next=due[key] ?? last?.addingTimeInterval(seconds) ?? .distantPast
        guard !pending.contains(key),force || now>=next else {return}
        if force,let last,now.timeIntervalSince(last)<45 {return}
        pending.insert(key)
        if key=="lark" {DispatchQueue.main.async {self.sampling=true}}
        worker.async {
            let begin=Date()
            var sizes=[String:Int64]()
            if key=="lark" {sizes=LarkMeter.measure()}
            else {for root in roots {sizes[root.id]=WatchRoot.read(root.path)}}
            let frame=SizeFrame(date:Date(),keys:roots.map(\.id),sizes:sizes)
            self.queue.async {
                self.pending.remove(key)
                // Back off expensive trees to keep the steady-state duty cycle low.
                let wait=min(key=="lark" ? 1800:21600,max(seconds,frame.date.timeIntervalSince(begin)*100))
                self.due[key]=frame.date.addingTimeInterval(wait)
                self.state.frames.append(frame)
                self.publish(frame.date)
                if key=="lark" {DispatchQueue.main.async {self.sampling=false}}
            }
        }
    }
    private func publish(_ date:Date) {
        let limit=date.addingTimeInterval(-169*3600)
        state.pulses.removeAll{$0.date<limit}
        state.frames.removeAll{$0.date<limit}
        state.alerts.removeAll{$0.date<limit}
        if let alert=state.incident(at:date) {
            state.alerts.append(alert)
            let note=UNMutableNotificationContent()
            note.title=appTitle+" · "+alert.title
            note.body=alert.evidence
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier:"trend-"+alert.key,content:note,trigger:nil),withCompletionHandler:nil)
        }
        let failureText:String?
        do {try TrendStore.save(state,at:date); failureText=nil}
        catch {failureText="监控记录未能保存，仅显示本次运行的采样"}
        let snapshot=state
        DispatchQueue.main.async {self.journal=snapshot; self.failure=failureText}
    }
}

extension SpaceJournal {
    func report(hours:Int,at now:Date) -> JSONObject {
        let points=window(hours,at:now)
        let rows=changes(hours,at:now)
        func loads(_ list:[AppLoad])->[JSONObject] {
            list.map{["app":$0.name,"bytes":$0.bytes,"processes":$0.processes]}
        }
        var out:JSONObject=["hours":hours,"summary":summary(hours:hours,at:now),
            "sampleCount":points.count,"tracking":WatchRoot.all.count,
            "note":"VM 卷与交换空间不可相加。应用写入可能覆盖旧文件，不能直接换算为净增长。目录按各自的实际采样时间对比。"]
        out["directories"]=rows.map { row -> JSONObject in
            var v:JSONObject=["name":row.root.name,"category":row.root.group,"path":row.root.display,
                "sampledAt":agentDate(row.date),"available":row.bytes != nil]
            v["bytes"]=row.bytes
            v["deltaBytes"]=row.delta
            v["baselineAt"]=row.baseline.map(agentDate)
            return v
        }
        if let first=points.first,let last=points.last {
            out["from"]=agentDate(first.date)
            out["until"]=agentDate(last.date)
            out["freeBytes"]=last.free
            out["freeDeltaBytes"]=last.free-first.free
            out["vmBytes"]=last.vm
            out["swapUsedBytes"]=last.swap
            if let a=first.vm,let b=last.vm {out["vmDeltaBytes"]=b-a}
            out["memoryFootprint"]=loads(last.memory)
            out["processesSkipped"]=last.skipped
            out["writersLast5Minutes"]=loads(writers(since:last.date.addingTimeInterval(-300),at:last.date))
            let low=points.min{$0.free<$1.free}!
            out["lowestFreeBytes"]=low.free
            out["lowestAt"]=agentDate(low.date)
            out["memoryAtLowestFree"]=loads(low.memory)
            out["peakSwapUsedBytes"]=points.compactMap{$0.swap}.max()
            if let (peak,trough)=largestDrop(points) {
                out["largestDrop"]=["from":agentDate(peak.date),"until":agentDate(trough.date),
                    "bytes":peak.free-trough.free,"memoryAtEnd":loads(trough.memory),
                    "summary":explain(peak,trough,changes:growth(from:peak.date,until:trough.date))] as JSONObject
            }
        }
        out["alerts"]=alerts.reversed().filter{now.timeIntervalSince($0.date)<=Double(hours)*3600}.prefix(20).map{
            ["date":agentDate($0.date),"title":$0.title,"evidence":$0.evidence]
        }
        return out
    }
}
