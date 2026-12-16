import SwiftUI
import AppKit

let minimumBytes:Int64 = 100_000_000
private let dataVolume="/System/Volumes/Data"

func covers(_ parent:String, _ path:String) -> Bool {
    path == parent || path.hasPrefix(parent+"/")
}

enum Protection:String {
    case ordinary="按需复核"
    case sensitive="需谨慎"
    case system="仅查看"
}

struct LargeItem:Identifiable {
    init(path:String,bytes:Int64,directory:Bool,incomplete:Bool,protectedContents:Bool,inode:ino_t,modified:Date?) {
        self.path=path; self.bytes=bytes; self.directory=directory; self.incomplete=incomplete
        self.protectedContents=protectedContents; self.inode=inode; self.modified=modified
    }
    let path:String
    let bytes:Int64
    let directory:Bool
    let incomplete:Bool
    let protectedContents:Bool
    let inode:ino_t
    let modified:Date?
    var latestWrite:Date?
    var estimated=false
    var idleBusy:Bool?
    func idle(_ links:FolderLinks?) -> Int? {
        LargeIdle.days(path:path,write:latestWrite ?? modified,links:links,busy:idleBusy,partial:incomplete)
    }
    var id:String {path}
    var name:String {(path as NSString).lastPathComponent}
    var short:String {path.hasPrefix(home+"/") ? "~"+path.dropFirst(home.count) : path}
    var target:Target?
    var lock:String?
    var level:Protection = .system
    var selectable:Bool {level != .system && target != nil && lock==nil && !incomplete && bytes>=minimumBytes}
    var warning:String {
        if path.contains("/.codex/worktrees/") || path.hasSuffix("/.codex/worktrees") {
            return "工作树可能含未提交的改动。移到废纸篓后，Git 仍可能保留工作树登记。"
        }
        if path.localizedCaseInsensitiveContains("projects") || path.contains("/.git") {
            return "项目可能包含未提交的代码、未跟踪文件及本地配置。"
        }
        return "可能包含个人资料、聊天记录或应用数据。同步文件的移除还可能影响其他设备。"
    }
}

private let protectedRoots = [
    "applications","desktop","documents","pictures","movies","music","public","projects",
    "go","sdk","esp","node_modules","icloud drive","onedrive","dropbox","google drive","doubao",
    ".codex",".claude",".openclaw",".cursor",".vscode",".trae",".trae-cn",".docker",".colima",
    ".npm",".pnpm-store",".nvm",".pyenv",".gradle",".m2",".android",".git",".gemini",".copilot",".hermes"
]
private let sensitiveNames = [
    "codex","coco","openai","chatgpt","claude","anthropic","doubao","豆包","wechat","weixin","微信",
    "tencent","larkshell","feishu","飞书","com.electron.lark","telegram","whatsapp","messages","imessage",
    "chat","conversation","session","history","openclaw","cursor","trae","copilot","gemini","deepseek",
    "mobile documents","icloud","onedrive","dropbox","google drive","cloudstorage","photoslibrary"
]
private let restrictedAreas = [
    "library/application support/larkshell","library/caches/larkshell",
    ".trash",".ssh",".gnupg",".aws",".kube",".password-store","library/keychains",
    "library/application support/yuliang","library/preferences","library/launchagents",
    "library/developer/coresimulator","library/pnpm/store",".pnpm-store",".npm/_npx",".npm/_cacache",
    "library/caches/go-build","library/caches/pip","library/caches/homebrew","library/caches/pnpm",
    "library/caches/yarn",".cache/uv",".cache/pnpm",".cache/node"
]
private let modelFolder="library/application support/google/chrome/optguideondevicemodel"

func currentDate(_ info:stat) -> Date {
    Date(timeIntervalSince1970:Double(info.st_mtimespec.tv_sec)+Double(info.st_mtimespec.tv_nsec)/1e9)
}

