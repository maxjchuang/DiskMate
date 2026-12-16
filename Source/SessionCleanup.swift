import SwiftUI

// Only speak to a bundled local Codex server. Never edit a rollout or a Codex
// database directly. A separate instance is started only for a confirmed batch.
final class SessionServer {
    static let executable:String? = {
        for app in ["ChatGPT","Codex"] {
            let path="/Applications/\(app).app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"
            if fm.isExecutableFile(atPath:path) {return path}
        }
        return nil
    }()
    private let process=Process()
    private let input=Pipe()
    private let output=Pipe()
    private var pending=Data()
    private var sequence=0
    private let root:URL

    init(root:URL) throws {
        guard let exe=Self.executable, root.resolvingSymlinksInPath().path==root.path else {
            throw Problem("找不到兼容的本机 Codex 服务")
        }
        self.root=root
        process.executableURL=URL(fileURLWithPath:exe)
        process.arguments=["app-server","--stdio"]
        process.environment=["HOME":home,"CODEX_HOME":root.path,"USER":NSUserName(),"LANG":"en_US.UTF-8","PATH":"/usr/bin:/bin:/usr/sbin:/sbin"]
        process.currentDirectoryURL=URL(fileURLWithPath:"/private/tmp")
        process.standardInput=input
        process.standardOutput=output
        process.standardError=FileHandle.nullDevice
        try process.run()
        do {
            let info=try call("initialize",["clientInfo":["name":appTitle.lowercased(),"version":appVersion],
                                            "capabilities":["experimentalApi":true]])
            guard info["codexHome"] as? String == root.path else {throw Problem("Codex 数据目录不匹配")}
            try send(["method":"initialized","params":[String:String]()])
        } catch {close();throw error}
    }
    func close() {
        try? input.fileHandleForWriting.close()
        let child=process
        DispatchQueue.global().asyncAfter(deadline:.now()+3) {if child.isRunning {child.terminate()}}
    }
    private func send(_ object:[String:Any]) throws {
        guard process.isRunning else {throw Problem("Codex 服务已退出")}
        var data=try JSONSerialization.data(withJSONObject:object)
        data.append(10)
        try input.fileHandleForWriting.write(contentsOf:data)
    }
    private func call(_ method:String,_ params:[String:Any]) throws -> [String:Any] {
        sequence+=1
        let child=process
        let timeout=DispatchWorkItem {if child.isRunning {child.terminate()}}
        DispatchQueue.global().asyncAfter(deadline:.now()+25,execute:timeout)
        defer {timeout.cancel()}
        try send(["id":sequence,"method":method,"params":params])
        while true {
            if let end=pending.firstIndex(of:10) {
                let line=pending.prefix(upTo:end)
                pending.removeSubrange(...end)
                guard let response=try JSONSerialization.jsonObject(with:line) as? [String:Any],
                      response["id"] as? Int == sequence else {continue}
                guard let result=response["result"] as? [String:Any] else {
                    throw Problem("Codex 未完成请求，请刷新会话状态")
                }
                return result
            }
            let chunk=output.fileHandleForReading.availableData
            guard !chunk.isEmpty,pending.count+chunk.count<8*1024*1024 else {
                throw Problem("Codex 响应中断，请刷新后核实结果")
            }
            pending.append(chunk)
        }
    }
    func verify(_ row:SessionItem) throws {
        let result=try call("thread/read",["threadId":row.id,"includeTurns":false])
        guard let thread=result["thread"] as? [String:Any],
              thread["id"] as? String==row.id,
              let path=thread["path"] as? String,
              path==row.path || path+".zst"==row.path,
              let stamp=thread["updatedAt"] as? Int64,stamp<=row.last,
              let state=thread["status"] as? [String:Any],let kind=state["type"] as? String,
              ["notLoaded","idle"].contains(kind) else {throw Problem("会话状态或日志位置变化，已跳过")}
    }
    func delete(_ row:SessionItem) throws {
        guard row.part == .conversation,row.children==0,row.lock==nil,row.days>=7 else {throw Problem("会话受保护")}
        _=try call("thread/delete",["threadId":row.id])
        let path=row.path.hasSuffix(".zst") ? String(row.path.dropLast(4)):row.path
        for file in [path,path+".zst"] {
            guard metadata(file)==nil,errno==ENOENT else {throw Problem("Codex 已响应，日志移除尚未核实")}
        }
    }
}

