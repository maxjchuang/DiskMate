import SwiftUI
import AppKit

private let minimumBytes:Int64 = 100_000_000
private let dataVolume="/System/Volumes/Data"

func covers(_ parent:String, _ path:String) -> Bool {
    path == parent || path.hasPrefix(parent+"/")
}

struct LargeItem:Identifiable {
    let path:String
    let bytes:Int64
    let directory:Bool
    let incomplete:Bool
    let protectedContents:Bool
    let inode:ino_t
    let modified:Date?
    var id:String {path}
    var name:String {(path as NSString).lastPathComponent}
    var short:String {path.hasPrefix(home+"/") ? "~"+path.dropFirst(home.count) : path}
    var target:Target?
    var lock:String?
    var selectable:Bool {target != nil && lock == nil}
}

private let commonSources = ["src","source","sources","repos","repositories","code","dev","workspace","workspaces","projects","工程","项目","源码"]
private let protectedRoots = [
    "applications","desktop","documents","pictures","movies","music","public","backups","library/cloudstorage",
    "go","sdk","esp","node_modules","icloud drive","onedrive","dropbox","google drive","doubao",
    ".ssh",".gnupg",".aws",".config",".local",".codex",".claude",".openclaw",".cursor",".vscode",
    ".trae",".trae-cn",".docker",".colima",".npm",".pnpm-store",".nvm",".pyenv",".gradle",".m2",
    ".android",".trash",".git",".gemini",".copilot",".hermes",".kube",".password-store"
]
private let protectedNames = [
    "codex","coco","openai","chatgpt","claude","anthropic","doubao","豆包","wechat","weixin","微信",
    "tencent","larkshell","feishu","飞书","com.electron.lark","telegram","whatsapp","messages","imessage",
    "chat","conversation","session","history","openclaw","cursor","trae","copilot","gemini","deepseek",
    "backup","备份","keychain","credential","password","wallet","secret","token","mobile documents","icloud",
    "onedrive","dropbox","google drive","cloudstorage","photoslibrary","private key","keyrings"
]
private let modelFolder="library/application support/google/chrome/optguideondevicemodel"

// This rule also runs immediately before trashing. An ancestor may itself be
// protected even when a leaf appears to be an ordinary archive or video.
func manualBlock(_ path:String, directory:Bool) -> String? {
    guard let base=actionRoot(path) else {return "系统或其他账户"}
    let rel=String(path.dropFirst(base.count+1)).lowercased()
    let parts=rel.split(separator:"/").map(String.init)
    guard let root=parts.first, !parts.contains(".."), !parts.contains(".") else {return "路径异常"}
    if protectedRoots.contains(where:{covers($0,rel)}) || parts.contains(where:{ commonSources.contains($0) }) {
        return "受保护目录"
    }
    if parts.contains(where:{ part in protectedNames.contains(where:{part.contains($0)}) }) {
        return "个人资料或备份"
    }
    if root == "downloads" {
        guard !directory, matches(parts.last ?? "",#"^.+\.(dmg|pkg|mpkg|xip)$"#),installerSignature(path) else {
            return "下载文件受保护"
        }
    }
    if root=="library" && rel != modelFolder {
        let caches=["cache","code cache","gpucache","cacheddata","caches","logs","temp","tmp","cachedextensionvsixs"]
        let disposable=rel.hasPrefix("library/application support/") && parts.count>=4 &&
            parts.dropFirst(3).contains(where:{caches.contains($0)}) &&
            !["google","firefox","bravesoftware","microsoft edge","arc","safari","opera","vivaldi"].contains(parts[2])
        guard disposable || rel.hasPrefix("library/caches/") || rel.hasPrefix("library/logs/") else { return "应用资料或系统管理" }
    }
    if root.hasPrefix(".") && root != ".cache" && root != ".tmp" && base==home { return "工具配置或私有数据" }
    if ["library/caches/google/chrome","library/caches/go-build","library/caches/pip","library/caches/pnpm",
        "library/caches/homebrew","library/caches/yarn",".cache/uv",".cache/pnpm",".cache/node"].contains(where:{
            covers($0,rel) || covers(rel,$0)
        }) { return "由应用或包管理器处理" }
    if parts.dropFirst(root == "downloads" ? 1 : 0).contains(where:{privateEntryName($0) != 0 || $0.hasSuffix(".app")}) { return "源码或个人文件" }
    if !pathAllowed(path) {return "源码、链接或权限限制"}
    guard let s=metadata(path),s.st_mode & S_IFMT == (directory ? S_IFDIR:S_IFREG),
          directory || s.st_nlink==1 else {return "共享文件或类型异常"}
    return nil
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
        let failures=scanLarge(root,excluding,readonly ? 0:5,minimumBytes,token,pointer) { context,name,bytes,isFolder,partial,guarded in
            guard let context,let name,let raw=String(validatingUTF8:name) else {return}
            let job=Unmanaged<ScanJob>.fromOpaque(context).takeUnretainedValue()
            var path=raw
            if raw.hasPrefix(dataVolume+"/") {
                let short=String(raw.dropFirst(dataVolume.count))
                if let a=metadata(short), let b=metadata(raw), a.st_dev==b.st_dev && a.st_ino==b.st_ino {path=short}
            }
            guard let stat=metadata(path) else {return}
            let date=Date(timeIntervalSince1970:Double(stat.st_mtimespec.tv_sec)+Double(stat.st_mtimespec.tv_nsec)/1e9)
            job.add(LargeItem(path:path,bytes:bytes,directory:isFolder != 0,incomplete:partial != 0,
                              protectedContents:guarded != 0,inode:stat.st_ino,modified:date))
        }
        mutex.lock()
        errors+=Int(failures)
        mutex.unlock()
    }
}

