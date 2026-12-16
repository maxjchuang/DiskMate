import Foundation

struct FileAdvice {
    let role:String
    let decision:String
    let impact:String
    let next:String

    static func describe(_ row:LargeItem) -> FileAdvice {
        let p=row.path.lowercased(), name=row.name.lowercased()
        func advice(_ role:String,_ decision:String,_ impact:String,_ next:String)->FileAdvice {
            FileAdvice(role:role,decision:decision,impact:impact,next:next)
        }
        func keep(_ role:String,_ impact:String,_ next:String)->FileAdvice {advice(role,"建议保留",impact,next)}
        let root=home.lowercased()
        let workspace=root+"/documents/codex"
        if covers(workspace,p) || p==root+"/documents" {
            let parts=p.dropFirst(workspace.count).split(separator:"/")
            if parts.count>=3 && parts[2]=="outputs" {
                return keep("Codex 交付成果","可能包含唯一一份成品。移除后会话中的本地链接可能失效。","先打开成果，核实是否已有备份或已交付的副本。")
            }
            if parts.count>=3 && parts[2]=="work" {
                return advice("Codex 工作文件","逐文件复核","工作文件可能被多个会话复用，移除后可能无法续做或重新生成成果。","到「Codex 会话」按文件核对。优先查看体积大的中间产物，保留源码和不可重建的输入。")
            }
            if parts.count>2 {return keep("Codex 任务资料","可能包含原始输入、工具或草稿，无法确认可重建。","先检查来源和备份。")}
            return keep(p==root+"/documents" ? "个人文稿":parts.count==2 ? "Codex 任务":parts.count==1 ? "Codex 日期目录":"Codex 任务集合",
                        "整组移走可能同时影响交付成果、工作文件和多个会话。","进入下一层，分别核对 outputs 和 work，不建议整体处理。")
        }
        if p.contains("/larkshell/") || name=="larkshell" {
            return keep("飞书本地资料","可能包含聊天数据库、附件或离线内容。","仅在「空间动态 → 飞书分析」检查可重建的缓存。")
        }
        if covers(root+"/.codex/worktrees",p) || p.contains("/.worktrees/") || p.contains("/node_modules/") || name=="node_modules" {
            return keep("工作树或项目依赖","直接移除可能破坏 Git 登记或导致构建失败。","到「工作树」核查改动、合入状态和闲置依赖。")
        }
        if covers(root+"/.codex",p) {return keep("Codex 数据","可能影响对话、配置或会话索引。","使用「Codex 会话」检查关联关系。")}
        if let t=row.target,t.action != .manual,t.action != .view {
            return advice(t.name,t.action.safe ? "可重建 · 需复核":"按需复核",t.impact,"请使用「快速清理」的专用处理方式。")
        }
        if covers(root+"/projects",p) || name==".git" || p.contains("/.git/") || ["src","repos","projects"].contains(name) {
            return keep("源码或版本记录","可能含未提交、未跟踪的代码及本地配置。","核实 Git 状态及备份，优先检查构建缓存。")
        }
        if p.contains(".app/") || name.hasSuffix(".app") || p.hasPrefix("/applications") {
            return keep("应用及其组件","移走组件可能导致应用无法启动。","请使用应用自身的卸载方式。")
        }
        if p.hasPrefix("/system/") || row.lock=="系统或其他账户" {
            return keep("系统管理","移除可能影响系统或其他用户。","由系统或所属应用管理。")
        }
        if row.level == .system || row.level == .sensitive || row.protectedContents {
            return keep("受保护资料","可能含个人文件、源码或应用状态，未证实有副本。","先核对明细和备份，避免整体移走。")
        }
        if covers(root+"/downloads",p) {
            return advice("下载项目","核实副本","下载内容可能已无法重新取得。","确认原始来源、已安装版本和备份。")
        }
        return advice(row.directory ? "普通目录":"本地文件","逐项核对","仅凭体积和修改日期无法确认可恢复。","核对来源、使用状态与备份。移入废纸篓后通常不会立即释放空间。")
    }
}

