import Foundation

struct LinkedTree: Equatable {
    let path:String
    let admin:String
    let common:String
    let head:String
    let branch:String?
    let inode:ino_t
}

struct Checkout: Equatable {
    let path: String
    let main: String
    let repository: String
    let branch: String?
    let source: String
    let head: String
    let inode: ino_t
    let admin: String
    let provider: MergeProvider
}

enum MergeProvider:String {case codebase="MR", github="PR", local="Git"}

struct MergeProof: Equatable {
    let number: Int
    let source: String
    let target: String
    let tip: String
    let url: URL?
    var provider:MergeProvider = .codebase
    var ref:String? = nil
    var mergedAt:String?
    var destination:String {ref ?? "refs/remotes/origin/"+target}
    var label:String { provider == .local ? "Git → "+target : provider.rawValue+" #"+String(number) }
}

struct TreeRow: Identifiable {
    let path: String
    var impact=TreeImpact()
    var linked:LinkedTree?
    var manualAllowed:Bool {ready || (linked != nil && impact.complete && !impact.inUse)}
    var removalEffect:String {
        if ready {return "移除工作树并尝试安全删除已合入的本地分支"}
        if linked?.branch==nil {return "游离 HEAD 没有分支保护，移除后提交可能无法找回"}
        return "只移除工作树，保留本地分支及已提交内容"
    }
    var lossSummary:String {
        var parts=["已跟踪改动 \(impact.tracked) 项","未跟踪文件 \(impact.untracked) 项"]
        if !impact.ignored.isEmpty {parts.append("忽略项包括 "+impact.ignored.prefix(3).joined(separator:"、"))}
        if impact.dependencies {parts.append("依赖及构建缓存需重建")}
        if impact.hidden {parts.append("存在冲突或隐藏改动")}
        if impact.submodules {parts.append("含子模块")}
        return parts.joined(separator:" · ")
    }
    var checkout: Checkout?
    var proof: MergeProof?
    var pending:ReviewState?
    var activity=TreeActivity()
    var mergeState:String {proof != nil ? "已核实合入":pending?.status ?? "无法核实"}
    var reviewLabel:String {proof?.label ?? pending?.label ?? "无确切记录"}

    var reason: String?
    var id: String { path }
    var ready: Bool { checkout != nil && proof != nil && reason == nil }
    var label: String {
        let url = URL(fileURLWithPath:path)
        return url.deletingLastPathComponent().lastPathComponent == "worktrees"
            ? url.lastPathComponent : url.deletingLastPathComponent().lastPathComponent+"/"+url.lastPathComponent
    }
    var short: String { path.hasPrefix(home+"/") ? "~"+path.dropFirst(home.count) : path }
}

private struct MRList: Decodable {
    struct Entry: Decodable {
        struct Version: Decodable { let Number: Int; let SourceCommitId: String }
        struct Repository: Decodable { let Path: String; let DefaultBranch: String? }
        let Number: Int
        let Status: String
        let SourceBranchName: String
        let TargetBranchName: String
        let SourceRepoId: String
        let TargetRepoId: String
        let TargetRepository: Repository?
        let MergedAt: String?
        let Versions: [Version]?
        let URL: String
    }
    let MergeRequests: [Entry]?
    let TotalCount: Int
}

struct TreeInspector {
    let host: String
    let cli: String?

