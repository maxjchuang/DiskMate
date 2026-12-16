import Foundation
import SQLite3

// This client reads metadata only. Conversation mutations belong to Codex.
private final class SessionDB {
    private var handle:OpaquePointer?
    private let url:URL
    private var offline=false
    init(_ url:URL) throws {
        self.url=url
        guard url.resolvingSymlinksInPath().path==url.path,
              sqlite3_open_v2(url.path,&handle,SQLITE_OPEN_READONLY|SQLITE_OPEN_NOMUTEX,nil)==SQLITE_OK else {
            sqlite3_close(handle)
            throw Problem("无法只读打开 "+url.lastPathComponent)
        }
        sqlite3_busy_timeout(handle,1500)
    }
    deinit {sqlite3_close(handle)}
    private func fileStamp() -> String? {
        guard let info=metadata(url.path), !["-wal","-shm","-journal"].contains(where:{fm.fileExists(atPath:url.path+$0)}) else {return nil}
        return "\(info.st_ino):\(info.st_size):\(info.st_mtimespec.tv_sec):\(info.st_mtimespec.tv_nsec)"
    }
    func rows(_ sql:String) throws -> [[String]] {
        if offline {
            guard let before=fileStamp() else {throw Problem("索引已重新开启，请刷新")}
            let result=try query(sql)
            guard before==fileStamp() else {throw Problem("索引已变化，请刷新")}
            return result
        }
        do {return try query(sql)} catch {
            // A closed WAL database may have no sidecars. macOS read-only
            // SQLite cannot create them. Retry only against a stable offline file.
            guard sqlite3_errcode(handle)==SQLITE_CANTOPEN, let before=fileStamp() else {throw error}
            sqlite3_close(handle)
            handle=nil
            guard sqlite3_open_v2(url.absoluteString+"?immutable=1",&handle,
                SQLITE_OPEN_READONLY|SQLITE_OPEN_URI|SQLITE_OPEN_NOMUTEX,nil)==SQLITE_OK else {throw error}
            offline=true
            let result=try query(sql)
            guard before==fileStamp() else {throw Problem("索引已变化，请刷新")}
            return result
        }
    }
    private func query(_ sql:String) throws -> [[String]] {
        var statement:OpaquePointer?
        defer {sqlite3_finalize(statement)}
        guard sqlite3_prepare_v2(handle,sql,-1,&statement,nil)==SQLITE_OK else {
            throw Problem("Codex 索引结构不兼容，已暂停清理")
        }
        var result=[[String]]()
        while true {
            let code=sqlite3_step(statement)
            if code==SQLITE_DONE {return result}
            guard code==SQLITE_ROW else {throw Problem("Codex 索引繁忙，请稍后刷新")}
            result.append((0..<sqlite3_column_count(statement)).map { i in
                sqlite3_column_text(statement,i).map{String(cString:$0)} ?? ""
            })
        }
    }
}

enum SessionPart:String {case scratch="工作文件", conversation="会话记录"}
struct SessionItem:Identifiable,Equatable {
    let part:SessionPart
    let ids:[String]
    let title:String
    let path:String
    let cwd:String
    let bytes:Int64
    let last:Int64
    let archived:Bool
    let children:Int
    let inode:ino_t
    let modified:Int64
    let lock:String?
    var blockedGoalStamp:Int64?=nil
    var repositories=[ScratchRepository]()
    var repositoryRisk:Bool {repositories.contains{!$0.verified}}
    var needsDecision:Bool {repositories.isEmpty && part == .scratch && blockedGoalStamp != nil && lock==nil}
    var caution:String? {
        if !repositories.isEmpty {return repositoryRisk ? "含仓库 · 需确认本地数据风险":"仓库无改动 · 本地已核实合入"}
        return needsDecision ? "目标受阻 · 续做可能需要重建工作文件":nil
    }
    var id:String {part == .scratch ? path:ids[0]}
    var short:String {path.hasPrefix(home+"/") ? "~"+path.dropFirst(home.count):path}
    var days:Int {max(0,Int(Date().timeIntervalSince1970-Double(last))/86400)}
    var date:Date {Date(timeIntervalSince1970:Double(last))}
    var detail:String {
        if part == .scratch {return "移入废纸篓 · "+String(ids.count)+" 个关联会话"}
        return (archived ? "已归档":"未归档")+" · "+String(ids[0].suffix(8))
    }
}
struct SessionInventory {
    var graph=SessionGraph()
    var rows=[SessionItem]()
    var history:Int64=0
    var backups:Int64=0
    var unassigned:Int64=0
    var generated:Int64=0
    var outputBytes:Int64=0
    var missing=0
    var protectionError:String?
}

