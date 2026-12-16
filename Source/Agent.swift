import Foundation
import CryptoKit

typealias JSONObject = [String:Any]

func digest(_ data:Data) -> String {
    SHA256.hash(data:data).map{String(format:"%02x",$0)}.joined()
}
func agentID(_ kind:String,_ path:String) -> String {
    kind+"-"+digest(Data(path.utf8)).prefix(24)
}
func agentDate(_ date:Date) -> String { ISO8601DateFormatter().string(from:date) }
func abbreviated(_ path:String) -> String {
    path.hasPrefix(home+"/") ? "~"+path.dropFirst(home.count) : path
}
func parallelMap<T,U>(_ items:[T],_ body:@escaping(T)->U) -> [U] {
    let queue=OperationQueue()
    queue.maxConcurrentOperationCount=4
    let results=AgentResults<U>(items.count)
    for (i,item) in items.enumerated() {
        queue.addOperation { results.set(i,body(item)) }
    }
    queue.waitUntilAllOperationsAreFinished()
    return results.values.compactMap{$0}
}
private final class AgentResults<U> {
    let lock=NSLock()
    var values:[U?]
    init(_ n:Int) { values=Array(repeating:nil,count:n) }
    func set(_ i:Int,_ value:U) {lock.lock(); values[i]=value; lock.unlock()}
}

struct AgentItem {
    let id:String
    let bytes:Int64
    let detail:JSONObject
    let fingerprint:String?
    let perform:(() throws -> String)?
    var eligible:Bool {fingerprint != nil && perform != nil}
    var json:JSONObject {
        var result=detail
        result["id"]=id
        result["bytes"]=bytes
        result["eligible"]=eligible
        return result
    }
}

enum Agent {
    static let support=fm.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("YuLiang")
    static func disk() throws -> Disk {
        guard let value=Disk.read() else { throw Problem("无法读取启动盘剩余空间") }
        return value
    }
    static func snapshot<T:Decodable>(_ file:String,_ type:T.Type) throws -> T {
        let url=support.appendingPathComponent(file)
        guard url.resolvingSymlinksInPath().path==url.path else {throw Problem("快照路径异常")}
        return try JSONDecoder().decode(type,from:Data(contentsOf:url))
    }
    static func status() throws -> JSONObject {
        let d=try disk()
        return ["version":appVersion,"freeBytes":d.free,"totalBytes":d.total,"vmBytes":d.vm,
                "measuredAt":agentDate(Date()),"planLifetimeSeconds":600,
                "allowed":["rebuildableCache","idleDependenciesByID","larkBrowserCacheByID","archivedBlockedWorkByID"]]
    }

    static func caches(full:Bool=false, ids:Set<String>?=nil, safeOnly:Bool=false) -> [AgentItem] {
        let targets=catalog().filter{t in
            if safeOnly && !t.action.safe {return false}
            if let ids {return ids.contains(agentID(t.action.safe ? "cache":"view",t.path))}
            return full || !t.slow
        }
        let last=(try? snapshot("Checks.json",[Snapshot].self))?.last
        let readings=parallelMap(targets,readTarget)
        let usage=Usage()
        return zip(targets,readings).compactMap { t,r -> AgentItem? in
            guard r.size>0 || r.partial || r.lock != nil else {return nil}
            let id=agentID(t.action.safe ? "cache":"view",t.path)
            var reason=r.lock ?? usage.lock(t)
            let binary:String?
            switch t.action {
            case .npm: binary="/opt/homebrew/bin/npm"
            case .pip: binary="/opt/homebrew/bin/pip3"
            case .go: binary="/opt/homebrew/bin/go"
            default: binary=nil
            }
            if let binary,!fm.isExecutableFile(atPath:binary) {reason=reason ?? "缺少官方清理工具"}
            if !t.action.safe {reason=reason ?? "仅供分析，需要在应用中复核"}
            if r.partial || r.size<=0 || r.inode==0 {reason=reason ?? "占用不完整或为空"}
            var info:JSONObject=["name":t.name,"path":t.short,"impact":t.impact,"action":t.action.label,
                                 "partial":r.partial,"description":t.hint]
            info["lock"]=reason
            info["modified"]=r.modified.map(agentDate)
            if !r.partial,let previous=last?.sizes[t.path] {info["deltaBytes"]=r.size-previous}
            guard reason==nil,t.action.safe,let s=metadata(t.path),s.st_mode & S_IFMT==S_IFDIR,
                  let modified=r.modified else {
                return AgentItem(id:id,bytes:r.size,detail:info,fingerprint:nil,perform:nil)
            }
            let stamp="\(s.st_dev):\(r.inode):\(modified.timeIntervalSince1970):\(s.st_ctimespec.tv_sec):\(s.st_ctimespec.tv_nsec):\(r.size)"
            return AgentItem(id:id,bytes:r.size,detail:info,fingerprint:stamp,perform:{try execute(t,expected:r)})
        }.sorted{$0.bytes==$1.bytes ? $0.id<$1.id:$0.bytes>$1.bytes}
    }

