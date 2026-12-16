import SwiftUI
import ServiceManagement
import UserNotifications

struct Snapshot:Codable {
    var date:Date
    var free:Int64
    var sizes:[String:Int64]
}
struct Report:Identifiable {
    let id=UUID()
    let before:Int64
    let after:Int64?
    let nominal:Int64
    let notes:[String]
}
func warning(_ disk:Disk, peak:Int64) -> String? {
    let drop=peak-disk.free
    if drop >= 5*GB { return "近 15 分钟可用空间下降了 "+amount(drop) }
    if disk.free<10*GB { return "可用空间已低于 10 GB" }
    if disk.free<25*GB { return "可用空间已低于 25 GB" }
    return nil
}
final class Model:ObservableObject {
    @Published var disk=Disk.read()
    @Published var status="正在准备体检"
    @Published var targets:[Target]=[]
    @Published var readings:[String:Reading]=[:]
    @Published var selected=Set<String>()
    @Published var focus:Target?
    @Published var scanning=false
    @Published var cleaning=false
    @Published var report:Report?
    @Published var history:[Snapshot]=[]
    @Published var last:[String:Int64]=[:]
    @Published var warningText:String?
    @Published var failure:String?
    @Published var checking=true
    @Published var login=SMAppService.mainApp.status == .enabled
    private var samples:[(Date,Int64)]=[]
    private var lastAlert=Date.distantPast
    private var lastLevel=0
    private let storage=fm.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("YuLiang/Checks.json")
    private let queue=OperationQueue()
    private var generation=0
    private var pending=0
    private var start=Date()
    var statusChanged:(()->Void)?
    init() {
        queue.maxConcurrentOperationCount=5
        queue.qualityOfService = .utility
        if let data=try? Data(contentsOf:storage),let old=try? JSONDecoder().decode([Snapshot].self,from:data) { history=old }
    }
    func tick() {
        guard let d=Disk.read() else { disk=nil; statusChanged?(); return }
        disk=d
        let now=Date()
        samples.removeAll{now.timeIntervalSince($0.0)>900}
        let peak=samples.map{$0.1}.max() ?? d.free
        samples.append((now,d.free))
        let level=d.free<10*GB ? 2 : (d.free<25*GB ? 1 : 0)
        let drop=peak-d.free>=5*GB
        let message=warning(d,peak:peak)
        if let message=message, (level>lastLevel || drop || now.timeIntervalSince(lastAlert)>21600),
           (level>lastLevel || now.timeIntervalSince(lastAlert)>1800) {
            lastAlert=now
            warningText=message
            let note=UNMutableNotificationContent()
            note.title="\(appTitle) · "+message
            note.body="当前可用 "+amount(d.free)+(d.vm>=0 ? "，虚拟内存 "+amount(d.vm)+"。" : "。")
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier:"disk",content:note,trigger:nil),withCompletionHandler:nil)
        }
        warningText=message
        lastLevel=level
        statusChanged?()
    }
    func canSelect(_ t:Target) -> Bool {
        guard let r=readings[t.id] else { return false }
        return !checking && !cleaning && t.action != .view && r.size>0 && r.lock==nil && !r.partial
    }
    func toggle(_ t:Target) {
        guard canSelect(t) else { return }
        if !selected.insert(t.id).inserted { selected.remove(t.id) }
    }
    var chosen:[Target] { targets.filter{selected.contains($0.id)} }
    var nominal:Int64 { chosen.reduce(0){$0+(readings[$1.id]?.size ?? 0)} }
    var safe:[Target] { visible.filter{$0.action.safe} }
    var large:[Target] { visible.filter{!$0.action.safe && $0.action != .view && (readings[$0.id]?.size ?? 0)>=GB} }
    var others:[Target] { visible.filter{!$0.action.safe && ($0.action == .view || (readings[$0.id]?.size ?? 0)<GB)} }
    var visible:[Target] {
        targets.filter { t in
            guard let r=readings[t.id] else { return t.slow }
            return r.size>0 || r.partial
        }.sorted { (readings[$0.id]?.size ?? -1) > (readings[$1.id]?.size ?? -1) }
    }
    func scan(includeSlow:Bool=false) {
        guard !scanning && !cleaning else { return }
        tick()
        generation+=1
        let token=generation
        start=Date()
        scanning=true
        checking=true
        selected=[]
        focus=nil
        last=history.last?.sizes ?? [:]
        readings=[:]
        targets=[]
        status="正在核查使用情况…"
        DispatchQueue.global(qos:.userInitiated).async {
            let list=catalog()
            let work=list.filter{!$0.slow || includeSlow}
            DispatchQueue.main.async {
                self.targets=list
                self.pending=work.count+1
                let usageTask=BlockOperation {
                    let usage=Usage()
                    let locks=Dictionary(uniqueKeysWithValues:list.compactMap { t in usage.lock(t).map{(t.id,$0)} })
                    DispatchQueue.main.async {
                        guard self.generation==token else {return}
                        for (id,reason) in locks { self.locks[id]=reason; self.readings[id]?.lock=reason }
                        self.checking=false
                        self.done()
                    }
                }
                self.locks=[:]
                self.queue.addOperation(usageTask)
                for t in work.sorted(by:{ $0.action.safe && !$1.action.safe }) {
                    self.queue.addOperation {
                        let base=readTarget(t)
                        DispatchQueue.main.async {
                            guard self.generation==token else {return}
                            var result=base
                            if let reason=self.locks[t.id] { result.lock=reason }
                            self.readings[t.id]=result
                            self.done()
                        }
                    }
                }
            }
        }
    }
    private var locks:[String:String]=[:]
    private func done() {
        pending-=1
        if pending>0 {
            status="已检查 \(readings.count) 项 · 还有 \(pending) 项"
            return
        }
        scanning=false
        tick()
        status=String(format:"体检完成 · %.1f 秒",Date().timeIntervalSince(start))
        saveSnapshot()
    }
    private func saveSnapshot() {
        var sizes=readings.filter{!$0.value.partial}.mapValues{$0.size}
        for t in targets where readings[t.id]==nil { sizes[t.id]=last[t.id] }
        guard let free=disk?.free else { status="磁盘读数不可用"; return }
        history.append(Snapshot(date:Date(),free:free,sizes:sizes))
        history=Array(history.suffix(60))
        do {
            try fm.createDirectory(at:storage.deletingLastPathComponent(),withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
            try JSONEncoder().encode(history).write(to:storage,options:.atomic)
        } catch { failure="快照保存失败 · "+error.localizedDescription }
    }
    func clean() {
        let plan=chosen.filter{canSelect($0)}
        guard !plan.isEmpty, !cleaning else { return }
        if scanning {
            saveSnapshot()
            generation+=1
            queue.cancelAllOperations()
            scanning=false
        }
        let scanned=readings, sum=nominal
        cleaning=true
        focus=nil
        DispatchQueue.global(qos:.userInitiated).async {
            guard let before=Disk.read() else {
                DispatchQueue.main.async { self.cleaning=false; self.failure="无法读取清理前空间，操作已取消" }
                return
            }
            var notes:[String]=[]
            for target in plan {
                DispatchQueue.main.async { self.status="正在复核 · "+target.name }
                guard let r=scanned[target.id] else { continue }
                do { notes.append(target.name+" · "+(try AgentPlans.withLock {try execute(target,expected:r)})) }
                catch { notes.append(target.name+" · "+error.localizedDescription) }
            }
            let result=Report(before:before.free,after:Disk.read()?.free,nominal:sum,notes:notes)
            DispatchQueue.main.async {
                self.cleaning=false
                self.report=result
                self.scan()
            }
        }
    }
    func toggleLogin() {
        do {
            if login { try SMAppService.mainApp.unregister() } else { try SMAppService.mainApp.register() }
            login=SMAppService.mainApp.status == .enabled
            if SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        } catch { failure=error.localizedDescription }
    }
}