// The manual Trash route never overrides managed cleaners or dedicated data stores.
private func manualPolicy(_ item:LargeItem) -> (Protection,String?) {
    let path=item.path
    if covers("/System/Volumes/VM",path) {return (.system,"系统虚拟内存")}
    guard let base=actionRoot(path) else {return (.system,"系统或其他账户")}
    let relative=String(path.dropFirst(base.count+1)).lowercased()
    let parts=relative.split(separator:"/").map(String.init)
    guard let root=parts.first, !parts.contains("."), !parts.contains(".."),
          !parts.contains(where:{$0.hasSuffix(".app") || $0.hasSuffix(".kext") || $0.hasSuffix(".systemextension")})
    else {return (.system,"应用本体或路径异常")}
    if ["library","library/application support","library/containers","library/group containers",
        "library/caches","library/logs","applications"].contains(relative) {
        return (.system,"系统管理目录")
    }
    if relative==".codex" || covers(".codex/sessions",relative) || covers(".codex/archived_sessions",relative) ||
       (root==".codex" && (relative.contains(".sqlite") || relative.hasPrefix(".codex/history-repair-"))) {
        return (.system,"由 Codex 管理")
    }
    if restrictedAreas.contains(where:{covers($0,relative) || covers(relative,$0)}) {
        return (.system,"凭据或专用工具管理")
    }
    guard pathAllowed(path,allowProject:true),let st=metadata(path),
          st.st_mode & S_IFMT == (item.directory ? S_IFDIR:S_IFREG),
          item.directory || st.st_nlink==1 else {return (.system,"链接或权限限制")}
    let sensitive = protectedRoots.contains(where:{covers($0,relative)}) ||
        parts.contains(where:{part in sensitiveNames.contains(where:{part.contains($0)})}) ||
        parts.contains(where:{["src","source","sources","repos","repositories","code","dev","workspace","workspaces","projects","工程","项目","源码"].contains($0)})
    if sensitive || !pathAllowed(path) {return (.sensitive,nil)}
    if item.directory && (relative=="downloads" || relative=="backups" ||
        [".git",".hg",".svn","package.json","go.mod","Cargo.toml","Package.swift","pyproject.toml"].contains(where:{
            metadata(path+"/"+$0) != nil
        })) {return (.sensitive,nil)}
    let cache = relative.hasPrefix("library/caches/") || relative.hasPrefix(".cache/") ||
        relative.hasPrefix("library/logs/") || relative==modelFolder
    let backup = root=="backups" || parts.last?.hasSuffix(".bak")==true || parts.last?.hasSuffix(".old")==true
    if (root=="library" || root.hasPrefix(".")) && !cache && !backup {return (.sensitive,nil)}
    if !item.directory && privateEntryName(item.name) != 0 && root != "downloads" && !cache && !backup {
        return (.sensitive,nil)
    }
    if item.protectedContents && !backup && root != "downloads" && !cache {return (.sensitive,nil)}
    if parts.contains(where:{[".git",".svn",".hg",".jj","node_modules"].contains($0)}) {return (.sensitive,nil)}
    return (.ordinary,nil)
}

private final class ScanJob {
    let token=newScanToken()!
    let queue=OperationQueue()
    var pending=[LargeItem]()
    var errors=0
    private let mutex=NSLock()
    init() {
        queue.maxConcurrentOperationCount=4
        queue.qualityOfService = .utility
    }
    deinit {freeScanToken(token)}
    func stop() {stopScan(token); queue.cancelAllOperations()}
    func add(_ row:LargeItem) {
        mutex.lock()
        pending.append(row)
        mutex.unlock()
    }
    func take() -> ([LargeItem],Int) {
        mutex.lock()
        defer {mutex.unlock()}
        let result=pending
        pending=[]
        return (result,errors)
    }
    func crawl(_ root:String, excluding:String?=nil) {
        let pointer=Unmanaged.passUnretained(self).toOpaque()
        let readonly=protectedRoots.contains{ root.lowercased()==home.lowercased()+"/"+$0 } ||
            [home+"/Projects",home+"/.codex",home+"/Documents","/System/Volumes/VM"].contains(root)
        let failures=scanLarge(root,excluding,readonly ? 0:5,minimumBytes,token,pointer) { context,name,bytes,isFolder,partial,guarded,latest in
            guard let context,let name,let raw=String(validatingUTF8:name) else {return}
            let job=Unmanaged<ScanJob>.fromOpaque(context).takeUnretainedValue()
            var path=raw
            if raw.hasPrefix(dataVolume+"/") {
                let short=String(raw.dropFirst(dataVolume.count))
                if let a=metadata(short), let b=metadata(raw), a.st_dev==b.st_dev && a.st_ino==b.st_ino {path=short}
            }
            guard let stat=metadata(path) else {return}
            let date=Date(timeIntervalSince1970:Double(stat.st_mtimespec.tv_sec)+Double(stat.st_mtimespec.tv_nsec)/1e9)
            var row=LargeItem(path:path,bytes:bytes,directory:isFolder != 0,incomplete:partial != 0,
                              protectedContents:guarded != 0,inode:stat.st_ino,modified:date)
            row.latestWrite=max(date,Date(timeIntervalSince1970:Double(latest)))
            job.add(row)
        }
        mutex.lock()
        errors+=Int(failures)
        mutex.unlock()
    }
}

