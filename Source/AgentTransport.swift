import Foundation

enum AgentTransport {
    struct Tool {
        let name:String
        let description:String
        let options:[String]
        let required:[String]
        init(_ name:String,_ description:String,_ options:[String]=[],_ required:[String]=[]) {
            self.name=name; self.description=description; self.options=options; self.required=required
        }
        var json:JSONObject {
            var fields=Dictionary(uniqueKeysWithValues:options.map{($0,field($0))})
            if name=="large" {fields["id"]?["maxLength"]=200}
            let schema:JSONObject=["type":"object","properties":fields,
                                   "required":required,"additionalProperties":false]
            let readOnly = !["execute","plan","worktrees"].contains(name)
            return ["name":"diskmate_"+name,"description":description,"inputSchema":schema,
                    "annotations":["readOnlyHint":readOnly,"destructiveHint":name=="execute",
                                   "openWorldHint":["worktrees","large"].contains(name),"idempotentHint":readOnly]]
        }
    }
    static let paging=["limit","offset"]
    static let tools=[
        Tool("trends","按 1、24 或 168 小时查询可用空间、虚拟内存、应用写入、内存榜、目录增长与本地自动归因。缺失的采样不能当作零。",["hours"]),
        Tool("lark","只读统计飞书占用。candidates 单列普通 HTTP 和编译缓存，需明确授权并指定 ID。网页离线存储、聊天和附件受保护。"),
        Tool("status","读取启动盘真实可用字节、总量、虚拟内存和版本。"),
        Tool("scan","并发扫描高频大户，返回清理影响、不可处理的原因和相对上次体检的增减。full 加入慢速目录，safe 仅核查可重建缓存。",["full","safe"]+paging),
        Tool("large","列出大项及 ID。days 筛选至少闲置的整天数，快照目录为估算。传 id 实测该项、直接子项和保留建议。snapshot 仅查快照。按最后活跃时间返回关联会话与风险。titles 附带标题，sessionOffset 翻页。verify 对指定工作树查询 MR/PR。全程只读。",["id","titles","snapshot","sessionOffset","verify","days"]+paging),
        Tool("analyze","按 scan 返回的 ID 实时重查影响、体积、占用与保护状态。",["id"],["id"]),
        Tool("worktrees","核对已登记的 Git 工作树。bytes 只计可重建依赖。discover 刷新本机登记缓存，measure 实测整树，verify 仅针对一个 ID 并可能联系 MR/PR 服务。",["id","measure","discover","verify"]+paging),
        Tool("sessions","只读分析 Codex 工作目录和会话，eligible 的受阻归档工作目录须单独授权，不读取对话正文。按 ID 返回标题及关联关系。files 仅列出指定工作目录文件。",["id","days","titles","files"]+paging),
        Tool("plan","生成十分钟有效的单次清理计划，不清理。默认仅可重建缓存。ids 可指定缓存或已核验的闲置工作树依赖。飞书缓存只接受明确授权的 lark-http 或 lark-code ID。已授权的受阻归档工作目录只能单独传一个 session ID，不能搭配目标。target 为额外释放字节，minimumFree 为期望可用字节。",["ids","target","minimumFree"]),
        Tool("execute","仅在用户已授权方案对应范围后传 confirm=true。清理计划中的缓存或闲置依赖，单独指定的受阻归档工作目录仅移入废纸篓，执行前复核，失败即停。不可传路径。",["plan","confirm"],["plan","confirm"]),
        Tool("history","读取最近 60 次应用体检空间和最近 20 次 Agent 执行结果。")
    ]
    static func field(_ name:String) -> JSONObject {
        switch name {
        case "id","plan": return ["type":"string","minLength":1,"maxLength":80]
        case "ids": return ["type":"array","minItems":1,"maxItems":64,"uniqueItems":true,"items":field("id")]
        case "target","minimumFree": return ["type":"integer","minimum":1,"maximum":9_000_000_000_000_000,"description":"字节，1 GB = 1000000000"]
        case "hours": return ["type":"integer","enum":[1,24,168],"minimum":1,"maximum":168]
        case "limit": return ["type":"integer","minimum":1,"maximum":100]
        case "offset","days","sessionOffset": return ["type":"integer","minimum":0,"maximum":10_000_000]
        default: return ["type":"boolean"]
        }
    }
    static func validate(_ tool:Tool,_ args:JSONObject) throws {
        guard Set(args.keys).isSubset(of:tool.options),Set(tool.required).isSubset(of:args.keys) else {throw Problem("参数缺失或不支持")}
        func isID(_ value:String)->Bool {
            value.utf8.count<=(tool.name=="large" ? 200:80) && value.allSatisfy{$0.isASCII && ($0.isLetter || $0.isNumber || $0=="-")} && !value.isEmpty
        }
        for (key,value) in args {
            let schema=field(key)
            switch schema["type"] as? String {
            case "string":
                guard let id=value as? String,isID(id) else {throw Problem("无效 ID")}
            case "integer":
                guard let n=value as? NSNumber,CFGetTypeID(n) != CFBooleanGetTypeID(),
                      let i=value as? Int,i >= schema["minimum"] as! Int,i <= schema["maximum"] as! Int else {throw Problem("整数参数超出范围")}
            case "array":
                guard let ids=value as? [String], (1...64).contains(ids.count),Set(ids).count==ids.count,
                      ids.allSatisfy(isID) else {throw Problem("需要 1 至 64 个不同的 ID")}
            default:
                guard let n=value as? NSNumber,CFGetTypeID(n)==CFBooleanGetTypeID() else {throw Problem("需要布尔值")}
            }
        }
    }
    static func call(_ name:String,_ args:JSONObject) throws -> JSONObject {
        guard let tool=tools.first(where:{$0.name==name}) else {throw Problem("未知工具")}
        try validate(tool,args)
        let id=args["id"] as? String
        func flag(_ key:String)->Bool {args[key] as? Bool == true}
        switch name {
        case "trends":
            let hours=args["hours"] as? Int ?? 1
            guard [1,24,168].contains(hours) else {throw Problem("请指定 1、24 或 168 小时")}
            return TrendStore.load().report(hours:hours,at:Date())
        case "lark":
            let sizes=LarkMeter.measure()
            let rows=WatchRoot.lark.map{ root -> JSONObject in
                var info:JSONObject=["name":root.name,"eligible":false,"category":root.group,"key":root.id]
                info["bytes"]=sizes[root.id]
                return info
            }
            return ["items":rows,"measuredAt":agentDate(Date()),"partial":sizes.count<rows.count,
                    "candidates":LarkCache.review().map{$0.json},
                    "notice":"items 为只读汇总。candidates 是普通与脚本缓存的子集，不能重复相加。请先退出飞书，明确授权后再按 ID 规划。"]
        case "status": return try Agent.status()
        case "scan":
            guard !flag("full") || !flag("safe") else {throw Problem("full 和 safe 不能同时使用")}
            let items=Agent.caches(full:flag("full"),safeOnly:flag("safe"))
            var result=Agent.page(items,args){$0.json}
            result["disk"]=try Agent.status()
            result["eligibleBytes"]=items.filter{$0.eligible}.reduce(Int64(0)){$0+$1.bytes}
            result["full"]=flag("full")
            result["safeOnly"]=flag("safe")
            return result
        case "analyze":
            guard let id,let item=Agent.caches(full:true,ids:[id]).first else {throw Problem("项目已消失或 ID 不存在")}
            return item.json
        case "large": return try LargeLookup.query(args)
        case "worktrees":
            guard !flag("verify") || id != nil else {throw Problem("远端核验必须提供单个工作树 ID")}
            let (rows,missed)=try Agent.trees(discover:flag("discover"),ids:id.map{Set([$0])},measure:flag("measure"),verify:flag("verify"))
            if id != nil && rows.isEmpty {throw Problem("未找到工作树，请刷新登记")}
            var result=Agent.page(rows,args){$0.json}
            result["skipped"]=missed
            result["scope"]=flag("discover") ? "本地可写磁盘":"已知 Git 登记目录，discover 可发现新仓库"
            return result
        case "sessions": return try Agent.sessions(args)
        case "plan": return try AgentPlans.make(args)
        case "execute": return try AgentPlans.executePlan(args)
        default: return try AgentPlans.history()
        }
    }

