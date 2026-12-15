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
    @Published private(set) var roots:[String]
    @Published private(set) var host:String
    @Published private(set) var enabled:Bool
    @Published private(set) var rows:[TreeRow]=[]
    @Published private(set) var busy=false
    @Published private(set) var inspected=false
    @Published private(set) var history:[TreeHistory]
    @Published private(set) var removedPaths=[String]()
    @Published var selected=Set<String>()
    @Published var status="检查已合入的 MR 和本地改动"
    private let preferences:UserDefaults
    private var lastRun:Date
    private let queue=DispatchQueue(label:"YuLiang.Worktrees",qos:.utility)
    private let cli:String?
    var candidates:[TreeRow] {rows.filter{$0.ready}}
    var chosen:[TreeRow] {rows.filter{$0.ready && selected.contains($0.path)}}
    var configured:Bool {!roots.isEmpty && !host.isEmpty && cli != nil}
    var nextRun:Date {lastRun.addingTimeInterval(86400)}

    init(preferences:UserDefaults = .standard,cli:String?=TreeInspector.findCLI()) {
        self.preferences=preferences
        self.cli=cli
        roots=preferences.stringArray(forKey:"treeRoots") ?? [home+"/.codex/worktrees"]
        host=preferences.string(forKey:"treeHost") ?? ""
        enabled=preferences.bool(forKey:"treeAutomatic")
        lastRun=preferences.object(forKey:"treeLastRun") as? Date ?? .distantPast
        history=preferences.data(forKey:"treeHistory").flatMap{try? JSONDecoder().decode([TreeHistory].self,from:$0)} ?? []
    }

    func configure(_ paths:[String],host:String) {
        guard !busy else {return}
        let newRoots=Array(Set(paths)).sorted()
        guard self.host != host || roots.sorted() != newRoots else {return}
        enabled=false
        preferences.set(false,forKey:"treeAutomatic")
        roots=newRoots
        self.host=host
        preferences.set(roots,forKey:"treeRoots")
        preferences.set(host,forKey:"treeHost")
        rows=[]
        selected=[]
        inspected=false
        status="范围已更新，自动清理已关闭"
    }

    func setAutomatic(_ value:Bool, model:Model) {
        guard !busy, !model.cleaning, !value || configured else {return}
        enabled=value
        preferences.set(value,forKey:"treeAutomatic")
        if value {scan(model,automatic:true)}
    }

    func runIfDue(_ model:Model) {
        guard enabled, configured, !busy, !model.cleaning, !model.scanning,
              !NSApp.isActive, Date()>=nextRun else {return}
        scan(model,automatic:true)
    }

    func scan(_ model:Model, automatic:Bool=false) {
        guard !busy,!model.cleaning, !automatic || enabled else {return}
        guard configured else {
            status=cli==nil ? "找不到 Codebase CLI，请安装并登录后重新启动应用" : "请先设置 Codebase 主机和工作树目录"
            return
        }
        let inspector=TreeInspector(roots:roots,host:host,cli:cli)
        busy=true
        if automatic {
            model.cleaning=true
            lastRun=Date()
            preferences.set(lastRun,forKey:"treeLastRun")
        }
        rows=[]
        selected=[]
        status="正在查找工作树…"
        queue.async {
            do {
                let paths=try inspector.discover()
                let usage=Usage()
                let workers=OperationQueue()
                workers.maxConcurrentOperationCount=3
                workers.qualityOfService = .utility
                for path in paths {
                    workers.addOperation {
                        let row=inspector.evaluate(path,usage:usage)
                        DispatchQueue.main.async {
                            self.rows.append(row)
                            self.status="正在核查 \(self.rows.count) / \(paths.count)"
                        }
                    }
                }
                workers.waitUntilAllOperationsAreFinished()
                DispatchQueue.main.async {
                    self.inspected=true
                    self.rows.sort{ $0.ready != $1.ready ? $0.ready : $0.path<$1.path }
                    let batch=self.candidates
                    self.status="检查 \(self.rows.count) 个 · 可清理 \(batch.count) 个"
                    if automatic && !batch.isEmpty {
                        self.perform(batch,model:model,inspector:inspector,automatic:true)
                    } else {
                        self.busy=false
                        if automatic {
                            model.cleaning=false
                            self.save(removed:0,automatic:true,delta:0,messages:self.rows.map{$0.label+" · "+($0.reason ?? "保留")})
                        }
                    }
                }
            } catch {
                DispatchQueue.main.async {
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
        guard !busy,!model.cleaning,!chosen.isEmpty else {return}
        busy=true
        model.cleaning=true
        perform(chosen,model:model,inspector:TreeInspector(roots:roots,host:host,cli:cli),automatic:false)
    }

    private func perform(_ batch:[TreeRow],model:Model,inspector:TreeInspector,automatic:Bool) {
        let skipped=automatic ? rows.filter{!$0.ready}.map{$0.label+" · "+($0.reason ?? "保留")} : []
        queue.async {
            let before=Disk.read()?.free
            var notes=[String]()
            var removed=[String]()
            var failures=[String:String]()
            for (index,row) in batch.enumerated() {
                DispatchQueue.main.async {self.status="复核与清理 \(index+1) / \(batch.count) · "+row.label}
                let prefix=row.label+" · MR #\(row.proof?.number ?? 0) · "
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