func classify(_ entry:LargeItem, managed:[String:Target], usage:Usage) -> LargeItem {
    var row=entry
    row.idleBusy=usage.valid ? usage.contains(entry.path):nil
    row.target=nil
    row.lock=nil
    row.level = .system
    if row.incomplete {row.lock="读取不完整";return row}
    if let known=managed[row.path],known.action != .view {
        guard pathAllowed(row.path) else {row.lock="路径或权限异常";return row}
        row.target=known
        row.level = known.action == .simulator ? .sensitive : .ordinary
    } else {
        let (level,reason)=manualPolicy(row)
        row.level=level
        row.lock=reason
        guard level != .system else {return row}
        let owner=row.path.lowercased().hasSuffix(modelFolder) ? chromeID : ""
        row.target=Target(name:row.name,hint:"手动选择",path:row.path,action:.manual,
                          icon:row.directory ? "folder":"doc",owner:owner,slow:false)
    }
    if let target=row.target,let reason=usage.lock(target) {
        row.level = .system
        row.lock=reason
    }
    return row
}

private func checkIdentity(_ item:LargeItem) throws {
    guard let info=metadata(item.path),info.st_ino==item.inode,currentDate(info)==item.modified,
          info.st_mode & S_IFMT == (item.directory ? S_IFDIR:S_IFREG),
          pathAllowed(item.path,allowProject:item.target?.action == .manual) else {
        throw Problem("路径、文件或权限已变化，请重新扫描")
    }
}

func processLarge(_ item:LargeItem) throws -> String {
    guard item.selectable, !item.incomplete,let t=item.target,t.path==item.path else {
        throw Problem("此项当前不可处理或无法完整读取")
    }
    try checkIdentity(item)
    if t.action != .manual {
        let current=readTarget(t)
        guard !current.partial,current.lock==nil,current.inode==item.inode,current.modified==item.modified,
              current.size>0, current.size==item.bytes || (t.action == .npx && current.size<=item.bytes) else {
            throw Problem(current.lock ?? "扫描后内容已变化，请重新扫描")
        }
        return try execute(t,expected:current)
    }
    let (level,reason)=manualPolicy(item)
    guard level != .system,item.level==level else {throw Problem(reason ?? "保护级别已变化，请重新扫描")}
    if let reason=Usage().lock(t) {throw Problem(reason)}
    let measured=measureTree(item.path,level == .ordinary ? 5:0)
    guard measured.incomplete==0,measured.bytes>0,measured.bytes==item.bytes else {
        throw Problem("大小或访问权限已变化，请重新扫描")
    }
    let fresh=classify(LargeItem(path:item.path,bytes:item.bytes,directory:item.directory,incomplete:false,
                                 protectedContents:item.protectedContents || measured.protectedTree != 0,inode:item.inode,modified:item.modified),
                       managed:Dictionary(uniqueKeysWithValues:catalog().map{($0.path,$0)}),usage:Usage())
    guard fresh.selectable, fresh.level==level, fresh.target==t else {
        throw Problem(fresh.lock ?? "清理方式或保护级别已变化，请重新扫描")
    }
    try checkIdentity(item)
    try fm.trashItem(at:URL(fileURLWithPath:item.path),resultingItemURL:nil)
    return "已移入废纸篓"
}