    static func trees(discover:Bool=false, ids:Set<String>?=nil, measure:Bool=false,
                      verify:Bool=false) throws -> ([AgentItem],Int) {
        let prefs=UserDefaults.standard
        let inspector=TreeInspector(host:prefs.string(forKey:"treeHost") ?? "",cli:verify ? TreeInspector.findCLI():nil)
        let days=prefs.integer(forKey:"idleCacheDays")
        let policy=IdlePolicy(days:IdlePolicy.thresholds.contains(days) ? days:30,inspector:inspector)
        let discovery=GitDiscovery()
        let cached=prefs.stringArray(forKey:"gitRegistryCache") ?? []
        var paths=[String]()
        try discovery.run(inspector:inspector,cached:cached,cachedOnly:!discover) { path in
            if ids?.contains(agentID("tree",path)) ?? true { paths.append(path) }
        }
        if discover {
            prefs.set(Array(discovery.registries.union(cached)).sorted(),forKey:"gitRegistryCache")
        }
        if paths.isEmpty {return ([],discovery.skipped+discovery.missing)}
        let activity=try SessionIndex().directoryActivity()
        let usage=Usage()
        let footprints=(try? snapshot("TreeSizes.json",[String:TreeFootprint].self)) ?? [:]
        let rows=parallelMap(paths) { path -> AgentItem in
            let row=policy.review(path,usage:usage,sessions:activity)
            let id=agentID("tree",path)
            let sameDisk=metadata(path)?.st_dev==metadata(home)?.st_dev
            let lock=sameDisk ? row.reason:"不在启动盘"
            var info:JSONObject=["name":row.label,"path":row.short,"idleThresholdDays":policy.days,
                "impact":"仅清理下列可重建依赖，保留分支、工作树和源码。再次使用时需要重装。",
                "folders":row.folders.map{["relative":$0.relative,"bytes":$0.bytes] as JSONObject},
                "dependenciesBytes":row.bytes,"mergeChecked":verify]
            info["lock"]=lock
            info["lastActivity"]=row.last.map{agentDate(Date(timeIntervalSince1970:Double($0)))}
            info["branch"]=row.tree?.branch
            info["head"]=row.tree?.head
            info["lastCommit"]=row.commitTime.map{agentDate(Date(timeIntervalSince1970:Double($0)))}
            info["mergeStatus"]=verify ? "无法核实":"未查询"
            info["detached"]=row.tree.map{$0.branch==nil}
            let size=measure ? TreeFootprint.read(path) : footprints[path]
            if let size,size.belongs(to:path) {
                info["treeBytes"]=size.bytes
                info["exclusiveTreeBytes"]=size.exclusive
                info["partial"]=size.partial
                info["measuredAt"]=agentDate(size.measured)
                info["largestDirectory"]=size.largest
            }
            if ids?.count==1 || verify {
                let check=verify ? inspector.evaluate(path,usage:usage,activity:activity):nil
                let impact=check?.impact ?? inspector.inspectImpact(path,usage:usage)
                info["mergeEvidence"]=check?.proof?.label
                if let check {info.merge(check.gitFields){_,new in new}}
                info["treeRemovalLock"]=check?.reason
                info["treeRemovalImpact"]=impact.consequence
                info["gitStatusComplete"]=impact.complete
                info["trackedChanges"]=impact.tracked
                info["untrackedFiles"]=impact.untracked
                info["inUse"]=impact.inUse
                info["treeRemovalViaAgent"]=false
            }
            guard row.ready,sameDisk,row.bytes>0,let tree=row.tree else {
                return AgentItem(id:id,bytes:row.bytes,detail:info,fingerprint:nil,perform:nil)
            }
            let stamp="\(policy.days):\(tree.inode):\(tree.head):\(tree.branch ?? ""):\(row.last ?? 0):\(row.folders)"
            return AgentItem(id:id,bytes:row.bytes,detail:info,fingerprint:digest(Data(stamp.utf8)),perform:{
                let removed=try policy.remove(row)
                return "已清理 \(removed.count) 处依赖"
            })
        }
        return (rows.sorted{$0.bytes==$1.bytes ? $0.id<$1.id:$0.bytes>$1.bytes},discovery.skipped+discovery.missing)
    }