func cleanSession(_ row:SessionItem,days:Int,index:SessionIndex,server:SessionServer?,acceptRepositoryRisk:Bool=false) throws -> String {
    guard !row.repositoryRisk || acceptRepositoryRisk else {throw Problem("需人工确认仓库风险")}
    guard row.days>=max(7,days),row.lock==nil else {throw Problem("未达到闲置时间或受保护")}
    if row.part == .conversation {
        guard row.children==0,let server else {throw Problem("无法安全删除会话")}
        try server.verify(row)
    }
    let latest=try index.scan(only:row)
    guard let checked=latest.rows.first(where:{$0.id==row.id && $0.part==row.part}),checked==row,
          checked.lock==nil,checked.days>=max(7,days) else {throw Problem("内容、关联任务或占用已变化，已跳过")}
    let usage=Usage()
    guard usage.valid,!usage.contains(row.path),let info=metadata(row.path),
          info.st_ino==row.inode,URL(fileURLWithPath:row.path).resolvingSymlinksInPath().path==row.path else {
        throw Problem("文件在用或路径发生变化")
    }
    switch row.part {
    case .scratch:
        guard row.path==row.cwd+"/work",!usage.contains(row.cwd),info.st_mode & S_IFMT == S_IFDIR else {
            throw Problem("工作目录被占用")
        }
        try fm.trashItem(at:URL(fileURLWithPath:row.path),resultingItemURL:nil)
        return "工作文件已移入废纸篓"
    case .conversation:
        guard let server,!usage.contains(index.root.path+"/thread-writer-locks/"+row.id+".lock") else {
            throw Problem("会话已重新打开")
        }
        try server.delete(row)
        return "已通过 Codex 删除会话"
    }
}

final class Sessions:ObservableObject {
    @Published var inventory=SessionInventory()
    @Published var busy=false
    @Published var loaded=false
    @Published var status="正在读取会话索引…"
    @Published var part:SessionPart = .scratch {didSet {reset()}}
    @Published var days=30 {didSet {reset()}}
    @Published var selected=Set<String>()
    @Published var removed=[String]()
    let index=SessionIndex()
    func reset() {selected=[]}
    var idle:[SessionItem] {inventory.rows.filter{$0.part==part && $0.days>=days}}
    var chosen:[SessionItem] {idle.filter{selected.contains($0.id) && reason($0)==nil}}
    func toggle(_ row:SessionItem) {
        guard !busy,part==row.part,row.days>=days,reason(row)==nil,
              inventory.rows.contains(row) else {return}
        if !selected.insert(row.id).inserted {selected.remove(row.id)}
    }
    var bytes:Int64 {chosen.reduce(0){$0+$1.bytes}}
    func reason(_ row:SessionItem) -> String? {
        if let lock=row.lock {return lock}
        if row.days<7 {return "最近 7 天有活动"}
        if row.part == .conversation && SessionServer.executable==nil {return "未找到 Codex 服务"}
        return nil
    }
    func scan() {
        guard !busy else {return}
        reset()
        busy=true
        status="正在核对活动时间与文件占用…"
        DispatchQueue.global(qos:.userInitiated).async {
            let result=Result {try self.index.scan()}
            DispatchQueue.main.async {
                self.busy=false
                self.loaded=true
                switch result {
                case .success(let data):
                    self.inventory=data
                    self.status=data.protectionError ?? "检查完成"+(data.missing>0 ? " · \(data.missing) 条日志无法核实":"")
                case .failure(let error):
                    self.inventory=SessionInventory()
                    self.status=error.localizedDescription
                }
            }
        }
    }
    func clean(_ model:Model,acceptRepositoryRisk:Bool=false) {
        let batch=chosen
        guard !batch.isEmpty,!busy,!model.cleaning else {return}
        let threshold=days
        let nominal=bytes
        let kind=part
        reset()
        model.cleaning=true
        busy=true
        status="正在重新核对…"
        DispatchQueue.global(qos:.userInitiated).async {
            let free=Disk.read()?.free
            var notes=[String]()
            var removed=[String]()
            do {
                guard free != nil else {throw Problem("无法读取磁盘空间")}
                let server=kind == .conversation ? try SessionServer(root:self.index.root):nil
                defer {server?.close()}
                for (i,row) in batch.enumerated() {
                    DispatchQueue.main.async {self.status="正在复核与处理 \(i+1) / \(batch.count)"}
                    let label=String(row.title.prefix(34))+" · "
                    do {
                        notes.append(label+(try cleanSession(row,days:threshold,index:self.index,server:server,acceptRepositoryRisk:acceptRepositoryRisk)))
                        removed.append(row.path)
                    } catch {notes.append(label+error.localizedDescription)}
                }
            } catch {notes.append(error.localizedDescription)}
            let report=free.map{Report(before:$0,after:Disk.read()?.free,nominal:nominal,notes:notes)}
            let paths=removed
            DispatchQueue.main.async {
                self.removed=paths
                model.cleaning=false
                self.busy=false
                model.tick()
                if let report {model.report=report} else {model.failure="磁盘读数不可用，已取消处理"}
                self.scan()
            }
        }
    }
}