struct SessionIndex {
    let root:URL
    let workspaceBase:URL
    init(root:URL=URL(fileURLWithPath:home+"/.codex"),workspaceBase:URL=URL(fileURLWithPath:home+"/Documents/Codex")) {
        self.root=root
        self.workspaceBase=workspaceBase
    }
    func directoryActivity() throws -> [String:Int64] {
        let db=root.appendingPathComponent("state_5.sqlite")
        if metadata(db.path)==nil && errno==ENOENT {return [:]}
        let rows=try SessionDB(db).rows("""
            SELECT cwd,max(max(created_at,updated_at,recency_at,coalesce(archived_at,0)))
            FROM threads GROUP BY cwd
            """)
        var dates=[String:Int64]()
        for row in rows where row[0].hasPrefix("/") {
            guard let time=Int64(row[1]) else {throw Problem("无法确认会话活动时间")}
            let canonical=row[0].withCString { path -> String in
                guard let resolved=realpath(path,nil) else {return row[0]}
                defer {free(resolved)}
                return String(cString:resolved)
            }
            dates[canonical]=max(dates[canonical] ?? 0,time)
        }
        return dates
    }

    private func physical(_ path:String) -> Int64 { (metadata(path)?.st_blocks ?? 0)*512 }
    private func millis(_ file:stat) -> Int64 {
        Int64(file.st_mtimespec.tv_sec)*1000+Int64(file.st_mtimespec.tv_nsec/1_000_000)
    }
    private func auxiliary(_ file:String,_ sql:String) throws -> Set<String> {
        let url=root.appendingPathComponent(file)
        if metadata(url.path)==nil && errno==ENOENT {return []}
        let data=try SessionDB(url).rows(sql)
        return Set(data.map{$0[0]})
    }
    private func protectedIDs() throws -> Set<String> {
        var ids=try auxiliary("thread_history_1.sqlite","SELECT DISTINCT thread_id FROM thread_turns WHERE status='inProgress'")
        ids.formUnion(try auxiliary("queue_1.sqlite","SELECT DISTINCT thread_id FROM queued_items"))
        ids.formUnion(try auxiliary("sqlite/codex.db","SELECT thread_id FROM active_chat_turns UNION SELECT target_thread_id FROM automations WHERE target_thread_id IS NOT NULL"))
        let automations=root.appendingPathComponent("automations")
        if fm.fileExists(atPath:automations.path) {
            for folder in try fm.contentsOfDirectory(at:automations,includingPropertiesForKeys:nil) {
                let file=folder.appendingPathComponent("automation.toml")
                if !fm.fileExists(atPath:file.path) {continue}
                let settings=try String(contentsOf:file,encoding:.utf8)
                for line in settings.split(separator:"\n") where line.trimmingCharacters(in:.whitespaces).hasPrefix("target_thread_id") {
                    for field in line.split(whereSeparator:{!$0.isHexDigit && $0 != "-"}) where UUID(uuidString:String(field)) != nil {
                        ids.insert(String(field))
                    }
                }
            }
        }
        return ids
    }

