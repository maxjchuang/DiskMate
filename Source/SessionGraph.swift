import Foundation

struct FolderImpact {
    struct Counts {
        let files:Int64
        let bytes:Int64
        let incomplete:Bool
    }
    let work:Counts
    let output:Counts
}

struct SessionLink:Identifiable {
    let id:String
    let role:String
}

struct SessionGraph {
    private var titles=[String:String]()
    private var dates=[String:Int64]()
    private var archived=Set<String>()
    private var parents=[String:Set<String>]()
    private var children=[String:Set<String>]()
    private var workspace=[String:String]()
    private var members=[String:[String]]()
    private var attachments=[String:[String]]()
    private(set) var logs=[String:SessionItem]()
    private(set) var workItems=[String:SessionItem]()
    var folders=[String:FolderImpact]()

    private func cleaned(_ text:String) -> String {
        text.split(whereSeparator:\.isWhitespace).joined(separator:" ")
    }
    mutating func build(metadata:[[String]],edges:[[String]],titles display:[[String]],agents:[[String]],
                        attachments files:[[String]],project:(String)->String?) {
        let names=Dictionary(display.map{($0[0],cleaned($0[1]))},uniquingKeysWith:{a,_ in a})
        let nicknames=Dictionary(agents.map{($0[0],cleaned($0[1]))},uniquingKeysWith:{a,_ in a})
        for edge in edges where edge[0] != edge[1] {
            parents[edge[1],default:[]].insert(edge[0])
            children[edge[0],default:[]].insert(edge[1])
        }
        for row in metadata {
            let id=row[0]
            let choices=[names[id] ?? "",cleaned(row[3]),nicknames[id] ?? ""]
            let label=choices.first{!$0.isEmpty} ?? "未命名会话 "+String(id.suffix(8))
            if let nick=nicknames[id],!nick.isEmpty,!label.hasPrefix(nick),parents[id] != nil {
                titles[id]=nick+" · "+label
            } else {titles[id]=label}
            dates[id]=Int64(row[4]) ?? 0
            if row[5]=="1" {archived.insert(id)}
            if !row[2].isEmpty {
                let key=project(row[2]) ?? row[2]
                workspace[id]=key
                members[key,default:[]].append(id)
            }
        }
        let labels=["browser_preview":"浏览器预览","linked_worktree":"关联工作树","worktree":"工作树","pull_request":"PR"]
        for file in files {
            attachments[file[0],default:[]].append(labels[file[1]] ?? "其他关联")
        }
    }
    mutating func finish(_ items:[SessionItem]) {
        for item in items where item.part == .scratch {workItems[item.id]=item}
        for item in items where item.part == .conversation {
            logs[item.id]=item
            dates[item.id]=item.last
        }
        for key in Array(members.keys) {
            members[key]=ordered(members[key] ?? [])
        }
    }
    private func ordered(_ ids:[String]) -> [String] {
        ids.sorted {a,b in
            let mainA=parents[a]==nil,mainB=parents[b]==nil
            if mainA != mainB {return mainA}
            let da=dates[a] ?? 0,db=dates[b] ?? 0
            return da==db ? a<b : da>db
        }
    }
    func title(_ id:String) -> String {titles[id] ?? "索引缺失 · "+String(id.suffix(8))}
    func title(for item:SessionItem) -> String {
        if item.part == .conversation {return title(item.id)}
        guard let id=sharedIDs(item).first else {return item.title}
        return title(id)
    }
    func sharedIDs(_ item:SessionItem) -> [String] {
        if item.part == .scratch {return members[item.cwd] ?? item.ids}
        guard let key=workspace[item.id] else {return []}
        return members[key] ?? []
    }
    func workItem(_ item:SessionItem) -> SessionItem? {
        guard item.part == .conversation,let key=workspace[item.id] else {return nil}
        return workItems[key+"/work"]
    }
    func folder(_ item:SessionItem) -> FolderImpact? {
        let key=item.part == .scratch ? item.cwd:workspace[item.id]
        return key.flatMap{folders[$0]}
    }
    func related(_ item:SessionItem) -> [SessionLink] {
        if item.part == .scratch {
            return sharedIDs(item).map {id in
                SessionLink(id:id,role:parents[id] != nil ? "子会话" : (children[id] != nil ? "主会话":"关联会话"))
            }
        }
        var result=[SessionLink]()
        var seen:Set<String>=[item.id]
        func append(_ ids:[String],_ role:String) {
            for id in ids where seen.insert(id).inserted {result.append(SessionLink(id:id,role:role))}
        }
        append(ordered(Array(parents[item.id] ?? [])),"父会话")
        append(ordered(Array(children[item.id] ?? [])),"子会话")
        var cursor=0
        while cursor<result.count {
            let link=result[cursor]
            if link.role != "父会话" {append(ordered(Array(children[link.id] ?? [])),"下级会话")}
            cursor+=1
        }
        return result
    }
    func peers(_ item:SessionItem) -> [SessionLink] {
        guard item.part == .conversation else {return []}
        let direct=Set(related(item).map(\.id)).union([item.id])
        return sharedIDs(item).filter{!direct.contains($0)}.map{SessionLink(id:$0,role:"同目录")}
    }
    func relationLabel(_ item:SessionItem) -> String {
        if item.part == .scratch {return "\(sharedIDs(item).count) 个关联会话"}
        var parts=[String]()
        if let count=parents[item.id]?.count {parts.append("\(count) 个父会话")}
        if let count=children[item.id]?.count {parts.append("\(count) 个子会话")}
        let count=sharedIDs(item).count
        if count>1 {parts.append("同目录共 \(count) 条")}
        return parts.isEmpty ? "独立会话":parts.joined(separator:" · ")
    }
    func matches(_ item:SessionItem,_ query:String) -> Bool {
        if query.isEmpty {return true}
        let fields=[item.path,item.cwd,item.id,item.title,title(for:item)]
        if fields.contains(where:{$0.localizedCaseInsensitiveContains(query)}) {return true}
        return related(item).contains{link in
            link.id.localizedCaseInsensitiveContains(query) || title(link.id).localizedCaseInsensitiveContains(query)
        }
    }
    func status(_ id:String) -> String {
        let date=dates[id].map{Date(timeIntervalSince1970:Double($0)).formatted(date:.abbreviated,time:.shortened)} ?? "时间未知"
        let state=archived.contains(id) ? "已归档":"未归档"
        return state+" · "+date
    }
    func linkedResources(_ id:String) -> String {
        let groups=Dictionary(grouping:attachments[id] ?? [],by:{$0})
        return groups.keys.sorted().map{$0+" × "+String(groups[$0]?.count ?? 0)}.joined(separator:"，")
    }
}
