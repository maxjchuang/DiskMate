import SwiftUI
import UserNotifications

struct TreeHistory: Codable, Identifiable {
    let date:Date
    let automatic:Bool
    let checked:Int
    let removed:Int
    let delta:Int64?
    let messages:[String]
    var id:Date {date}
}

final class Worktrees: ObservableObject {
    @Published private(set) var scanning=false
    @Published private(set) var coverage="全部本地磁盘"
    private var discovery:GitDiscovery?
    private let sizeQueue=OperationQueue()
    private let sizeURL=fm.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("YuLiang/TreeSizes.json")
    @Published private(set) var sizes=[String:TreeFootprint]()
    @Published private(set) var measuring=Set<String>()
    @Published private(set) var unreadable=Set<String>()

    func sizeLabel(_ path:String) -> String {
        guard let size=sizes[path] else {return measuring.contains(path) ? "测量中…" : "未测量"}
        return size.allocatedLabel
    }
    func measure(_ path:String) {
        guard !measuring.contains(path),rows.contains(where:{$0.path==path}) else {return}
        measuring.insert(path)
        unreadable.remove(path)
        sizeQueue.addOperation {
            let result=TreeFootprint.read(path)
            DispatchQueue.main.async {
                self.measuring.remove(path)
                guard self.rows.contains(where:{$0.path==path}) else {return}
                if let result {
                    self.sizes[path]=result
                    self.persistSizes()
                } else {self.unreadable.insert(path)}
            }
        }
    }
    private func persistSizes() {
        do {
            try fm.createDirectory(at:sizeURL.deletingLastPathComponent(),withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
            try JSONEncoder().encode(sizes).write(to:sizeURL,options:.atomic)
        } catch {status="测量完成，无法保存占用快照"}
    }
    func selectedSize(_ batch:[TreeRow],exclusive:Bool=false) -> String {
        let roots=batch.filter{row in !batch.contains{$0.path != row.path && row.path.hasPrefix($0.path+"/")}}
        let measured=roots.compactMap{sizes[$0.path]}
        if measured.isEmpty && !roots.isEmpty {return "尚未测量"}
        if exclusive {
            let values=measured.compactMap{$0.exclusive}
            return values.count==roots.count ? amount(values.reduce(0,+)):"未核实"
        }
        let partial=measured.count != roots.count || measured.contains{$0.partial}
        return (partial ? "至少 ":"")+amount(measured.reduce(0){$0+$1.bytes})
    }
    @Published private(set) var host:String
    @Published private(set) var enabled:Bool
    @Published private(set) var rows:[TreeRow]=[]
    @Published private(set) var busy=false
    @Published private(set) var inspected=false
    @Published private(set) var history:[TreeHistory]
    @Published private(set) var removedPaths=[String]()
    @Published var selected=Set<String>()
    @Published var status="查找 Git 登记的工作树"
    private let preferences:UserDefaults
    private var lastRun:Date
    private let queue=DispatchQueue(label:"YuLiang.Worktrees",qos:.utility)
    private let cli:String?
    var candidates:[TreeRow] {rows.filter{$0.ready}}
    var chosen:[TreeRow] {rows.filter{$0.ready && selected.contains($0.path)}}
    var nextRun:Date {lastRun.addingTimeInterval(86400)}

    init(preferences:UserDefaults = .standard,cli:String?=TreeInspector.findCLI()) {
        self.preferences=preferences
        self.cli=cli
        sizeQueue.maxConcurrentOperationCount=3
        sizeQueue.qualityOfService = .utility
        if let data=try? Data(contentsOf:sizeURL),let cached=try? JSONDecoder().decode([String:TreeFootprint].self,from:data) {
            sizes=cached.filter{$0.value.belongs(to:$0.key)}
        }
        host=preferences.string(forKey:"treeHost") ?? ""
        // Earlier versions allowed writes only under user-selected folders.
        // A previous opt-in does not authorize automatic removal on other volumes.
        enabled=preferences.bool(forKey:"allGitAutomatic")
        lastRun=preferences.object(forKey:"treeLastRun") as? Date ?? .distantPast
        history=preferences.data(forKey:"treeHistory").flatMap{try? JSONDecoder().decode([TreeHistory].self,from:$0)} ?? []
    }

    func configure(host:String) {
        guard !busy, self.host != host else {return}
        enabled=false
        preferences.set(false,forKey:"allGitAutomatic")
        self.host=host
        preferences.set(host,forKey:"treeHost")
        rows=[]
        selected=[]
        inspected=false
        status="核查设置已更新"
    }

    func setAutomatic(_ value:Bool, model:Model) {
        guard !busy, !model.cleaning,measuring.isEmpty else {return}
        enabled=value
        preferences.set(value,forKey:"allGitAutomatic")
        if value {scan(model,automatic:true)}
    }

    func runIfDue(_ model:Model) {
        guard enabled, !busy, !model.cleaning, !model.scanning,
              !NSApp.isActive, Date()>=nextRun else {return}
        scan(model,automatic:true)
    }

    func stopScan() {
        discovery?.cancel()
        status="正在停止检查…"
    }

    func scan(_ model:Model, automatic:Bool=false) {
        guard !busy, !model.cleaning, !automatic || enabled else {return}
        let inspector=TreeInspector(host:host,cli:cli)
        let job=GitDiscovery()
        discovery=job
        busy=true
        scanning=true
        if automatic {
            model.cleaning=true
            lastRun=Date()
            preferences.set(lastRun,forKey:"treeLastRun")
        }
        rows=[]
        selected=[]
        status="正在查找本地 Git 登记…"
        let cached=preferences.stringArray(forKey:"gitRegistryCache") ?? []
        queue.async {
            let workers=OperationQueue()
            workers.maxConcurrentOperationCount=3
            workers.qualityOfService = .utility
            let usage=Usage()
            do {
                try job.run(inspector:inspector,cached:cached) { path in
                    workers.addOperation {
                        guard !job.cancelled else {return}
                        let row=inspector.evaluate(path,usage:usage)
                        DispatchQueue.main.async {
                            guard !job.cancelled else {return}
                            self.rows.append(row)
                            self.status="扫描本地磁盘 · 已核查 \(self.rows.count) 个"
                        }
                    }
                }
                if job.cancelled { workers.cancelAllOperations() }
                workers.waitUntilAllOperationsAreFinished()
                DispatchQueue.main.async {
                    self.discovery=nil
                    self.scanning=false
                    if job.cancelled {
                        self.busy=false
                        if automatic {model.cleaning=false}
                        self.status="已停止 · 已检查 \(self.rows.count) 个，未执行清理"
                        return
                    }
                    self.inspected=true
                    self.preferences.set(job.registries.sorted(),forKey:"gitRegistryCache")
                    let gaps=job.skipped>0 ? " · \(job.skipped) 处未读全":""
                    self.coverage="\(job.volumes) 个本地卷 · \(job.registries.count) 个仓库 · \(job.missing) 条失效或不可访问登记"+gaps
                    self.rows.sort{ $0.ready != $1.ready ? $0.ready : $0.path<$1.path }
                    let livePaths=Set(self.rows.map(\.path))
                    self.sizes=self.sizes.filter{livePaths.contains($0.key) && $0.value.belongs(to:$0.key)}
                    let batch=self.candidates
                    self.status="检查 \(self.rows.count) 个 · 可清理 \(batch.count) 个"+gaps
                    if automatic && !batch.isEmpty {
                        self.perform(batch,model:model,inspector:inspector,automatic:true)
                    } else {
                        self.busy=false
                        if !automatic {
                            for row in self.rows where self.sizes[row.path].map({$0.partial || Date().timeIntervalSince($0.measured)>86400}) ?? true {
                                self.measure(row.path)
                            }
                        }
                        if automatic {
                            model.cleaning=false
                            self.save(removed:0,automatic:true,delta:0,messages:self.rows.map{$0.label+" · "+($0.reason ?? "保留")})
                        }
                    }
                }
            } catch {
                job.cancel()
                workers.cancelAllOperations()
                DispatchQueue.main.async {
                    self.discovery=nil
                    self.scanning=false
                    self.busy=false
                    self.status="检查失败 · "+error.localizedDescription
                    if automatic {
                        model.cleaning=false
                        self.save(removed:0,automatic:true,delta:nil,messages:[self.status])
                    }
                }
            }
        }
    }

    func cleanSelected(_ model:Model) {
        guard !busy,!model.cleaning,!chosen.isEmpty,chosen.allSatisfy({!measuring.contains($0.path)}) else {return}
        busy=true
        model.cleaning=true
        perform(chosen,model:model,inspector:TreeInspector(host:host,cli:cli),automatic:false)
    }

    private func perform(_ batch:[TreeRow],model:Model,inspector:TreeInspector,automatic:Bool) {
        let measured=sizes
        let skipped=automatic ? rows.filter{!$0.ready}.map{$0.label+" · "+($0.reason ?? "保留")} : []
        queue.async {
            let before=Disk.read()?.free
            var notes=[String]()
            var removed=[String]()
            var failures=[String:String]()
            for (index,row) in batch.enumerated() {
                DispatchQueue.main.async {self.status="复核与清理 \(index+1) / \(batch.count) · "+row.label}
                let size=measured[row.path].map{amount($0.bytes)} ?? "未测量"
                let prefix=row.short+" · "+size+" · "+(row.proof?.label ?? "Git")+" · "
                do {
                    guard before != nil else {throw Problem("磁盘读数不可用")}
                    let message=try inspector.remove(row)
                    notes.append(prefix+message)
                    removed.append(row.path)
                } catch {
                    failures[row.path]=error.localizedDescription
                    notes.append(prefix+error.localizedDescription)
                }
            }
            let after=Disk.read()?.free
            let change=before.flatMap{start in after.map{$0-start}}
            let successes=removed
            let errors=failures
            let messages=notes+skipped
            DispatchQueue.main.async {
                self.save(removed:successes.count,automatic:automatic,delta:change,messages:messages)
                self.removedPaths=successes
                for path in successes {self.sizes.removeValue(forKey:path)}
                self.persistSizes()
                self.rows.removeAll {successes.contains($0.path)}
                for index in self.rows.indices {
                    if let reason=errors[self.rows[index].path] {self.rows[index].reason=reason}
                }
                self.selected=[]
                self.busy=false
                model.cleaning=false
                model.tick()
                self.status="已移除 \(successes.count) 个 · 跳过 \(errors.count+skipped.count) 个"
                if let change {self.status+=" · 可用空间 "+amount(change,signed:true)}
                if automatic {
                    let note=UNMutableNotificationContent()
                    note.title="余量 · 工作树自动清理"
                    note.body=self.status
                    UNUserNotificationCenter.current().add(UNNotificationRequest(identifier:"worktrees",content:note,trigger:nil)) {_ in}
                }
            }
        }
    }

    private func save(removed:Int,automatic:Bool,delta:Int64?,messages:[String]) {
        let record=TreeHistory(date:Date(),automatic:automatic,checked:messages.count,removed:removed,delta:delta,messages:messages)
        history=Array(([record]+history).prefix(20))
        preferences.set(try? JSONEncoder().encode(history),forKey:"treeHistory")
    }
}