struct ItemFacts {
    var row:LargeItem
    let files:Int64
    let latest:Date?
    let processes:[String]
    let busy:Bool?
    let sessions:[FolderSession]?
    let exclusive:Int64?
    let snapshot:Int64?
    var advice:FileAdvice {FileAdvice.describe(row)}
    var decision:String {
        if row.incomplete {return "未读全 · 保留"}
        if busy==true {return "使用中 · 保留"}
        if busy==nil {return "占用未知 · 保留"}
        if row.lock != nil {return "仅查看 · 保留"}
        if FolderLinks.relevant(row.path) {
            let risk=SessionRisk(sessions,lastWrite:latest)
            if risk.level.hasSuffix("保留") || advice.decision != "建议保留" {return risk.level}
        }
        return advice.decision
    }
    var summary:String {
        var labels=[advice.role]
        if let sessions,let first=sessions.first {
            labels.append("\(sessions.count) 个会话")
            labels.append("闲置 \(first.idle) 天")
        }
        if row.directory {labels.append("\(files) 个文件")}
        if sessions?.isEmpty != false,let latest {labels.append("写入 "+latest.formatted(date:.numeric,time:.omitted))}
        return labels.joined(separator:" · ")
    }
    func json(id:String?) -> JSONObject {
        var info:JSONObject=["name":row.name,"path":row.short,"bytes":row.bytes,"directory":row.directory,
            "eligible":false,"partial":row.incomplete,"files":files,"role":advice.role,"decision":decision,
            "impact":advice.impact,"next":advice.next,"protection":row.level.rawValue,"processes":processes,
            "usageKnown":busy != nil,"sensitiveMarkers":row.protectedContents]
        info["id"]=id
        info["lock"]=row.lock
        info["inUse"]=busy
        info["latestWrite"]=latest.map(agentDate)
        info["idleDays"]=LargeIdle.days(path:row.path,write:latest,sessions:sessions,busy:busy,partial:row.incomplete)
        info["exclusiveBytes"]=exclusive
        info["snapshotBytes"]=snapshot
        if let snapshot,!row.incomplete {info["deltaBytes"]=row.bytes-snapshot}
        if FolderLinks.relevant(row.path) {
            let risk=SessionRisk(sessions,lastWrite:latest)
            info["sessionRisk"]=risk.level
            info["sessionReason"]=risk.reason
            info["association"]=FolderLinks.basis(row.path)
        }
        if let sessions {
            info["lastSession"]=sessions.first?.json
            info["relatedSessionCount"]=sessions.count
            info["pinnedCount"]=sessions.filter(\.pinned).count
            info["lastSessionActivity"]=sessions.map(\.updated).max().map{agentDate(Date(timeIntervalSince1970:Double($0)))}
            let names=sessions.compactMap(\.title)
            if !names.isEmpty {info["sessionTitles"]=Array(names.prefix(3))}
        }
        return info
    }
}

struct FolderReport {
    let parent:ItemFacts
    let children:[ItemFacts]
    let skipped:Int
    let measured:Date
    var types:[String] {
        let files=children.filter{!$0.row.directory}
        var bins=[String:(count:Int,bytes:Int64)]()
        for file in files {
            let ext=(file.row.name as NSString).pathExtension.lowercased()
            let old=bins[ext] ?? (0,0)
            bins[ext]=(old.0+1,old.1+file.row.bytes)
        }
        let sorted=bins.sorted{$0.value.bytes>$1.value.bytes}
        return sorted.prefix(4).map{ entry in
            let key=entry.key.isEmpty ? "无扩展名":String(entry.key.uppercased().prefix(12))
            return key+" × "+String(entry.value.count)+" · "+amount(entry.value.bytes)
        }
    }
}