final class LargeBrowser:ObservableObject {
    @Published var items=[LargeItem]()
    @Published var selected=Set<String>()
    @Published var running=false
    @Published var status="扫描启动磁盘，列出至少 100 MB 的文件和目录"
    @Published var previous=[String:Int64]()
    @Published var details:LargeItem?
    private var job:ScanJob?
    private var timer:Timer?
    private var plan=[String:Target]()
    private var incompatible=Set<String>()
    private var usage:Usage?
    private var seen=Set<String>()
    private var started=Date()
    private let storage=fm.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("YuLiang/Large.json")
    @Published private(set) var checking=false
    private var checkID=UUID()
    var chosen:[LargeItem] {items.filter{$0.selectable && selected.contains($0.path)}}
    var nominal:Int64 {chosen.reduce(0){$0+$1.bytes}}
    func refreshUsage() {
        guard !checking else {return}
        let token=UUID()
        checkID=token
        checking=true
        let snapshot=items
        DispatchQueue.global(qos:.userInitiated).async {
            let active=Usage()
            let changes=snapshot.compactMap { row -> (String,Protection,String?)? in
                guard let target=row.target,row.lock != "缺少匹配的 pnpm" else {return nil}
                let reason=active.lock(target)
                if let reason {return (row.id,.system,reason)}
                if target.action == .manual {
                    let (level,why)=manualPolicy(row)
                    return (row.id,level,why)
                }
                return (row.id,target.action == .simulator ? .sensitive:.ordinary,nil)
            }
            let lookup=Dictionary(uniqueKeysWithValues:changes.map{($0.0,($0.1,$0.2))})
            DispatchQueue.main.async {
                guard self.checkID==token else {return}
                self.checking=false
                self.usage=active
                self.items=self.items.map { item in
                    var row=item
                    row.idleBusy=active.valid ? active.contains(row.path):nil
                    guard let (level,reason)=lookup[item.id] else {return row}
                    if row.level != level || reason != nil {self.selected.remove(row.path)}
                    row.level=level
                    row.lock=reason
                    return row
                }
                self.selected=Set(self.chosen.map(\.id))
                if let old=self.details {self.details=self.items.first{$0.id==old.id} ?? old.forInspection()}
            }
        }
    }

