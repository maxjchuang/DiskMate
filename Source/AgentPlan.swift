import Foundation

// Only identities and measurements cross the plan boundary. An executable
// action can be obtained only by rediscovering its live catalog or Git row.
private struct AgentPlan:Codable {
    struct Entry:Codable {
        let id:String
        let fingerprint:String
        let bytes:Int64
    }
    let nonce:UUID
    let version:String
    let created:Date
    let target:Int64?
    let minimumFree:Int64?
    let entries:[Entry]
}

enum AgentPlans {
    static let directory=Agent.support.appendingPathComponent("Agent",isDirectory:true)
    static func withLock<T>(_ action:() throws -> T) throws -> T {
        guard directory.resolvingSymlinksInPath().path==directory.path else {throw Problem("计划目录异常")}
        try fm.createDirectory(at:directory,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        let fd=open(directory.path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC)
        guard fd>=0 else {throw Problem("无法打开计划目录")}
        defer {close(fd)}
        var s=stat()
        guard fstat(fd,&s)==0,s.st_uid==getuid(),s.st_mode & 0o077==0,
              flock(fd,LOCK_EX|LOCK_NB)==0 else {throw Problem("有其他清理正在进行，或计划目录权限异常")}
        return try action()
    }
    private static func candidates(_ ids:[String]?) throws -> [AgentItem] {
        var rows=[AgentItem]()
        if ids?.contains(where:{$0.hasPrefix("cache-")}) ?? true {
            rows=Agent.caches(ids:ids.map{Set($0)},safeOnly:true)
        }
        guard let ids else {return rows.filter{$0.eligible}}
        if ids.contains(where:{$0.hasPrefix("session-")}) {
            guard ids.count==1,let id=ids.first else {throw Problem("工作目录须单独复核")}
            let index=SessionIndex()
            let scan=try index.scan()
            guard scan.protectionError==nil,let item=scan.rows.first(where:{
                $0.needsDecision && $0.archived && $0.ids.count==1 && $0.days>=30 && agentID("session",$0.id)==id
            }) else {throw Problem("仅可处理单一已归档、目标受阻、闲置至少 30 天且通过检查的 work 目录")}
            let stamp="\(item.ids[0]):\(item.inode):\(item.modified):\(item.last):\(item.blockedGoalStamp ?? 0)"
            let detail:JSONObject=["path":item.short,"idleDays":item.days,"action":"将整个 work 移入废纸篓",
                "impact":"目标仍受阻。续做可能需重建。保留对话、目标及 outputs，清空废纸篓前通常不释放空间。"]
            return [AgentItem(id:id,bytes:item.bytes,detail:detail,fingerprint:digest(Data(stamp.utf8)),perform:{
                try cleanSession(item,days:30,index:index,server:nil)
            })]
        }
        if ids.contains(where:{$0.hasPrefix("tree-")}) {
            rows += try Agent.trees(ids:Set(ids)).0
        }
        if ids.contains(where:{$0.hasPrefix("lark-")}) {
            rows += LarkCache.review()
        }
        return try ids.map {id in
            guard let item=rows.first(where:{$0.id==id}),item.eligible else {
                throw Problem("项目已变化、受保护、占用中或不可执行，已拒绝整份计划")
            }
            return item
        }
    }
    private static func save(_ data:Data,to file:URL) throws {
        try data.write(to:file,options:.atomic)
    }
    static func make(_ args:JSONObject,matching reviewed:[AgentItem]?=nil) throws -> JSONObject {
        let ids=args["ids"] as? [String]
        let target=args["target"] as? Int
        let goal=args["minimumFree"] as? Int
        guard (target==nil || goal==nil),target != nil || goal != nil || ids != nil else {
            throw Problem("指定 target、minimumFree 或明确的 IDs，两个空间目标不能同时使用")
        }
        if let goal,ids==nil {
            let free=try Agent.disk().free
            if free>=goal {return ["beforeFreeBytes":free,"neededBytes":0,"items":[],"nominalBytes":0,"estimatedShortfallBytes":0,"notice":"已达到可用空间目标"]}
        }
        if ids?.contains(where:{$0.hasPrefix("session-")})==true && (target != nil || goal != nil) {
            throw Problem("移入废纸篓不保证释放空间，请仅指定一个工作目录 ID")
        }
        let rows=try candidates(ids)
        if let reviewed {
            guard reviewed.count==rows.count,zip(reviewed,rows).allSatisfy({
                $0.id==$1.id && $0.fingerprint==$1.fingerprint && $0.bytes==$1.bytes
            }) else {throw Problem("勾选后缓存已变化，请重新检查")}
        }
        let before=try Agent.disk().free
        let needed=target.map{Int64($0)} ?? goal.map{max(0,Int64($0)-before)}
        var selected=[AgentItem](),nominal:Int64=0
        for row in rows {
            if let needed,nominal>=needed {break}
            guard selected.count<64 else {break}
            selected.append(row)
            nominal+=row.bytes
        }
        var result:JSONObject=["items":selected.map{$0.json},"beforeFreeBytes":before,"nominalBytes":nominal,
                               "notice":"仅生成计划。标称体积不保证等于实际释放量。"]
        result["neededBytes"]=needed
        result["estimatedShortfallBytes"]=needed.map{max(0,$0-nominal)}
        if selected.isEmpty {
            result["notice"]=needed==0 ? "已达到可用空间目标":"没有符合保护规则的可执行项目"
            return result
        }
        let plan=AgentPlan(nonce:UUID(),version:appVersion,created:Date(),target:target.map{Int64($0)},
                           minimumFree:goal.map{Int64($0)},entries:selected.map{
            AgentPlan.Entry(id:$0.id,fingerprint:$0.fingerprint!,bytes:$0.bytes)
        })
        let data=try JSONEncoder().encode(plan)
        let key=digest(data)
        try withLock {
            for name in children(directory.path) where matches(name,#"^[a-f0-9]{64}\.plan$"#) {
                let file=directory.appendingPathComponent(name)
                if let s=metadata(file.path),s.st_mode & S_IFMT==S_IFREG,
                   Date().timeIntervalSince1970-Double(s.st_mtimespec.tv_sec)>600 { _=unlink(file.path) }
            }
            try save(data,to:directory.appendingPathComponent(key+".plan"))
        }
        result["plan"]=key
        result["expiresAt"]=agentDate(plan.created.addingTimeInterval(600))
        return result
    }
    private static var historyURL:URL {directory.appendingPathComponent("history.json")}
    static func history() throws -> JSONObject {
        let url=historyURL
        var changes=[JSONObject]()
        if metadata(url.path) != nil {
            guard url.resolvingSymlinksInPath().path==url.path,
                  let old=try JSONSerialization.jsonObject(with:Data(contentsOf:url)) as? [JSONObject] else {
                throw Problem("执行记录不可读")
            }
            changes=old
        }
        let scans=(try? Agent.snapshot("Checks.json",[Snapshot].self)) ?? []
        return ["executions":changes,"checks":scans.reversed().map{["date":agentDate($0.date),"freeBytes":$0.free] as JSONObject}]
    }
    static func executePlan(_ args:JSONObject) throws -> JSONObject {
        guard args["confirm"] as? Bool==true,let key=args["plan"] as? String,
              matches(key,#"^[a-f0-9]{64}$"#),key.utf8.count==64 else {throw Problem("须提供有效计划和明确执行确认")}
        return try withLock {
            let file=directory.appendingPathComponent(key+".plan")
            guard let s=metadata(file.path),s.st_uid==getuid(),s.st_mode & S_IFMT==S_IFREG,
                  s.st_nlink==1,s.st_size<131072,
                  let data=try? Data(contentsOf:file),digest(data)==key,
                  let plan=try? JSONDecoder().decode(AgentPlan.self,from:data),
                  plan.version==appVersion, (0..<600).contains(-plan.created.timeIntervalSinceNow),
                  (1...64).contains(plan.entries.count),
                  Set(plan.entries.map(\.id)).count==plan.entries.count else {throw Problem("计划无效、已过期或已使用，请重新规划")}
            let rows=try candidates(plan.entries.map(\.id))
            for (row,entry) in zip(rows,plan.entries) {
                guard row.fingerprint==entry.fingerprint,row.bytes==entry.bytes else {throw Problem("计划中的项目已变化，未执行")}
            }
            let before=try Agent.disk().free
            let needed=plan.target ?? plan.minimumFree.map{max(0,$0-before)}
            var after=before
            var records=[JSONObject](),nominal:Int64=0
            let previous=try history()["executions"] as? [JSONObject] ?? []
            guard (0..<600).contains(-plan.created.timeIntervalSinceNow),unlink(file.path)==0 else {throw Problem("不能使用此计划")}
            var complete=true
            for row in rows {
                if let needed,after-before>=needed {break}
                guard let action=row.perform, -plan.created.timeIntervalSinceNow<600 else {complete=false;break}
                do {
                    let message=try action()
                    records.append(["id":row.id,"ok":true,"message":message,"nominalBytes":row.bytes])
                    nominal+=row.bytes
                } catch {
                    records.append(["id":row.id,"ok":false,"message":error.localizedDescription])
                    complete=false
                }
                guard let d=Disk.read() else {complete=false;break}
                after=d.free
                if !complete {break}
            }
            var report:JSONObject=["timestamp":agentDate(Date()),"ok":complete,"results":records,
                                  "nominalBytes":nominal,"beforeFreeBytes":before,"unattempted":rows.count-records.count]
            if let free=Disk.read()?.free {
                report["afterFreeBytes"]=free
                report["actualDeltaBytes"]=free-before
                report["goalReached"]=needed.map{free-before >= $0}
            } else {report["ok"]=false; report["warning"]="无法核实清理后空间"}
            do {
                let entries=Array(([report]+previous).prefix(20))
                try save(JSONSerialization.data(withJSONObject:entries),to:historyURL)
            } catch {report["warning"]="执行记录写入失败，请保留此报告"}
            return report
        }
    }
}