final class FolderProbe {
    private let token=newScanToken()!
    var stopped:Bool {scanStopped(token) != 0}
    func stop(){stopScan(token)}
    deinit {freeScanToken(token)}

    static func privateArea(_ path:String) -> Bool {
        let p=path.lowercased()
        if covers("/users",p) && !covers(home.lowercased(),p) {return true}
        return [".ssh",".gnupg",".aws",".kube","library/keychains","library/application support/larkshell",
                "library/caches/larkshell",".codex/sessions",".codex/archived_sessions"].contains{
            covers(home.lowercased()+"/"+$0,p)
        }
    }
    static func verify(_ path:String) throws -> stat {
        guard path.hasPrefix("/"),path != "/",!path.contains("\0"),!privateArea(path),
              URL(fileURLWithPath:path).resolvingSymlinksInPath().path==path,
              let s=metadata(path),[S_IFREG,S_IFDIR].contains(s.st_mode & S_IFMT),
              s.st_dev==metadata(home)?.st_dev || s.st_dev==metadata("/")?.st_dev || covers("/System/Volumes/VM",path)
        else {throw Problem("受保护位置、链接或不可读路径，仅保留扫描摘要。")}
        return s
    }
    func read(_ path:String,previous:[String:Int64],titles:Bool,seconds:Double=25) throws -> FolderReport {
        let parent=try Self.verify(path)
        let timeout=DispatchWorkItem{[weak self] in self?.stop()}
        DispatchQueue.global().asyncAfter(deadline:.now()+seconds,execute:timeout)
        defer {timeout.cancel()}
        let usage=Usage(describe:path)
        let index=SessionIndex()
        let isCodex=FolderLinks.relevant(path) || covers(path,index.workspaceBase.path)
        let links=isCodex ? try? index.folderSessions(titles:titles):nil
        let targets=Dictionary(catalog().map{($0.path,$0)},uniquingKeysWith:{a,_ in a})
        func facts(_ p:String,_ st:stat,_ m:ReviewStats) -> ItemFacts {
            let folder=st.st_mode & S_IFMT==S_IFDIR
            let date=currentDate(st)
            let modified=max(date,Date(timeIntervalSince1970:Double(m.latestWrite)))
            let marker=m.protectedTree != 0 || privateEntryName((p as NSString).lastPathComponent) != 0
            let item=LargeItem(path:p,bytes:m.bytes,directory:folder,incomplete:m.incomplete != 0,
                protectedContents:marker,inode:st.st_ino,modified:date)
            var row=classify(item,managed:targets,usage:usage)
            if let target=row.target,case .pnpm(let generation)=target.action,(try? pnpmCommand(target,generation))==nil {
                row.level = .system;row.lock="缺少匹配的 pnpm"
            }
            row.latestWrite=modified
            let linked=links?.sessions(p)
            let exclusive=(!folder && st.st_nlink==1) ? privateFileBytes(p):-1
            return ItemFacts(row:row,files:m.files,latest:modified,processes:usage.processes(p),
                busy:usage.valid ? usage.contains(p):nil,sessions:linked,
                exclusive:exclusive>=0 && exclusive<=m.bytes ? exclusive:nil,snapshot:previous[p])
        }
        if parent.st_mode & S_IFMT==S_IFREG {
            return FolderReport(parent:facts(path,parent,measureTree(path,0)),children:[],skipped:0,measured:Date())
        }
        let names=try fm.contentsOfDirectory(atPath:path)
        var output=[ItemFacts](),total=Measurement(),skipped=0
        for name in names {
            if stopped {break}
            let p=path+"/"+name
            guard let st=metadata(p),st.st_dev==parent.st_dev,[S_IFREG,S_IFDIR].contains(st.st_mode & S_IFMT),
                  !Self.privateArea(p) else {skipped+=1;continue}
            let folder=st.st_mode & S_IFMT==S_IFDIR
            let m=folder ? reviewDirectory(p,token):measureTree(p,0)
            guard let after=metadata(p),after.st_ino==st.st_ino,after.st_dev==st.st_dev,
                  currentDate(after)==currentDate(st) else {skipped+=1;continue}
            total.files+=m.files;total.bytes+=m.bytes
            total.latestWrite=max(total.latestWrite,m.latestWrite,Int64(st.st_mtimespec.tv_sec))
            total.incomplete |= m.incomplete
            total.protectedTree |= m.protectedTree | privateEntryName(name)
            output.append(facts(p,st,m))
        }
        guard !stopped else {throw Problem("目录较大，本次实测已停止。可继续浏览快照，或进入更小的目录。")}
        let fresh=try Self.verify(path)
        guard fresh.st_ino==parent.st_ino,currentDate(fresh)==currentDate(parent) else {
            throw Problem("统计期间目录已变化，请重新检查。")
        }
        if skipped>0 {total.incomplete=1}
        output.sort{$0.row.bytes==$1.row.bytes ? $0.row.path<$1.row.path:$0.row.bytes>$1.row.bytes}
        return FolderReport(parent:facts(path,parent,total),children:output,skipped:skipped,measured:Date())
    }
}