    static func json(_ object:JSONObject) -> String {
        guard let data=try? JSONSerialization.data(withJSONObject:object,options:[.sortedKeys,.withoutEscapingSlashes]) else {
            return #"{"error":"无法编码结果"}"#
        }
        return String(decoding:data,as:UTF8.self)
    }
    static func send(_ object:JSONObject) {
        FileHandle.standardOutput.write(Data((json(object)+"\n").utf8))
    }
    static func start(_ argv:[String]) -> Int32 {
        if argv==["mcp"] {serve();return 0}
        if argv==["--version"] {print(appVersion);return 0}
        if argv.isEmpty || argv==["help"] || argv==["--help"] {
            print("DiskMate "+appVersion+"   diskmate <command> [--json]")
            for t in tools {print(t.name+" "+t.options.map{"--"+$0}.joined(separator:" ")+"\n    "+t.description)}
            print("diskmate mcp   启动 stdio 服务\n示例  diskmate plan --target 50GB   |   diskmate plan --ids ID1,ID2\n      diskmate execute --plan PLAN_ID --confirm")
            return 0
        }
        do {
            var args=JSONObject(),index=1
            while index<argv.count {
                let flag=argv[index]
                index+=1
                if flag=="--json" {continue}
                guard flag.hasPrefix("--") else {throw Problem("参数须以 -- 开头")}
                let key=flag=="--minimum-free" ? "minimumFree":String(flag.dropFirst(2))
                guard args[key]==nil else {throw Problem("重复参数")}
                let type=field(key)["type"] as? String
                if type=="boolean" {args[key]=true;continue}
                guard index<argv.count else {throw Problem("缺少参数值")}
                let value=argv[index]
                index+=1
                if type=="integer" {
                    if ["target","minimumFree"].contains(key),value.hasSuffix("GB"),
                       let n=Double(value.dropLast(2)),n.isFinite,n>0,n<=9_000_000 {
                        args[key]=Int((n*1e9).rounded(.up))
                    } else if let i=Int(value) {args[key]=i}
                    else {throw Problem("请使用字节整数或 GB")}
                } else if key=="ids" {args[key]=value.components(separatedBy:",")}
                else {args[key]=value}
            }
            let result=try call(argv[0],args)
            send(result)
            return result["ok"] as? Bool == false ? 1:0
        } catch {send(["error":error.localizedDescription]);return 1}
    }