    private func logFile(id:String,path:String,archived:Bool) -> (String,stat)? {
        let prefix=root.appendingPathComponent(archived ? "archived_sessions":"sessions").path+"/"
        let name=(path as NSString).lastPathComponent
        guard UUID(uuidString:id) != nil,path.hasPrefix(prefix),name.hasPrefix("rollout-"),
              name.dropFirst(28).hasPrefix(id),name.hasSuffix(".jsonl") || name.hasSuffix(".jsonl.zst") else {return nil}
        let file=path.hasSuffix(".zst") ? String(path.dropLast(4)):path
        let hits=[file,file+".zst"].compactMap{ candidate -> (String,stat)? in
            guard let info=metadata(candidate),info.st_mode & S_IFMT == S_IFREG,
                  info.st_uid==getuid(),info.st_nlink==1,
                  URL(fileURLWithPath:candidate).resolvingSymlinksInPath().path==candidate else {return nil}
            return (candidate,info)
        }
        return hits.count==1 ? hits.first:nil
    }

    func projectRoot(_ cwd:String) -> String? {
        guard cwd.hasPrefix(workspaceBase.path+"/") else {return nil}
        let pieces=cwd.dropFirst(workspaceBase.path.count+1).split(separator:"/")
        guard pieces.count>=2,matches(String(pieces[0]),#"^\d{4}-\d{2}-\d{2}$"#),
              !pieces.contains(".."),!pieces.contains(".") else {return nil}
        let dir=workspaceBase.path+"/"+pieces.prefix(2).joined(separator:"/")
        guard URL(fileURLWithPath:dir).resolvingSymlinksInPath().path==dir else {return nil}
        return dir
    }

    func scan(only:SessionItem?=nil) throws -> SessionInventory {
        var inventory=SessionInventory()
        let state=try SessionDB(root.appendingPathComponent("state_5.sqlite"))
        let usage=Usage()
        var held=Set<String>()
        var goals=Set<String>()
        var blocked=[String:Int64]()
        do {
            held=try protectedIDs()
            let url=root.appendingPathComponent("goals_1.sqlite")
            if metadata(url.path) != nil || errno != ENOENT {
                let rows=try SessionDB(url).rows("SELECT thread_id,status,updated_at_ms FROM thread_goals WHERE status IS NULL OR status NOT IN ('complete','completed','cancelled')")
                for row in rows {
                    goals.insert(row[0])
                    if row[1]=="blocked",let stamp=Int64(row[2]),stamp>0 {blocked[row[0]]=stamp}
                    else {held.insert(row[0])}
                }
            }
        } catch {inventory.protectionError="活动状态无法核实，请刷新后重试"}
        if !usage.valid {inventory.protectionError="无法确认文件占用，请稍后刷新"}
        let edges=try state.rows("SELECT parent_thread_id,child_thread_id FROM thread_spawn_edges UNION SELECT attached_thread_parent_id,id FROM threads WHERE attached_thread_parent_id IS NOT NULL")
        // Keep goal protection on conversations and linked threads. Only an
        // isolated archived scratch directory can qualify for manual review.
        let connected=Set(edges.flatMap{$0})
        for id in goals where connected.contains(id) {held.insert(id)}
        let childCount=Dictionary(grouping:edges,by:{$0[0]}).mapValues(\.count)
        let all=try state.rows("""
            SELECT id,rollout_path,cwd,substr(coalesce(nullif(name,''),nullif(title,''),''),1,120),
                   max(created_at,updated_at,recency_at,coalesce(archived_at,0)),archived,coalesce(is_pinned,0),coalesce(daybreak_enabled,0)
            FROM threads
            """)
        if only==nil {
            let catalog=root.appendingPathComponent("sqlite/codex.db")
            let titles=(try? SessionDB(catalog).rows("SELECT thread_id,substr(display_title,1,220) FROM local_thread_catalog WHERE host_id='local'")) ?? []
            let agents=(try? state.rows("SELECT id,agent_nickname FROM threads WHERE agent_nickname IS NOT NULL")) ?? []
            let attachments=(try? state.rows("SELECT thread_id,attachment_type FROM thread_attachments")) ?? []
            inventory.graph.build(metadata:all,edges:edges,titles:titles,agents:agents,attachments:attachments,project:projectRoot)
        }
        let allowedRoots=[root.appendingPathComponent("sessions").path,root.appendingPathComponent("archived_sessions").path]
        var active=Set<String>()
        for r in all {
            let id=r[0]
            if held.contains(id) || r[6] != "0" || r[7] != "0" ||
                usage.contains(root.path+"/thread-writer-locks/"+id+".lock") ||
                usage.contains(r[1]) || usage.contains(r[1]+".zst") {active.insert(id)}
        }
        // Propagate protection both ways in a linked conversation.
        var count=0
        repeat {
            count=active.count
            for edge in edges where active.contains(edge[0]) || active.contains(edge[1]) {active.formUnion(edge)}
        } while active.count != count
        var workGroups=[String:[SessionItem]]()
        var badWorkspaces=Set<String>()
        var accounted:Int64=0
        for r in all {
            let id=r[0], cwd=r[2], archived=r[5]=="1"
            if let only,only.part == .conversation && only.id != id {continue}
            let project=projectRoot(cwd)
            if let only,only.part == .scratch && project != only.cwd {continue}
            guard let (path,info)=logFile(id:id,path:r[1],archived:archived),
                  let stamp=Int64(r[4]),stamp>0 else {
                inventory.missing+=1
                if let project {badWorkspaces.insert(project)}
                continue
            }
            let last=max(stamp,Int64(info.st_mtimespec.tv_sec))
            let childTotal=childCount[id] ?? 0
            var reason=inventory.protectionError
            if r[6]=="1" {reason="已置顶"}
            else if goals.contains(id) {reason="关联目标尚未结束"}
            else if active.contains(id) {reason="正在使用、有关联任务或排队中"}
            else if childTotal>0 {reason="含 \(childTotal) 个子会话，防止连带删除"}
            else if usage.contains(path) {reason="文件正在使用"}
            let title=r[3].split(whereSeparator:\.isWhitespace).joined(separator:" ")
            let record=SessionItem(part:.conversation,ids:[id],title:title.isEmpty ? "会话 "+String(id.suffix(8)):title,
                                   path:path,cwd:cwd,bytes:info.st_blocks*512,last:last,archived:archived,
                                   children:childTotal,inode:info.st_ino,modified:millis(info),lock:reason)
            inventory.rows.append(record)
            accounted+=record.bytes
            if let project {workGroups[project,default:[]].append(record)}
        }
        for (project,group) in workGroups {
            let work=project+"/work"
            guard let file=metadata(work),file.st_mode & S_IFMT == S_IFDIR,
                  file.st_uid==getuid(),URL(fileURLWithPath:work).resolvingSymlinksInPath().path==work else {continue}
            let measured=measureTree(work,Int32(InspectWorkspace))
            if only==nil {
                let output=measureTree(project+"/outputs",0)
                inventory.outputBytes+=output.bytes
                inventory.graph.folders[project]=FolderImpact(
                    work:.init(files:measured.files,bytes:measured.bytes,incomplete:measured.incomplete != 0),
                    output:.init(files:output.files,bytes:output.bytes,incomplete:output.incomplete != 0))
            }
            guard measured.bytes>0 else {continue}
            let ids=group.map{$0.id}.sorted()
            let stamp=ids.count==1 ? blocked[ids[0]]:nil
            let last=max((stamp ?? 0)/1000,group.map{$0.last}.max() ?? 0,Int64(file.st_mtimespec.tv_sec),measured.latestWrite)
            var reason=inventory.protectionError
            if measured.incomplete != 0 || badWorkspaces.contains(project) {reason="目录或会话信息不完整"}
            else if metadata(project+"/.git") != nil {reason="工作目录属于上层仓库"}
            else if usage.contains(project) || ids.contains(where:{active.contains($0)}) {reason="目录在用或会话有关联任务"}
            else if ids.contains(where:{goals.contains($0)}) {
                if stamp==nil || !group.allSatisfy({$0.archived}) {reason="关联目标尚未结束，需单独归档且无共享会话"}
                else if Date().timeIntervalSince1970-Double(last)<30*86400 {reason="目标受阻，闲置不足 30 天"}
            }
            var repositories=[ScratchRepository]()
            if measured.protectedTree != 0 && reason==nil {
                do {repositories=try ScratchRepository.scan(work)}
                catch {reason=error.localizedDescription}
            }
            inventory.rows.append(SessionItem(part:.scratch,ids:ids,title:(project as NSString).lastPathComponent,
                path:work,cwd:project,bytes:measured.bytes,last:last,archived:group.allSatisfy{$0.archived},
                children:0,inode:file.st_ino,modified:millis(file),lock:reason,blockedGoalStamp:stamp,repositories:repositories))
        }
        if only==nil {
            inventory.history=physical(root.path+"/thread_history_1.sqlite")
            inventory.backups=children(root.path).filter{$0.hasPrefix("history-repair-")}.reduce(Int64(0)) {
                $0+physical(root.path+"/"+$1+"/original.sqlite")
            }
            let logs=allowedRoots.reduce(Int64(0)){$0+measureTree($1,0).bytes}
            inventory.unassigned=max(0,logs-accounted)
            inventory.generated=measureTree(root.path+"/generated_images",0).bytes+measureTree(root.path+"/attachments",0).bytes
        }
        inventory.rows.sort{$0.bytes>$1.bytes}
        if only==nil {inventory.graph.finish(inventory.rows)}
        return inventory
    }
}

// Read index metadata only. Never open rollout files or read messages.
struct FolderSession:Identifiable {
    let id:String
    let updated:Int64
    let title:String?
    let pinned:Bool
    let active:Bool?
    let archived:Bool
    let child:Bool
    var date:Date {Date(timeIntervalSince1970:Double(updated))}
    var display:String {title ?? "未命名会话"}
    var idle:Int {max(0,Int(Date().timeIntervalSince(date)/86400))}
    var time:String {date.formatted(date:.numeric,time:.standard)}
    var flags:String {
        [child ? "子会话":"会话",archived ? "已归档":"",pinned ? "置顶":"",active==true ? "有关联任务":""]
            .filter{!$0.isEmpty}.joined(separator:" · ")
    }
    var json:JSONObject {
        var value:JSONObject=["id":id,"lastActive":agentDate(date),"idleDays":idle,"pinned":pinned,"archived":archived,"child":child]
        value["title"]=title
        value["activeOrScheduled"]=active
        return value
    }
}

struct FolderLinks {
    var map=[String:[FolderSession]]()
    static func relevant(_ path:String) -> Bool {
        covers(home+"/Documents/Codex",path) || covers(home+"/.codex",path)
    }
    func sessions(_ path:String) -> [FolderSession]? {
        guard Self.relevant(path) else {return nil}
        var dir=path
        while dir.count>home.count {
            if let found=map[dir] {return found}
            // Do not inherit unrelated sibling sessions from a date or parent folder.
            if dir.hasPrefix(home+"/Documents/Codex/") {
                if dir.dropFirst((home+"/Documents/Codex/").count).split(separator:"/").count<=2 {break}
            } else if dir.hasPrefix(home+"/.codex/worktrees/") {
                if dir.dropFirst((home+"/.codex/worktrees/").count).split(separator:"/").count<=2 {break}
            } else {break}
            dir=(dir as NSString).deletingLastPathComponent
        }
        return []
    }
    static func basis(_ path:String) -> String {
        if covers(home+"/.codex/sessions",path) || covers(home+"/.codex/archived_sessions",path) {return "按会话日志路径对应"}
        if covers(home+"/.codex/worktrees",path) {return "按工作树路径关联，不能证明引用了每个文件"}
        return "按任务目录关联，不能证明引用了每个文件"
    }
}

extension SessionIndex {
    func folderSessions(titles:Bool) throws -> FolderLinks {
        let db=try SessionDB(root.appendingPathComponent("state_5.sqlite"))
        let display=titles ? "substr(coalesce(nullif(name,''),nullif(title,''),agent_nickname,''),1,110)" : "''"
        let catalog=root.appendingPathComponent("sqlite/codex.db")
        var labels=[String:String]()
        if titles,let rows=try? SessionDB(catalog).rows("SELECT thread_id,substr(display_title,1,110) FROM local_thread_catalog WHERE host_id='local'") {
            for r in rows where !r[1].isEmpty {labels[r[0]]=r[1]}
        }
        var held:Set<String>?
        do {
            var set=try protectedIDs()
            set.formUnion(try auxiliary("goals_1.sqlite","SELECT thread_id FROM thread_goals WHERE status NOT IN ('complete','completed','cancelled')"))
            held=set
        } catch {held=nil}
        let children=Set((try? db.rows("SELECT child_thread_id FROM thread_spawn_edges UNION SELECT id FROM threads WHERE attached_thread_parent_id IS NOT NULL"))?.map{$0[0]} ?? [])
        var index=FolderLinks()
        let worktrees=root.path+"/worktrees"
        for r in try db.rows("""
            SELECT cwd,max(coalesce(created_at,0),coalesce(updated_at,0),coalesce(recency_at,0)),
                   \(display),coalesce(is_pinned,0),id,coalesce(archived,0),rollout_path
            FROM threads ORDER BY 2 DESC,id
            """) {
            guard let time=Int64(r[1]),time>0,time<32_503_680_000,!r[4].isEmpty else {continue}
            let cwd=r[0],id=r[4]
            let name=(labels[id] ?? r[2]).split(whereSeparator:{$0.isWhitespace}).joined(separator:" ")
            let item=FolderSession(id:id,updated:time,title:name.isEmpty ? nil:name,pinned:r[3]=="1",active:held?.contains(id),
                                   archived:r[5]=="1",child:children.contains(id))
            var keys=Set<String>()
            func add(_ path:String,through parent:String) {
                var dir=path
                while covers(parent,dir) {
                    keys.insert(dir)
                    if dir==parent {break}
                    dir=(dir as NSString).deletingLastPathComponent
                }
            }
            if let project=projectRoot(cwd) {add(project,through:workspaceBase.path)}
            if covers(worktrees,cwd) {add(cwd,through:worktrees)}
            for folder in [root.path+"/sessions",root.path+"/archived_sessions"] where covers(folder,r[6]) {
                add(r[6],through:folder)
                if r[6].hasSuffix(".zst") {keys.insert(String(r[6].dropLast(4)))}
                else {keys.insert(r[6]+".zst")}
            }
            if !keys.isEmpty {keys.insert(root.path)}
            for key in keys {index.map[key,default:[]].append(item)}
        }
        return index
    }
}

struct SessionRisk {
    let level:String
    let reason:String
    init(_ sessions:[FolderSession]?,lastWrite:Date?,now:Date=Date()) {
        guard let sessions,let latest=sessions.first else {
            level="信息不足 · 保留";reason="未核实关联会话，不能据此判断目录闲置。";return
        }
        let days=max(0,Int(now.timeIntervalSince(latest.date)/86400))
        let recentWrite=lastWrite.map{now.timeIntervalSince($0)<7*86400} ?? false
        if sessions.contains(where:{$0.pinned || $0.active==true}) {
            level="高风险 · 保留";reason="关联会话有置顶、进行中或计划任务。"
        } else if days<7 {
            level="高风险 · 保留";reason="最近 7 天内有会话活动。"
        } else if sessions.contains(where:{$0.active==nil}) {
            level="信息不足 · 保留";reason="无法核实会话的任务状态。"
        } else if recentWrite {
            level="近期写入 · 保留";reason="会话已闲置 \(days) 天，但文件在近 7 天内仍有改动。"
        } else if days<30 {
            level="中风险 · 谨慎";reason="最近一次会话活动距今 \(days) 天，可能仍需续做。"
        } else {
            level="长期闲置 · 复核";reason="最近一次会话活动距今 \(days) 天。仅考虑可重建的中间文件，保留成品和原始输入。"
        }
    }
}

// Evidence for manual Trash review only. A local tracking ref does not
// establish the current server state or authorize automatic cleanup.
struct ScratchRepository:Equatable {
    let relative:String
    var branch="未知"
    var head=""
    var target:String?
    var changes:Int?
    var unmerged:Int?
    var stashes:Int?
    var linked=false
    var extraConfig=false
    var verified:Bool {
        !linked && !extraConfig && changes==0 && unmerged==0 && stashes==0 && target != nil
    }
    var summary:String {
        var parts=[branch]
        if !head.isEmpty {parts.append(String(head.prefix(9)))}
        if let target,let n=unmerged {
            parts.append(n==0 ? "提交已包含在本地记录的 "+target:"有 \(n) 个提交未核实合入 "+target)
        } else {parts.append("合入状态未知")}
        if let n=changes {parts.append(n==0 ? "无工作区改动":"\(n) 项改动或额外文件（含忽略项）")}
        else {parts.append("本地改动未核实")}
        if let n=stashes,n>0 {parts.append("\(n) 个暂存栈记录")}
        if linked {parts.append("可能存在关联工作树，移走后 Git 登记可能失效")}
        if extraConfig {parts.append("含项目配置")}
        return parts.joined(separator:" · ")
    }