private func classify(_ entry:LargeItem, managed:[String:Target], usage:Usage) -> LargeItem {
    var row=entry
    if row.incomplete {row.lock="读取不完整";return row}
    if covers("/System/Volumes/VM",row.path) {row.lock="系统虚拟内存";return row}
    if let known=managed[row.path],known.action != .view {
        guard pathAllowed(row.path) else {row.lock="路径或权限异常";return row}
        row.target=known
        row.lock=usage.lock(known)
        return row
    }
    if let blocked=manualBlock(row.path,directory:row.directory) { row.lock=blocked;return row }
    if row.protectedContents {row.lock="包含受保护内容";return row}
    let owner=row.path.lowercased().hasSuffix(modelFolder) ? chromeID : ""
    let target=Target(name:row.name,hint:"手动选择",path:row.path,action:.manual,
                      icon:row.directory ? "folder":"doc",owner:owner,slow:false)
    row.target=target
    row.lock=usage.lock(target)
    return row
}

func processLarge(_ item:LargeItem) throws -> String {
    guard item.selectable,let t=item.target,t.path==item.path,let st=metadata(item.path),st.st_ino==item.inode else {
        throw Problem("文件已变化或受到保护")
    }
    if t.action == .manual,let reason=manualBlock(item.path,directory:item.directory) {
        throw Problem(reason)
    }
    let current=readTarget(t)
    guard !current.partial,current.lock==nil,current.inode==item.inode,current.modified==item.modified,
          current.size>0, current.size==item.bytes || (t.action == .npx && current.size<=item.bytes) else {
        throw Problem(current.lock ?? "扫描后内容已变化，请重新扫描")
    }
    if t.action != .manual {return try execute(t,expected:current)}
    if let reason=Usage().lock(t) {throw Problem(reason)}
    if let reason=manualBlock(item.path,directory:item.directory) {throw Problem(reason)}
    guard !catalog().contains(where:{$0.action != .view && (covers($0.path,item.path) || covers(item.path,$0.path))}),
          metadata(item.path)?.st_ino==item.inode else {throw Problem("目录已变化或应使用专用清理方法")}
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
    var chosen:[LargeItem] {items.filter{selected.contains($0.path)}}
    var nominal:Int64 {chosen.reduce(0){$0+$1.bytes}}
    func toggle(_ item:LargeItem) {
        guard item.selectable else {return}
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
    func start() {
        if running {return}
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
                if incompatible.contains(entry.path) {row.lock="缺少匹配的 pnpm"}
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
            } catch { status+=" · 快照未保存" }
        }
    }
    func clean(using model:Model) {
        guard !model.cleaning,!chosen.isEmpty else {return}
        let batch=chosen
        let total=nominal
        if running {stop()}
        model.cleaning=true
        details=nil
        status="正在复核与处理…"
        DispatchQueue.global(qos:.userInitiated).async {
            guard let before=Disk.read() else {
                DispatchQueue.main.async {model.cleaning=false; model.failure="无法读取清理前空间"; self.status="已取消处理"}
                return
            }
            var notes=[String]()
            for item in batch {
                do { notes.append(item.name+" · "+(try processLarge(item))) }
                catch {notes.append(item.name+" · "+error.localizedDescription)}
            }
            let result=Report(before:before.free,after:Disk.read()?.free,nominal:total,notes:notes)
            DispatchQueue.main.async {
                model.cleaning=false
                model.report=result
                model.tick()
                self.selected=[]
                self.items.removeAll{row in batch.contains{covers($0.path,row.path) || covers(row.path,$0.path)}}
                self.status="已处理选择 · 请重新扫描以刷新受影响的目录"
                model.scan()
            }
        }
    }
}