    static func findCLI() -> String? {
        let root = home+"/.nvm/versions/node"
        let versions = children(root).filter { matches($0,#"^v\d+\.\d+\.\d+$"#) }
            .sorted { $0.compare($1,options:.numeric) == .orderedDescending }
        let bins = ["/opt/homebrew/bin","/usr/local/bin",home+"/.local/bin"] + versions.map{root+"/"+$0+"/bin"}
        return bins.map{$0+"/codebase"}.first{fm.isExecutableFile(atPath:$0)}
    }

    func validDirectory(_ path:String) -> Bool {
        guard path.hasPrefix("/"),path != "/",!path.contains("\n"),!path.contains("\0"),
              !path.split(separator:"/").contains(where:{[".Trash",".Trashes"].contains($0)}),
              let info=metadata(path),info.st_uid==getuid(),info.st_mode & S_IFMT == S_IFDIR,
              let canonical=realpath(path,nil) else {return false}
        defer {free(canonical)}
        guard String(cString:canonical)==path else {return false}
        var volume=statfs()
        return statfs(path,&volume)==0 && volume.f_flags & UInt32(MNT_LOCAL) != 0 &&
            volume.f_flags & UInt32(MNT_RDONLY)==0
    }

    func registered(_ common:String) throws -> [String] {
        let records=try git(common,["worktree","list","--porcelain","-z"]).components(separatedBy:"\0\0")
        return records.dropFirst().compactMap { record in
            guard record.hasPrefix("worktree "),let first=record.split(separator:"\0").first else {return nil}
            let path=String(first.dropFirst(9))
            if path.contains("\n") {return nil}
            guard path.hasPrefix("/") else {return nil}
            return path
        }
    }

    func git(_ path:String,_ arguments:[String], mutation:Bool=false) throws -> String {
        let options=["/usr/bin/git","--no-optional-locks","--no-replace-objects","-c","core.fsmonitor=false","-c","core.hooksPath=/dev/null","-C",path]
        let result=run(options+arguments,env:["GIT_TERMINAL_PROMPT":"0","GIT_NO_LAZY_FETCH":"1","GIT_CONFIG_NOSYSTEM":"1"],timeout:mutation ? 3600:60)
        guard result.ok else {throw Problem(mutation ? "Git 拒绝操作，请重新核查" : "Git 无法核实状态")}
        return result.text.hasSuffix("\n") ? String(result.text.dropLast()) : result.text
    }

    private func repository(_ path:String) throws -> (String,MergeProvider) {
        let remotes=try git(path,["remote"]).split(separator:"\n")
        guard remotes.contains("origin") else {return ("",.local)}
        let remote=try git(path,["remote","get-url","origin"])
        for (server,type) in [(host,MergeProvider.codebase),("github.com",MergeProvider.github)] where !server.isEmpty {
            let prefixes=["git@"+server+":","ssh://git@"+server+"/","https://"+server+"/"]
            guard let prefix=prefixes.first(where:{remote.hasPrefix($0)}) else {continue}
            var repo=String(remote.dropFirst(prefix.count))
            if repo.hasSuffix(".git") {repo.removeLast(4)}
            guard matchesRepo(repo) else {throw Problem("仓库地址无法核实")}
            return (repo,type)
        }
        return ("",.local)
    }

    private func matchesRepo(_ name:String) -> Bool {
        name.range(of:#"^[a-zA-Z0-9_][a-zA-Z0-9_.-]*(/[a-zA-Z0-9_][a-zA-Z0-9_.-]*)+$"#,options:.regularExpression) != nil && !name.contains("\n")
    }

    func linkedTree(_ path:String) throws -> LinkedTree {
        guard validDirectory(path), let info=metadata(path),
              let marker=metadata(path+"/.git"),marker.st_mode & S_IFMT == S_IFREG,
              try git(path,["rev-parse","--show-toplevel"])==path else {throw Problem("目录已变化或超出范围")}
        let admin=try git(path,["rev-parse","--absolute-git-dir"])
        let common=try git(path,["rev-parse","--path-format=absolute","--git-common-dir"])
        guard validDirectory(admin),validDirectory(common),
              (admin as NSString).deletingLastPathComponent==common+"/worktrees",
              !common.hasPrefix(path+"/") else {throw Problem("主仓库或登记异常")}
        let entries=try git(path,["worktree","list","--porcelain","-z"]).components(separatedBy:"\0\0")
        guard let primary=entries.first,primary.hasPrefix("worktree "),
              let first=primary.split(separator:"\0").first else {throw Problem("找不到主工作区")}
        let primaryPath=String(first.dropFirst(9))
        // Use the common Git directory for operations, including bare and
        // separate-git-dir layouts where no ordinary main checkout exists.
        guard primaryPath != path, !path.hasPrefix(common+"/"),
              !entries.contains(where:{$0.hasPrefix("worktree "+path+"/")}),
              let record=entries.dropFirst().first(where:{$0.hasPrefix("worktree "+path+"\0")}) else {
            throw Problem("主工作区缺失或包含嵌套工作树")
        }
        let head=try git(path,["rev-parse","--verify","HEAD"])
        let name=try git(path,["branch","--show-current"])
        let branch=name.isEmpty ? nil:name
        let expected=["worktree "+path,"HEAD "+head,branch.map{"branch refs/heads/"+$0} ?? "detached"]
        guard record.split(separator:"\0").map(String.init)==expected else {throw Problem("Git 工作树已锁定或登记异常")}
        return LinkedTree(path:path,admin:admin,common:common,head:head,branch:branch,inode:info.st_ino)
    }

    func inspect(_ path:String) throws -> Checkout {
        let identity=try linkedTree(path)
        let main=identity.common
        let branch=identity.branch
        let source:String
        if let branch {source=branch}
        else {
            let last=try git(path,["reflog","-1","--format=%gs","HEAD"])
            let prefix="checkout: moving from ",suffix=" to HEAD"
            guard last.hasPrefix(prefix),last.hasSuffix(suffix) else {throw Problem("游离提交缺少原分支记录")}
            source=String(last.dropFirst(prefix.count).dropLast(suffix.count))
        }
        guard !source.isEmpty, !source.hasPrefix("-"),!source.contains("\n"),
              !["main","master","develop","development","trunk","release","production","staging","HEAD"].contains(source),
              !source.hasPrefix("release/"), source.range(of:#"^[a-fA-F0-9]{7,64}$"#,options:.regularExpression)==nil else {
            throw Problem("长期分支或无法确认来源")
        }
        if let remoteHead=try? git(main,["symbolic-ref","--quiet","refs/remotes/origin/HEAD"]),
           remoteHead=="refs/remotes/origin/"+source {throw Problem("远端默认分支")}
        let (repo,provider)=try repository(main)
        guard try repository(path)==(repo,provider) else {throw Problem("工作树远端与主仓库不一致")}
        return Checkout(path:path,main:main,repository:repo,branch:branch,source:source,head:identity.head,inode:identity.inode,admin:identity.admin,provider:provider)
    }

    private func request(_ checkout:Checkout, status:String, byCommit:Bool=false) throws -> [MRList.Entry] {
        guard let cli else {throw Problem("找不到 Codebase CLI")}
        let bin=(cli as NSString).deletingLastPathComponent
        let args=[cli,"mr","list","-R",checkout.repository,"--status",status,"--verbose","--page-size","20",
                  byCommit ? "--commit-id":"--source-branch",byCommit ? checkout.head:checkout.source]
        let result=run(args,env:["PATH":bin+":/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"],timeout:30)
        guard result.ok,let data=try? JSONDecoder().decode(MRList.self,from:Data(result.text.utf8)),
              data.TotalCount==(data.MergeRequests ?? []).count else {throw Problem("MR 查询不完整，请检查登录或网络")}
        return data.MergeRequests ?? []
    }

    func proof(_ checkout:Checkout) throws -> MergeProof {
        switch checkout.provider {
        case .github: return try githubProof(checkout)
        case .local: return try localProof(checkout)
        case .codebase: break
        }
        let open=try request(checkout,status:"open")
        if let mr=open.first {throw observation(mr,tree:checkout,state:"进行中 · 未合入")}
        let direct=try request(checkout,status:"merged")
        if direct.isEmpty,let closed=try request(checkout,status:"closed").first {
            throw observation(closed,tree:checkout,state:"已关闭 · 未合入")
        }
        let list=direct.isEmpty ? try request(checkout,status:"merged",byCommit:true) : direct
        for mr in list {
            guard mr.Status=="merged",mr.MergedAt?.isEmpty==false,mr.SourceRepoId==mr.TargetRepoId,
                  mr.TargetRepository?.Path==checkout.repository,let permanent=mr.TargetRepository?.DefaultBranch,
                  permanent != checkout.source, mr.TargetBranchName != checkout.source,
                  let versions=mr.Versions,let tip=versions.max(by:{$0.Number<$1.Number})?.SourceCommitId,
                  matches(tip,#"^[0-9a-f]{40,64}$"#),
                  mr.SourceBranchName==checkout.source || versions.contains(where:{$0.SourceCommitId==checkout.head}),
                  let url=URL(string:"https://"+host+"/"+checkout.repository+"/merge_requests/"+String(mr.Number)),
                  mr.URL==url.absoluteString else {continue}
            // A shared commit in an old MR or a new commit pushed after merge is insufficient.
            if tip != checkout.head {
                guard versions.contains(where:{$0.SourceCommitId==checkout.head}),
                      (try? git(checkout.path,["merge-base","--is-ancestor",checkout.head,tip])) != nil else {continue}
            }
            return MergeProof(number:mr.Number,source:mr.SourceBranchName,target:mr.TargetBranchName,tip:tip,url:url,mergedAt:mr.MergedAt)
        }
        if let mr=direct.first {throw observation(mr,tree:checkout,state:"MR 已合入 · 本地版本未核实")}
        if let candidate=list.first(where:{$0.TargetRepository?.Path==checkout.repository && $0.SourceRepoId==$0.TargetRepoId}) {
            throw observation(candidate,tree:checkout,state:"候选 MR · 不能确认本地提交已合入")
        }
        throw Problem(list.isEmpty ? "未找到已合入的 MR":"本地提交与合入版本不匹配")
    }

    private func observation(_ mr:MRList.Entry,tree:Checkout,state:String) -> ReviewState {
        let expected="https://"+host+"/"+tree.repository+"/merge_requests/"+String(mr.Number)
        return ReviewState(label:"MR #"+String(mr.Number),status:state,target:mr.TargetBranchName,
                           url:mr.URL==expected ? URL(string:expected):nil)
    }
    private struct Pull:Decodable {
        let number:Int
        let state:String
        let headRefName:String
        let baseRefName:String
        let headRefOid:String
        let isCrossRepository:Bool
        let mergedAt:String?
        let url:String
    }

    private func githubProof(_ tree:Checkout) throws -> MergeProof {
        let paths=["/opt/homebrew/bin/gh","/usr/local/bin/gh",home+"/.local/bin/gh"]
        guard let gh=paths.first(where:{fm.isExecutableFile(atPath:$0)}) else {
            throw Problem("需要 GitHub CLI 核实 PR")
        }
        let names="number,state,headRefName,baseRefName,headRefOid,isCrossRepository,mergedAt,url"
        let result=run([gh,"pr","list","--repo","github.com/"+tree.repository,"--state","all",
                        "--head",tree.source,"--limit","50","--json",names],
                       env:["GH_PROMPT_DISABLED":"1","GH_NO_UPDATE_NOTIFIER":"1"],timeout:35)
        guard result.ok,let pulls=try? JSONDecoder().decode([Pull].self,from:Data(result.text.utf8)),pulls.count<50 else {
            throw Problem("PR 核查失败，请检查 gh 登录或网络")
        }
        guard let pr=pulls.filter({!$0.isCrossRepository && $0.headRefName==tree.source}).max(by:{$0.number<$1.number}) else {
            throw Problem("未找到同仓库 PR")
        }
        func observation(_ state:String) -> ReviewState {
            let expected="https://github.com/"+tree.repository+"/pull/"+String(pr.number)
            return ReviewState(label:"PR #"+String(pr.number),status:state,target:pr.baseRefName,
                               url:pr.url.lowercased()==expected.lowercased() ? URL(string:expected):nil)
        }
        guard pr.state=="MERGED",pr.mergedAt != nil else {
            throw observation(pr.state=="OPEN" ? "进行中 · 未合入":pr.state=="CLOSED" ? "已关闭 · 未合入":"无法核实")
        }
        guard pr.headRefOid==tree.head,pr.baseRefName != tree.source,
              let url=URL(string:"https://github.com/"+tree.repository+"/pull/"+String(pr.number)),
              url.absoluteString.lowercased()==pr.url.lowercased() else {throw observation("PR 已合入 · 本地版本未核实")}
        return MergeProof(number:pr.number,source:tree.source,target:pr.baseRefName,tip:tree.head,url:url,provider:.github,mergedAt:pr.mergedAt)
    }

    private func localProof(_ tree:Checkout) throws -> MergeProof {
        let remote=try git(tree.main,["remote"]).split(separator:"\n").contains("origin")
        let symbolic=remote ? "refs/remotes/origin/HEAD":"HEAD"
        guard let target=try? git(tree.main,["symbolic-ref","--quiet",symbolic]) else {
            throw Problem("无法确认 Git 默认分支")
        }
        let prefix=remote ? "refs/remotes/origin/":"refs/heads/"
        guard target.hasPrefix(prefix) else {throw Problem("无法确认 Git 默认分支")}
        let name=String(target.dropFirst(prefix.count))
        guard name != tree.source,remote || ["main","master","trunk","develop"].contains(name) else {
            throw Problem("默认分支或合入目标不明确")
        }
        // An ancestor test alone also matches unused branches created at HEAD.
        // Require a first-parent merge which explicitly introduced this tip.
        guard (try? git(tree.main,["merge-base","--is-ancestor",tree.head,target])) != nil else {
            throw Problem("提交尚未进入 Git 默认分支")
        }
        let log=try git(tree.main,["rev-list","--first-parent","--merges","--parents",target,"^"+tree.head])
        for line in log.split(separator:"\n") {
            let ids=line.split(separator:" ").map(String.init)
            guard ids.count>=3, ids.dropFirst(2).contains(tree.head),ids[1] != tree.head else {continue}
            let bases=try git(tree.main,["merge-base",tree.head,ids[1]])
            if bases != tree.head {
                return MergeProof(number:0,source:tree.source,target:name,tip:ids[0],url:nil,provider:.local,ref:target)
            }
        }
        throw Problem("没有引入此提交的 Git 合并记录")
    }

    private func verifyTarget(_ tree:Checkout,_ proof:MergeProof) throws {
        guard (try? git(tree.path,["merge-base","--is-ancestor",tree.head,proof.destination])) != nil
        else {throw Problem("目标分支本地记录不足，请先同步仓库")}
    }

    static func generatedPath(_ path:Substring) -> Bool {
        let generated:Set<Substring>=["node_modules",".eden-mono","dist","doc_build","__pycache__","jest_cache",".turbo"]
        return path.split(separator:"/").contains{generated.contains($0)}
    }

    private func validateFiles(_ tree:Checkout,usage:Usage,impact:TreeImpact) throws {
        guard usage.valid,!impact.inUse,!usage.contains(tree.admin) else {throw Problem("文件正在使用或占用未知")}
        let markers=["locked","index.lock","MERGE_HEAD","REVERT_HEAD","CHERRY_PICK_HEAD","rebase-apply","rebase-merge","BISECT_START","sequencer"]
        guard !markers.contains(where:{metadata(tree.admin+"/"+$0) != nil}) else {throw Problem("Git 操作进行中")}
        guard impact.complete,impact.head==tree.head,impact.branch==tree.branch else {throw Problem("本地状态已变化或未读全")}
        guard !impact.hidden else {throw Problem("索引含隐藏改动或冲突")}
        guard !impact.submodules else {throw Problem("包含 Git 子模块")}
        guard impact.tracked==0 && impact.untracked==0 else {throw Problem("有未提交或未跟踪的文件")}
        guard impact.ignored.isEmpty else {throw Problem("含需保留的忽略文件")}
    }

    func evaluate(_ path:String,usage:Usage,activity:[String:Int64]=[:]) -> TreeRow {
        var row=TreeRow(path:path)
        row.impact=inspectImpact(path,usage:usage)
        if let linked=try? linkedTree(path) {row.linked=linked;row.activity=TreeActivity.read(linked,inspector:self,sessions:activity)}
        do {
            let tree=try inspect(path)
            row.checkout=tree
            let evidence=try proof(tree)
            row.proof=evidence
            try validateFiles(tree,usage:usage,impact:row.impact)
            try verifyTarget(tree,evidence)
        } catch let state as ReviewState {
            row.pending=state;row.reason=state.localizedDescription
        } catch {row.reason=error.localizedDescription}
        return row
    }

    // Separate hand-picked path. No automatic or agent caller supplies approvals.
    func removeReviewed(_ row:TreeRow,approved:Set<String>) throws -> String {
        if row.ready {return try remove(row)}
        guard approved.contains(row.path),row.manualAllowed,let tree=row.linked,
              tree.path==row.path,try linkedTree(row.path)==tree else {throw Problem("缺少风险确认或工作树登记已变化")}
        func idle(_ usage:Usage) throws {
            guard usage.valid,!usage.contains(tree.path),!usage.contains(tree.admin) else {
                throw Problem("工作树在用或占用未知，已跳过")
            }
            for flag in ["locked","index.lock","HEAD.lock","MERGE_HEAD","REVERT_HEAD","CHERRY_PICK_HEAD",
                         "BISECT_START","rebase-apply","rebase-merge","sequencer"] {
                guard metadata(tree.admin+"/"+flag)==nil,errno==ENOENT else {throw Problem("Git 操作未结束或登记受保护")}
            }
        }
        let usage=Usage()
        try idle(usage)
        let fresh=inspectImpact(row.path,usage:usage)
        guard fresh.complete,fresh.head==tree.head,fresh.branch==tree.branch,
              fresh.statusDigest==row.impact.statusDigest,!fresh.statusDigest.isEmpty,
              fresh.hidden==row.impact.hidden,fresh.submodules==row.impact.submodules else {
            throw Problem("本地改动清单已变化，请重新检查并复核")
        }
        try idle(Usage())
        guard try linkedTree(row.path)==tree else {throw Problem("工作树或提交已变化")}
        _=try git(tree.common,["worktree","remove","--force","--",tree.path],mutation:true)
        guard metadata(tree.path)==nil,errno==ENOENT,
              try !git(tree.common,["worktree","list","--porcelain","-z"]).contains("worktree "+tree.path+"\0") else {
            throw Problem("请核查工作树移除结果")
        }
        return tree.branch==nil ? "已手动移除游离工作树":"已手动移除工作树，保留本地分支"
    }

    func remove(_ row:TreeRow) throws -> String {
        guard row.ready,let tree=row.checkout,let mr=row.proof,try inspect(row.path)==tree,
              try proof(tree)==mr else {throw Problem("MR 或工作树已变化")}
        try verifyTarget(tree,mr)
        let usage=Usage()
        try validateFiles(tree,usage:usage,impact:inspectImpact(tree.path,usage:usage))
        guard try inspect(row.path)==tree else {throw Problem("工作树已变化")}
        let live=Usage()
        guard live.valid,!live.contains(tree.path),!live.contains(tree.admin) else {throw Problem("文件正在使用或占用未知")}
        _=try git(tree.main,["worktree","remove","--",tree.path],mutation:true)
        guard metadata(tree.path)==nil,errno==ENOENT,
              try !git(tree.main,["worktree","list","--porcelain","-z"]).contains("worktree "+tree.path+"\0") else {
            throw Problem("请核查工作树移除结果")
        }
        guard let branch=tree.branch else {return "已移除游离工作树"}
        // Let Git check reachability against the merged target and refuse a checked-out branch.
        let ref="refs/heads/"+branch
        let kept="工作树已移除，本地分支待核查"
        guard (try? git(tree.main,["rev-parse","--verify",ref]))==tree.head else {return kept}
        let destination=mr.destination
        let args=["-c","branch."+branch+".remote=.","-c","branch."+branch+".merge="+destination,"branch","-d","--",branch]
        guard (try? git(tree.main,args,mutation:true)) != nil,
              (try? git(tree.main,["for-each-ref","--format=%(refname)",ref]))=="" else {return kept}
        return "已移除工作树和本地分支"
    }
}