    static func inspect(_ path:String,base:String) -> ScratchRepository {
        var r=ScratchRepository(relative:path==base ? "work":String(path.dropFirst(base.count+1)))
        let git=TreeInspector(host:"",cli:nil)
        let marker=path+"/.git"
        guard let st=metadata(marker),st.st_mode & S_IFMT==S_IFDIR,git.validDirectory(path),
              git.validDirectory(marker) else {r.linked=true;return r}
        r.linked=metadata(marker+"/worktrees") != nil || metadata(marker+"/modules") != nil
        guard (try? git.git(path,["rev-parse","--show-toplevel"]))==path,
              (try? git.git(path,["rev-parse","--absolute-git-dir"]))==marker else {return r}
        do {
            r.head=try git.git(path,["rev-parse","--verify","HEAD"])
            let branch=try git.git(path,["branch","--show-current"])
            r.branch=branch.isEmpty ? "游离 HEAD":branch
            let status=try git.git(path,["status","--porcelain=v1","--no-renames","--ignored","-uall","-z"])
            r.changes=status.split(separator:"\0").count
            if try git.git(path,["ls-files","-v","-z"]).split(separator:"\0").contains(where:{!$0.hasPrefix("H ")}) {r.changes=nil}
            r.stashes=try git.git(path,["stash","list","--format=%H"]).split(separator:"\n").count
            let target=try git.git(path,["symbolic-ref","--quiet","refs/remotes/origin/HEAD"])
            guard target.hasPrefix("refs/remotes/origin/"),target != "refs/remotes/origin/HEAD" else {return r}
            r.target=String(target.dropFirst("refs/remotes/".count))
            r.unmerged=Int(try git.git(path,["rev-list","--count","HEAD","--branches","--tags","--not",target]))
        } catch {return r}
        return r
    }

    static func scan(_ work:String) throws -> [ScratchRepository] {
        var failed=false,roots=Set<String>(),configs=[String]()
        guard let walker=fm.enumerator(at:URL(fileURLWithPath:work),includingPropertiesForKeys:nil,
              errorHandler:{_,_ in failed=true;return false}) else {throw Problem("目录不可读")}
        while let url=walker.nextObject() as? URL {
            let name=url.lastPathComponent.lowercased()
            if name==".git" {
                roots.insert(url.deletingLastPathComponent().path)
                walker.skipDescendants()
            } else if name==".codex" {
                configs.append(url.path)
            } else if [".env",".ssh",".gnupg",".hg",".svn",".jj"].contains(name) {
                throw Problem("含独立受保护配置或其他版本库")
            }
        }
        guard !failed,!roots.isEmpty else {throw Problem("存在受保护配置或目录未读全")}
        guard configs.allSatisfy({p in roots.contains(where:{covers($0,p)})}) else {throw Problem("含独立 Codex 配置")}
        return roots.sorted().map{path in
            var info=inspect(path,base:work)
            info.extraConfig=configs.contains{covers(path,$0)}
            return info
        }
    }
}
