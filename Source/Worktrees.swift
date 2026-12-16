import SwiftUI
import UserNotifications

struct TreeHistory: Codable, Identifiable {
    let date:Date
    let automatic:Bool
    let checked:Int
    let removed:Int
    let delta:Int64?
    let messages:[String]
    var cacheBytes:Int64?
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
    @Published private(set) var quickMerged=false
    @Published private(set) var quickIdle=false
    var knownRegistries:[String] {preferences.stringArray(forKey:"gitRegistryCache") ?? []}
    @Published private(set) var history:[TreeHistory]
    @Published private(set) var removedPaths=[String]()
    @Published var selected=Set<String>()
    @Published var status="查找 Git 登记的工作树"
    private let preferences:UserDefaults
    @Published private(set) var idleEnabled:Bool
    @Published private(set) var idleDays:Int
    @Published private(set) var idleRows=[IdleRow]()
    @Published private(set) var idleStatus="检查闲置依赖"
    @Published private(set) var idleInspected=false
    @Published private(set) var idleScanning=false
    @Published var idleSelected=Set<String>()
    private var lastIdleRun:Date
    var idleDue:Date {lastIdleRun.addingTimeInterval(86400)}
    var idleChosen:[IdleRow] {idleRows.filter{$0.ready && idleSelected.contains($0.path)}}
    var idleCandidates:[IdleRow] {idleRows.filter{$0.ready}}
    private var lastRun:Date
    private let queue=DispatchQueue(label:"DiskMate.Worktrees",qos:.utility)
    private let cli:String?
    var candidates:[TreeRow] {rows.filter{$0.ready}}
    var chosen:[TreeRow] {rows.filter{$0.manualAllowed && selected.contains($0.path)}}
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
        let days=preferences.integer(forKey:"idleCacheDays")
        idleDays=IdlePolicy.thresholds.contains(days) ? days:30
        idleEnabled=preferences.bool(forKey:"idleCacheEnabled")
        lastIdleRun=preferences.object(forKey:"idleCacheLastRun") as? Date ?? .distantPast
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
        guard !busy, !model.cleaning, !model.scanning, measuring.isEmpty, !NSApp.isActive else {return}
        if enabled && Date()>=nextRun {scan(model,automatic:true)}
        else if idleEnabled && Date()>=idleDue {scanIdle(model,automatic:true)}
    }

    func stopScan() {
        discovery?.cancel()
        if idleScanning {idleStatus="正在停止检查…"} else {status="正在停止检查…"}
    }

    func scan(_ model:Model, automatic:Bool=false,quick:Bool=false) {
        guard !busy, !model.cleaning, !automatic || enabled else {return}
        let inspector=TreeInspector(host:host,cli:cli)
        let job=GitDiscovery()
        let localOnly=quick && !automatic && !knownRegistries.isEmpty
        discovery=job
        busy=true
        scanning=true
        if automatic {
            model.cleaning=true
            lastRun=Date()
            preferences.set(lastRun,forKey:"treeLastRun")
        }
        inspected=false
        quickMerged=localOnly
        rows=[]
        selected=[]
        status="正在查找本地 Git 登记…"
        let cached=preferences.stringArray(forKey:"gitRegistryCache") ?? []
        queue.async {
            let workers=OperationQueue()
            workers.maxConcurrentOperationCount=3
            workers.qualityOfService = .utility
            let usage=Usage()
            let activity=(try? SessionIndex().directoryActivity()) ?? [:]
            do {
                try job.run(inspector:inspector,cached:cached,cachedOnly:localOnly) { path in
                    workers.addOperation {
                        guard !job.cancelled else {return}
                        let row=inspector.evaluate(path,usage:usage,activity:activity)
                        DispatchQueue.main.async {
                            guard !job.cancelled else {return}
                            self.rows.append(row)
                            self.status=(localOnly ? "已登记仓库":"扫描本地磁盘")+" · 已核查 \(self.rows.count) 个"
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
                    if !localOnly {self.preferences.set(job.registries.sorted(),forKey:"gitRegistryCache")}
                    let gaps=job.skipped>0 ? " · \(job.skipped) 处未读全":""
                    self.coverage="\(job.volumes) 个本地卷 · \(job.registries.count) 个仓库 · \(job.missing) 条失效或不可访问登记"+gaps
                    self.rows.sort{ $0.ready != $1.ready ? $0.ready : $0.path<$1.path }
                    let livePaths=Set(self.rows.map(\.path))
                    if !localOnly {self.sizes=self.sizes.filter{livePaths.contains($0.key) && $0.value.belongs(to:$0.key)}}
                    else {self.coverage="已登记的仓库 · 完整检查可发现新仓库"}
                    let batch=self.candidates
                    self.status="检查 \(self.rows.count) 个 · 符合自动条件 \(batch.count) 个"+gaps
                    if automatic && !batch.isEmpty {
                        self.perform(batch,model:model,inspector:inspector,automatic:true)
                    } else {
                        self.busy=false
                        if !automatic && !localOnly {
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

    func cleanSelected(_ model:Model,approved:Set<String>) {
        guard chosen.allSatisfy({$0.ready || approved.contains($0.path)}) else {return}
        guard !busy,!model.cleaning,!chosen.isEmpty,chosen.allSatisfy({!measuring.contains($0.path)}) else {return}
        busy=true
        model.cleaning=true
        perform(chosen,model:model,inspector:TreeInspector(host:host,cli:cli),automatic:false,approved:approved)
    }

    private func perform(_ batch:[TreeRow],model:Model,inspector:TreeInspector,automatic:Bool,approved:Set<String>=[]) {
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
                    let message=try AgentPlans.withLock {
                        if automatic {return try inspector.remove(row)}
                        return try inspector.removeReviewed(row,approved:approved)
                    }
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
                self.idleRows.removeAll {successes.contains($0.path)}
                self.idleSelected.subtract(successes)
                if !successes.isEmpty {self.idleInspected=false}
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
                    note.title="\(appTitle) · 工作树自动清理"
                    note.body=self.status
                    UNUserNotificationCenter.current().add(UNNotificationRequest(identifier:"worktrees",content:note,trigger:nil)) {_ in}
                }
            }
        }
    }

    private func save(removed:Int,automatic:Bool,delta:Int64?,messages:[String],cacheBytes:Int64?=nil) {
        let record=TreeHistory(date:Date(),automatic:automatic,checked:messages.count,removed:removed,delta:delta,messages:messages,cacheBytes:cacheBytes)
        history=Array(([record]+history).prefix(20))
        preferences.set(try? JSONEncoder().encode(history),forKey:"treeHistory")
    }
}

extension Worktrees {
    func setIdleDays(_ days:Int,model:Model) {
        guard IdlePolicy.thresholds.contains(days),!busy,!model.cleaning,measuring.isEmpty,days != idleDays else {return}
        idleDays=days
        preferences.set(days,forKey:"idleCacheDays")
        scanIdle(model)
    }

    func setIdleAutomatic(_ enabled:Bool,model:Model) {
        guard !busy,!model.cleaning,measuring.isEmpty else {return}
        idleEnabled=enabled
        preferences.set(enabled,forKey:"idleCacheEnabled")
        if enabled {scanIdle(model,automatic:true)}
    }

    func scanIdle(_ model:Model,automatic:Bool=false,quick:Bool=false) {
        guard !busy,!model.cleaning,measuring.isEmpty,!automatic || idleEnabled else {return}
        let inspector=TreeInspector(host:host,cli:cli)
        let policy=IdlePolicy(days:idleDays,inspector:inspector)
        let job=GitDiscovery()
        let cached=preferences.stringArray(forKey:"gitRegistryCache") ?? []
        let localOnly=quick && !automatic && !knownRegistries.isEmpty
        discovery=job
        busy=true
        scanning=true
        idleInspected=false
        quickIdle=localOnly
        idleScanning=true
        idleRows=[]
        idleSelected=[]
        idleStatus="正在查找工作树和最近活动…"
        if automatic {
            model.cleaning=true
            lastIdleRun=Date()
            preferences.set(lastIdleRun,forKey:"idleCacheLastRun")
        }
        queue.async {
            let workers=OperationQueue()
            workers.maxConcurrentOperationCount=3
            workers.qualityOfService = .utility
            do {
                let sessions=try SessionIndex().directoryActivity()
                let usage=Usage()
                try job.run(inspector:inspector,cached:cached,cachedOnly:localOnly) { path in
                    workers.addOperation {
                        guard !job.cancelled else {return}
                        let row=policy.review(path,usage:usage,sessions:sessions)
                        DispatchQueue.main.async {
                            guard !job.cancelled else {return}
                            self.idleRows.append(row)
                            self.idleStatus="已检查 \(self.idleRows.count) 个工作树"
                        }
                    }
                }
                if job.cancelled {workers.cancelAllOperations()}
                workers.waitUntilAllOperationsAreFinished()
                DispatchQueue.main.async {
                    self.idleScanning=false
                    self.scanning=false
                    self.discovery=nil
                    if job.cancelled {
                        self.idleStatus="已停止检查，本轮未清理"
                        self.busy=false
                        if automatic {model.cleaning=false}
                        return
                    }
                    self.idleInspected=true
                    if !localOnly {self.preferences.set(job.registries.sorted(),forKey:"gitRegistryCache")}
                    self.idleRows.sort {a,b in a.bytes==b.bytes ? a.path<b.path:a.bytes>b.bytes}
                    let batch=self.idleCandidates
                    let gaps=job.skipped==0 ? "":" · \(job.skipped) 处未读全"
                    self.idleStatus=(localOnly ? "已登记仓库 · ":"")+"已检查 \(self.idleRows.count) 个 · 可清缓存 \(batch.count) 个"+gaps
                    if automatic && !batch.isEmpty {
                        self.performIdle(batch,model:model,policy:policy,automatic:true)
                    } else {
                        self.busy=false
                        if automatic {
                            model.cleaning=false
                            self.save(removed:0,automatic:true,delta:0,messages:self.idleRows.map{$0.short+" · "+($0.reason ?? "保留")},cacheBytes:0)
                        }
                    }
                }
            } catch {
                job.cancel()
                workers.cancelAllOperations()
                DispatchQueue.main.async {
                    self.discovery=nil
                    self.scanning=false
                    self.idleScanning=false
                    self.busy=false
                    self.idleStatus="检查失败 · "+error.localizedDescription
                    if automatic {
                        model.cleaning=false
                        self.save(removed:0,automatic:true,delta:nil,messages:[self.idleStatus],cacheBytes:0)
                    }
                }
            }
        }
    }

    func cleanIdleSelected(_ model:Model) {
        guard !busy,!model.cleaning,measuring.isEmpty,!idleChosen.isEmpty else {return}
        let policy=IdlePolicy(days:idleDays,inspector:TreeInspector(host:host,cli:cli))
        busy=true
        model.cleaning=true
        performIdle(idleChosen,model:model,policy:policy,automatic:false)
    }

    private func performIdle(_ batch:[IdleRow],model:Model,policy:IdlePolicy,automatic:Bool) {
        let skipped=automatic ? idleRows.filter{!$0.ready}.map{$0.short+" · "+($0.reason ?? "保留")} : []
        queue.async {
            let before=Disk.read()?.free
            var notes=[String]()
            var removed=[String]()
            var completed=Set<String>()
            var errors=[String:String]()
            var bytes:Int64=0
            for (index,row) in batch.enumerated() {
                DispatchQueue.main.async {self.idleStatus="正在清理依赖 \(index+1) / \(batch.count) · "+row.label}
                do {
                    guard before != nil else {throw Problem("磁盘读数不可用")}
                    let paths=try AgentPlans.withLock {try policy.remove(row)}
                    removed.append(contentsOf:paths)
                    completed.insert(row.path)
                    bytes+=row.bytes
                    let types=Set(row.folders.map{($0.relative as NSString).lastPathComponent}).sorted().joined(separator:"、")
                    notes.append(row.short+" · \(paths.count) 个目录 · "+amount(row.bytes)+" · "+types)
                } catch {
                    errors[row.path]=error.localizedDescription
                    notes.append(row.short+" · "+error.localizedDescription)
                }
            }
            let after=Disk.read()?.free
            let delta=before.flatMap{a in after.map{$0-a}}
            let done=completed, issues=errors, paths=removed, nominal=bytes, messages=notes+skipped
            DispatchQueue.main.async {
                self.removedPaths=paths
                self.save(removed:done.count,automatic:automatic,delta:delta,messages:messages,cacheBytes:nominal)
                for i in self.idleRows.indices {
                    let path=self.idleRows[i].path
                    if done.contains(path) || issues[path] != nil {
                        self.idleRows[i].folders=[]
                        self.idleRows[i].reason=issues[path] ?? "缓存已清理"
                        self.sizes.removeValue(forKey:path)
                    }
                }
                self.idleSelected=[]
                self.inspected=false
                self.persistSizes()
                self.idleStatus="已清 \(paths.count) 个目录 · "+amount(nominal)+" · 磁盘净变化 "+(delta.map{amount($0,signed:true)} ?? "未知")
                self.busy=false
                model.cleaning=false
                model.tick()
                for row in batch where self.rows.contains(where:{$0.path==row.path}) {self.measure(row.path)}
                if automatic {
                    let note=UNMutableNotificationContent()
                    note.title="\(appTitle) · 闲置依赖清理"
                    note.body=self.idleStatus
                    UNUserNotificationCenter.current().add(UNNotificationRequest(identifier:"idle-caches",content:note,trigger:nil)) {_ in}
                }
            }
        }
    }
}