    // Newline-delimited JSON-RPC over stdio. No socket, shell or arbitrary file APIs.
    private static func serve() {
        var initialized=false,ready=false
        while let line=readLine() {
            autoreleasepool {
                var id:Any=NSNull()
                func reply(_ result:JSONObject) {send(["jsonrpc":"2.0","id":id,"result":result])}
                func fail(_ code:Int,_ message:String) {send(["jsonrpc":"2.0","id":id,"error":["code":code,"message":message]])}
                guard line.utf8.count<1_048_576,let raw=try? JSONSerialization.jsonObject(with:Data(line.utf8),options:.fragmentsAllowed) else {fail(-32700,"Parse error");return}
                guard let request=raw as? JSONObject,request["jsonrpc"] as? String=="2.0",let method=request["method"] as? String else {fail(-32600,"Invalid Request");return}
                guard let requestID=request["id"] else {
                    if initialized && method=="notifications/initialized" {ready=true}
                    return
                }
                guard requestID is String || (requestID is Int && CFGetTypeID(requestID as CFTypeRef) != CFBooleanGetTypeID()) else {fail(-32600,"Invalid ID");return}
                id=requestID
                let params=request["params"] as? JSONObject ?? [:]
                if method=="ping" {reply([:]);return}
                if method=="initialize" {
                    guard !initialized,let version=params["protocolVersion"] as? String else {fail(-32602,"Invalid initialize");return}
                    let supported=["2025-11-25","2025-06-18","2025-03-26","2024-11-05"]
                    initialized=true
                    reply(["protocolVersion":supported.contains(version) ? version:supported[0],"capabilities":["tools":JSONObject()],
                           "serverInfo":["name":"diskmate","version":appVersion]])
                    return
                }
                guard ready else {fail(-32002,"Server not initialized");return}
                if method=="tools/list" {reply(["tools":tools.map{$0.json}]);return}
                guard method=="tools/call" else {fail(-32601,"Method not found");return}
                guard let name=params["name"] as? String,tools.contains(where:{"diskmate_"+$0.name==name}),
                      let args=(params["arguments"] ?? JSONObject()) as? JSONObject else {fail(-32602,"Unknown tool or invalid arguments");return}
                do {
                    let result=try call(String(name.dropFirst("diskmate_".count)),args)
                    reply(["content":[["type":"text","text":json(result)]],"structuredContent":result,"isError":result["ok"] as? Bool==false])
                } catch {
                    reply(["content":[["type":"text","text":error.localizedDescription]],"isError":true])
                }
            }
        }
    }
}