    func clearSelection() {
        checkID=UUID()
        checking=false
        selected=[]
    }
    func toggle(_ item:LargeItem) {
        guard items.contains(where:{$0.path==item.path && $0.inode==item.inode && $0.selectable}) else {return}
        if selected.remove(item.path) != nil {return}
        selected=selected.filter{!covers(item.path,$0) && !covers($0,item.path)}
        selected.insert(item.path)
    }
    func stop() {
        job?.stop()
        job=nil
        timer?.invalidate()
        running=false
        status="扫描已停止 · 保留当前 \(items.count) 项"
    }
    // Reopen the last complete inventory without prior selections. Identity and
    // occupancy are sampled again, and the selected tree is measured before use.
    func openLastScan() {
        guard !running,items.isEmpty else {return}
        guard let data=try? Data(contentsOf:storage),
              let sizes=try? JSONDecoder().decode([String:Int64].self,from:data),!sizes.isEmpty else {
            start()
            return
        }
        let task=ScanJob()
        job=task
        running=true
        status="正在核对上次扫描的路径和占用…"
        let stamp=metadata(storage.path).map{currentDate($0).formatted(date:.abbreviated,time:.shortened)} ?? ""
        DispatchQueue.global(qos:.userInitiated).async {
            let targets=Dictionary(uniqueKeysWithValues:catalog().map{($0.path,$0)})
            let active=Usage()
            var restored=[LargeItem]()
            let dates=LargeIdle.dates(sizes)
            for (path,size) in sizes {
                guard path.hasPrefix("/"),size>=minimumBytes,!path.contains("\0"),
                      let st=metadata(path), [S_IFDIR,S_IFREG].contains(st.st_mode & S_IFMT) else {continue}
                let directory=st.st_mode & S_IFMT == S_IFDIR
                let record=LargeItem(path:path,bytes:directory ? size:st.st_blocks*512,directory:directory,
                                     incomplete:false,protectedContents:directory || privateEntryName((path as NSString).lastPathComponent) != 0,
                                     inode:st.st_ino,modified:currentDate(st))
                var row=classify(record,managed:targets,usage:active)
                if let t=row.target,case .pnpm(let version)=t.action,(try? pnpmCommand(t,version))==nil {
                    row.level = .system
                    row.lock="缺少匹配的 pnpm"
                }
                row.latestWrite=dates[path]
                row.estimated=directory
                restored.append(row)
            }
            let sorted=restored.sorted{$0.bytes==$1.bytes ? $0.path<$1.path : $0.bytes>$1.bytes}
            DispatchQueue.main.async {
                guard self.job===task else {return}
                self.job=nil
                self.running=false
                self.items=sorted
                self.previous=sizes
                self.status="上次扫描 · "+stamp
            }
        }
    }
    func start() {
        if running {return}
        clearSelection()
        let task=ScanJob()
        job=task
        started=Date()
        selected=[]
        details=nil
        seen=[]
        items=[]
        usage=nil
        running=true
        status="正在检查占用和磁盘目录…"
        if let data=try? Data(contentsOf:storage), let sizes=try? JSONDecoder().decode([String:Int64].self,from:data) {
            previous=sizes
        }
        DispatchQueue.global(qos:.userInitiated).async {
            let targets=Dictionary(uniqueKeysWithValues:catalog().map{($0.path,$0)})
            let active=Usage()
            let unsupported=Set(targets.values.compactMap { target -> String? in
                guard case .pnpm(let version)=target.action else { return nil }
                return (try? pnpmCommand(target,version)) == nil ? target.path:nil
            })
            let order=["Downloads","Library",".npm",".cache","Movies","Desktop","Pictures","Documents",".codex","Projects"]
            let roots=children(home).sorted{(order.firstIndex(of:$0) ?? 6)<(order.firstIndex(of:$1) ?? 6)}
            DispatchQueue.main.async {
                guard self.job===task else {return}
                self.plan=targets
                self.incompatible=unsupported
                self.usage=active
                task.queue.addOperation { task.crawl("/System/Volumes/VM") }
                task.queue.addOperation { task.crawl("/",excluding:home) }
                // Scan only data-volume entries that have no equivalent at the logical root.
                for name in children(dataVolume) where !["Users","Volumes","home","mnt"].contains(name) {
                    let physical=dataVolume+"/"+name
                    guard let a=metadata(physical),a.st_dev==metadata(dataVolume)?.st_dev else {continue}
                    if let b=metadata("/"+name),a.st_ino==b.st_ino && a.st_dev==b.st_dev {continue}
                    if ["System","Library","Applications","private","usr","opt"].contains(name) {continue}
                    task.queue.addOperation { task.crawl(physical) }
                }
                for name in roots {
                    task.queue.addOperation { task.crawl(home+"/"+name) }
                }
                self.timer=Timer.scheduledTimer(withTimeInterval:0.45,repeats:true){[weak self] _ in self?.drain()}
            }
        }
    }
    private func drain() {
        guard let task=job,let usage else {return}
        let complete=task.queue.operationCount==0
        let (rows,errors)=task.take()
        if !rows.isEmpty {
            let new=rows.filter{seen.insert($0.id).inserted}.map{entry in
                var row=classify(entry,managed:plan,usage:usage)
                if incompatible.contains(entry.path) {row.level = .system;row.lock="缺少匹配的 pnpm"}
                return row
            }
            items=(items+new).sorted{$0.bytes==$1.bytes ? $0.path<$1.path : $0.bytes>$1.bytes}
        }
        let seconds=Int(Date().timeIntervalSince(started))
        let elapsed=seconds<60 ? "\(seconds) 秒" : "\(seconds/60) 分 \(seconds%60) 秒"
        status=(complete ? "扫描完成":"扫描中")+" · \(items.count) 项 · "+elapsed+(errors>0 ? " · \(errors) 处未读全":"")
        if complete {
            timer?.invalidate()
            job=nil
            running=false
            let sizes=Dictionary(uniqueKeysWithValues:items.filter{!$0.incomplete}.map{($0.path,$0.bytes)})
            do {
                try fm.createDirectory(at:storage.deletingLastPathComponent(),withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
                try JSONEncoder().encode(sizes).write(to:storage,options:.atomic)
                let dates=Dictionary(uniqueKeysWithValues:items.compactMap{row in
                    row.latestWrite.map{(row.path,$0)}
                })
                try JSONEncoder().encode(dates).write(to:Agent.support.appendingPathComponent("LargeDates.json"),options:.atomic)
            } catch { status+=" · 快照未保存" }
        }
    }
    func clean(using model:Model,idleDays:Int=0) {
        guard !model.cleaning,!checking,!chosen.isEmpty else {return}
        let batch=chosen
        let total=nominal
        if running {stop()}
        clearSelection()
        model.cleaning=true
        details=nil
        status="正在复核与处理…"
        DispatchQueue.global(qos:.userInitiated).async {
            guard let before=Disk.read() else {
                DispatchQueue.main.async {model.cleaning=false; model.failure="无法读取清理前空间"; self.status="已取消处理"}
                return
            }
            var notes=[String]()
            var completed=Set<String>()
            for item in batch {
                do { notes.append(item.name+" · "+(try AgentPlans.withLock {
                    if idleDays>0 {try LargeIdle.verify(item,minimum:idleDays)}
                    return try processLarge(item)
                })); completed.insert(item.path) }
                catch {notes.append(item.name+" · "+error.localizedDescription)}
            }
            let done=completed
            let result=Report(before:before.free,after:Disk.read()?.free,nominal:total,notes:notes)
            DispatchQueue.main.async {
                model.cleaning=false
                model.report=result
                model.tick()
                self.selected=[]
                self.items.removeAll{row in done.contains{covers($0,row.path) || covers(row.path,$0)}}
                self.status="已处理选择 · 请重新扫描以刷新受影响的目录"
                model.scan()
            }
        }
    }
}

extension LargeBrowser {
    // Never allow a selection to follow changed content or a replacement inode.
    func reconcile(_ report:FolderReport) {
        guard !running else {return}
        let parent=report.parent.row
        let fresh=[parent]+report.children.map(\.row)
        let index=Dictionary(fresh.map{($0.path,$0)},uniquingKeysWith:{a,_ in a})
        var retained=[LargeItem]()
        var visited=Set<String>()
        for old in items {
            guard let row=index[old.id] else {
                if parent.directory && LargeLookup.direct(old.path,in:parent.path) {continue}
                retained.append(old)
                continue
            }
            visited.insert(row.id)
            if row.bytes != old.bytes || row.inode != old.inode || row.modified != old.modified ||
               row.level != old.level || row.target != old.target || !row.selectable || old.incomplete {
                selected.remove(old.id)
            }
            if row.bytes>=minimumBytes {retained.append(row)}
        }
        retained+=fresh.filter{$0.bytes>=minimumBytes && !visited.contains($0.id)}
        items=retained.sorted{$0.bytes==$1.bytes ? $0.path<$1.path:$0.bytes>$1.bytes}
        selected=Set(chosen.map(\.id))
        if let d=details,let current=index[d.id] {
            details=items.first{$0.id==d.id} ?? current.forInspection()
        }
    }
}

extension LargeItem {
    func forInspection() -> LargeItem {
        var row=self
        row.target=nil
        row.level = .system
        row.lock=lock ?? (bytes<minimumBytes ? "小于 100 MB · 只读":"仅供查看")
        return row
    }
}

enum LargeIdle {
    static func days(path:String,write:Date?,links:FolderLinks?,busy:Bool?,partial:Bool)->Int? {
        days(path:path,write:write,sessions:links?.sessions(path),busy:busy,partial:partial)
    }
    static func days(path:String,write:Date?,sessions:[FolderSession]?,busy:Bool?,partial:Bool,now:Date=Date())->Int? {
        guard busy==false,!partial,var latest=write,latest.timeIntervalSince1970>0 else {return nil}
        if FolderLinks.relevant(path) {
            guard let sessions,!sessions.isEmpty,!sessions.contains(where:{$0.active != false || $0.pinned}) else {return nil}
            for item in sessions {latest=max(latest,item.date)}
        }
        return max(0,Int(now.timeIntervalSince(latest)/86400))
    }
    // Old snapshots contain only large entries. Propagate their current
    // modification times upwards, then verify all descendants before removal.
    static func dates(_ sizes:[String:Int64])->[String:Date] {
        let saved=(try? Agent.snapshot("LargeDates.json",[String:Date].self)) ?? [:]
        var result=[String:Date]()
        for key in sizes.keys {
            guard let st=metadata(key),[S_IFREG,S_IFDIR].contains(st.st_mode & S_IFMT) else {continue}
            let date=max(currentDate(st),saved[key] ?? .distantPast)
            var path=key
            while path.hasPrefix("/") && path != "/" {
                if sizes[path] != nil {result[path]=max(date,result[path] ?? .distantPast)}
                path=(path as NSString).deletingLastPathComponent
            }
        }
        return result
    }
    static func verify(_ item:LargeItem,minimum:Int) throws {
        try checkIdentity(item)
        let links=FolderLinks.relevant(item.path) ? try SessionIndex().folderSessions(titles:false):nil
        let m=measureTree(item.path,Int32(InspectWorkspace))
        let usage=Usage()
        let latest=max(item.modified ?? .distantPast,Date(timeIntervalSince1970:Double(m.latestWrite)))
        guard let n=days(path:item.path,write:latest,links:links,busy:usage.valid ? usage.contains(item.path):nil,
                         partial:m.incomplete != 0),n>=minimum else {
            throw Problem("存在近期活动或无法核实闲置时间，已跳过")
        }
    }
}