    static func sessions(_ args:JSONObject) throws -> JSONObject {
        let index=SessionIndex()
        let inventory=try index.scan()
        let graph=inventory.graph
        let id=args["id"] as? String
        let days=args["days"] as? Int ?? 0
        let rows=inventory.rows.filter { row in
            if let id {return agentID("session",row.id)==id}
            return row.days>=days
        }.sorted{$0.bytes==$1.bytes ? $0.id<$1.id:$0.bytes>$1.bytes}
        if id != nil && rows.isEmpty {throw Problem("会话或工作目录 ID 不存在")}
        if args["files"] as? Bool==true {
            guard id != nil,let row=rows.first,row.part == .scratch else {throw Problem("请指定工作目录的 session ID")}
            let listing=try WorkFilePolicy(item:row,index:index).read()
            var result=page(listing.files,args) { file in
                var info:JSONObject=["relative":file.relative,"bytes":file.bytes,"eligible":false,"modified":agentDate(file.date)]
                info["exclusiveBytes"]=file.exclusive
                info["lock"]=file.lock
                return info
            }
            result["skipped"]=listing.skipped
            result["partial"]=listing.incomplete
            return result
        }
        var result=page(rows,args) { row in
            var info:JSONObject=["id":agentID("session",row.id),"kind":row.part.rawValue,"bytes":row.bytes,
                "idleDays":row.days,"archived":row.archived,"eligible":false,"relations":graph.relationLabel(row),
                "sharedCount":graph.sharedIDs(row).count,"lastActivity":agentDate(row.date)]
            if !row.repositories.isEmpty {
                info["manualReviewOnly"]=true
                info["repositoryRisk"]=row.repositoryRisk
                info["repositories"]=row.repositories.map{["path":$0.relative,"summary":$0.summary]}
            }
            if row.needsDecision && inventory.protectionError==nil {
                info["eligible"]=true
                info["warning"]=row.caution
                info["action"]="仅将 work 移入废纸篓，保留对话、目标和 outputs。需单独授权。"
            }
            info["lock"]=row.lock ?? inventory.protectionError ?? (row.days<7 ? "最近 7 天有活动":nil)
            if id != nil || args["titles"] as? Bool==true {info["title"]=graph.title(for:row)}
            if id != nil {
                info["path"]=row.short
                info["related"]=(graph.related(row)+graph.peers(row)).prefix(50).map{link in
                    ["id":agentID("session",link.id),"role":link.role,"title":graph.title(link.id)]
                }
                info["workID"]=graph.workItem(row).map{agentID("session",$0.id)}
                info["outputBytes"]=graph.folder(row)?.output.bytes
            }
            return info
        }
        result["missing"]=inventory.missing
        result["otherBytes"]=["history":inventory.history,"backups":inventory.backups,"unassignedLogs":inventory.unassigned,
                              "generated":inventory.generated,"outputs":inventory.outputBytes]
        result["warning"]=inventory.protectionError
        result["impact"]="仅分析，不读取对话正文。工作目录可能被多个会话共用，不包含同级 outputs。"
        return result
    }

    static func page<T>(_ rows:[T],_ args:JSONObject,_ transform:(T)->JSONObject) -> JSONObject {
        let offset=args["offset"] as? Int ?? 0,limit=args["limit"] as? Int ?? 20
        let items=rows.dropFirst(offset).prefix(limit).map(transform)
        var result:JSONObject=["items":items,"total":rows.count]
        if offset+items.count<rows.count {result["nextOffset"]=offset+items.count}
        return result
    }
}