// Agents can start only from an indexed item. Short hash components allow a
// newly discovered direct child to be revisited without accepting raw paths.
enum LargeLookup {
    static func direct(_ path:String,in folder:String)->Bool {
        path.hasPrefix(folder+"/") && !path.dropFirst(folder.count+1).contains("/")
    }
    static func identify(_ path:String,baseID:String?=nil,previous:[String:Int64]) -> String? {
        let id=agentID("large",path)
        if previous[path] != nil {return id}
        guard let baseID,baseID.count<180 else {return nil}
        return baseID+"-"+id.suffix(16)
    }
    static func resolve(_ id:String,previous:[String:Int64]) throws -> String {
        let parts=id.components(separatedBy:"-")
        guard (2...11).contains(parts.count),parts[0]=="large",parts[1].count==24,
              let first=previous.keys.first(where:{agentID("large",$0)=="large-"+parts[1]}) else {
            throw Problem("仅支持 large 返回的项目 ID，请刷新列表。")
        }
        var path=first
        for hash in parts.dropFirst(2) {
            let st=try FolderProbe.verify(path)
            guard hash.count==16,st.st_mode & S_IFMT==S_IFDIR else {throw Problem("子项 ID 无效")}
            let matches=try fm.contentsOfDirectory(atPath:path).map{path+"/"+$0}.filter{agentID("large",$0).hasSuffix(hash)}
            guard matches.count==1 else {throw Problem("子项不存在或无法唯一确定")}
            path=matches[0]
        }
        return path
    }
    static func query(_ args:JSONObject) throws -> JSONObject {
        let sizes=try Agent.snapshot("Large.json",[String:Int64].self)
        let id=args["id"] as? String
        let path=try id.map{try resolve($0,previous:sizes)}
        let minimum=args["days"] as? Int ?? 0
        let offset=args["sessionOffset"] as? Int ?? 0
        let verify=args["verify"] as? Bool==true
        if verify && (path==nil || args["snapshot"] as? Bool==true) {throw Problem("远端核查需要实测的指定 ID")}
        func addSessions(_ links:[FolderSession]?,to result:inout JSONObject) {
            guard let links else {return}
            result["sessions"]=links.dropFirst(offset).prefix(20).map(\.json)
            if offset+20<links.count {result["nextSessionOffset"]=offset+20}
        }
        let stamp=metadata(Agent.support.appendingPathComponent("Large.json").path).map{agentDate(currentDate($0))}
        if let path,let id, args["snapshot"] as? Bool != true {
            if FolderProbe.privateArea(path),FolderLinks.relevant(path),let bytes=sizes[path] {
                let links=try? SessionIndex().folderSessions(titles:args["titles"] as? Bool==true).sessions(path)
                var result:JSONObject=["items":[JSONObject](),"total":0,"path":abbreviated(path),"snapshotBytes":bytes,
                    "eligible":false,"notice":"会话存储仅展示索引元数据，不展开文件内容。"]
                result["snapshotAt"]=stamp
                addSessions(links,to:&result)
                return result
            }
            let probe=FolderProbe()
            let report:FolderReport
            do {report=try probe.read(path,previous:sizes,titles:args["titles"] as? Bool==true)}
            catch {
                guard probe.stopped else {throw error}
                var quick=args
                quick["snapshot"]=true;quick["verify"]=false
                var fallback=try query(quick)
                fallback["warning"]=error.localizedDescription
                if let tree=TreeContext.read(path,verify:verify) {
                    var fields=tree.gitFields
                    if !verify {fields["mergeStatus"]="未查询";fields.removeValue(forKey:"inUse")}
                    fields["worktreeID"]=agentID("tree",tree.path)
                    fallback["worktree"]=fields
                }
                return fallback
            }
            let filtered=report.children.filter{ child in
                minimum==0 || (LargeIdle.days(path:child.row.path,write:child.latest,sessions:child.sessions,
                    busy:child.busy,partial:child.row.incomplete) ?? -1)>=minimum
            }
            var result=Agent.page(filtered,args){child in
                child.json(id:identify(child.row.path,baseID:id,previous:sizes))
            }
            result["item"]=report.parent.json(id:id)
            if let tree=TreeContext.read(path,verify:verify) {
                var fields=tree.gitFields
                if !verify {fields["mergeStatus"]="未查询";fields["inUse"]=report.parent.busy}
                fields["worktreeID"]=agentID("tree",tree.path)
                result["worktree"]=fields
            }
            addSessions(report.parent.sessions,to:&result)
            result["directFileTypes"]=report.types
            result["measuredAt"]=agentDate(report.measured)
            result["snapshotAt"]=stamp
            result["skipped"]=report.skipped
            result["notice"]="仅列直接子项。修改或关联活动时间不代表最后访问时间。目录大小含下级，共享块不一定能释放。所有结果只读。"
            return result
        }
        let links=try? SessionIndex().folderSessions(titles:args["titles"] as? Bool==true)
        let dates=minimum>0 ? LargeIdle.dates(sizes):[:]
        let usage=minimum>0 ? Usage():nil
        func idle(_ key:String) -> Int? {
            LargeIdle.days(path:key,write:dates[key],links:links,busy:usage?.valid==true ? usage?.contains(key):nil,partial:false)
        }
        let rows=sizes.filter{entry in
            (path.map{direct(entry.key,in:$0)} ?? true) && (minimum==0 || (idle(entry.key) ?? -1)>=minimum)
        }
            .sorted{$0.value==$1.value ? $0.key<$1.key:$0.value>$1.value}
        var result=Agent.page(rows,args){ pair in
            let st=metadata(pair.key)
            var info:JSONObject=["id":agentID("large",pair.key),"path":abbreviated(pair.key),"bytes":pair.value,
                    "eligible":false,"exists":st != nil,"directory":(st?.st_mode ?? 0) & S_IFMT == S_IFDIR]
            if minimum>0 {
                info["idleDays"]=idle(pair.key)
                info["idleEstimated"]=(st?.st_mode ?? 0) & S_IFMT == S_IFDIR
            }
            if let matches=links?.sessions(pair.key) {
                info["lastSession"]=matches.first?.json
                info["relatedSessionCount"]=matches.count
            }
            return info
        }
        if let path {addSessions(links?.sessions(path),to:&result)}
        result["snapshotAt"]=stamp
        result["notice"]="历史快照，仅含至少 100 MB 的已记录项目。父子目录不可相加。用 id 实测单项或用 id 和 snapshot 仅查下一级快照。"
        return result
    }
}
