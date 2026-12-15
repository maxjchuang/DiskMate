import Foundation

struct Checkout: Equatable {
    let path: String
    let main: String
    let repository: String
    let branch: String?
    let source: String
    let head: String
    let inode: ino_t
    let admin: String
}

struct MergeProof: Equatable {
    let number: Int
    let source: String
    let target: String
    let tip: String
    let url: URL
}

struct TreeRow: Identifiable {
    let path: String
    var checkout: Checkout?
    var proof: MergeProof?
    var reason: String?
    var id: String { path }
    var ready: Bool { checkout != nil && proof != nil && reason == nil }
    var label: String {
        let url = URL(fileURLWithPath:path)
        return url.deletingLastPathComponent().lastPathComponent == "worktrees"
            ? url.lastPathComponent : url.deletingLastPathComponent().lastPathComponent+"/"+url.lastPathComponent
    }
    var short: String { "~"+path.dropFirst(home.count) }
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
    let roots: [String]
    let host: String
    let cli: String?

    static func findCLI() -> String? {
        let root = home+"/.nvm/versions/node"
        let versions = children(root).filter { matches($0,#"^v\d+\.\d+\.\d+$"#) }
            .sorted { $0.compare($1,options:.numeric) == .orderedDescending }
        let bins = ["/opt/homebrew/bin","/usr/local/bin",home+"/.local/bin"] + versions.map{root+"/"+$0+"/bin"}
        return bins.map{$0+"/codebase"}.first{fm.isExecutableFile(atPath:$0)}
    }

    private func validDirectory(_ path:String) -> Bool {
        guard path.hasPrefix(home+"/"), !path.contains("\n"), !path.contains("\0"),
              URL(fileURLWithPath:path).resolvingSymlinksInPath().path==path,
              let info=metadata(path) else {return false}
        return info.st_uid==getuid() && (info.st_mode & S_IFMT)==S_IFDIR && info.st_dev==metadata(home)?.st_dev
    }

    // The selected folder contains worktrees directly or grouped by task.
    func discover() throws -> [String] {
        var found=Set<String>()
        for root in roots {
            if metadata(root)==nil && errno==ENOENT {continue}
            guard validDirectory(root) else {throw Problem("所选工作树目录不可访问或属于链接")}
            func descend(_ dir:String,_ depth:Int) throws {
                for name in try fm.contentsOfDirectory(atPath:dir) where ![".git","node_modules",".Trash"].contains(name) {
                    let child=dir+"/"+name
                    guard validDirectory(child) else {continue}
                    if let marker=metadata(child+"/.git") {
                        if marker.st_mode & S_IFMT == S_IFREG {found.insert(child)}
                    } else if depth>0 {try descend(child,depth-1)}
                }
            }
            try descend(root,1)
        }
        return found.sorted()
    }

    private func git(_ path:String,_ arguments:[String], mutation:Bool=false) throws -> String {
        let options=["/usr/bin/git","--no-optional-locks","-c","core.fsmonitor=false","-c","core.hooksPath=/dev/null","-C",path]
        let result=run(options+arguments,env:["GIT_TERMINAL_PROMPT":"0","GIT_NO_LAZY_FETCH":"1","GIT_CONFIG_NOSYSTEM":"1"],timeout:mutation ? 3600:60)
        guard result.ok else {throw Problem(mutation ? "Git 拒绝操作，请重新核查" : "Git 无法核实状态")}
        return result.text.hasSuffix("\n") ? String(result.text.dropLast()) : result.text
    }

    private func repository(_ path:String) throws -> String {
        let remote=try git(path,["remote","get-url","origin"])
        let prefixes=["git@"+host+":","ssh://git@"+host+"/","https://"+host+"/"]
        guard !host.isEmpty,let prefix=prefixes.first(where:{remote.hasPrefix($0)}) else {
            throw Problem("远端与配置的 Codebase 主机不匹配")
        }
        var repo=String(remote.dropFirst(prefix.count))
        if repo.hasSuffix(".git") {repo.removeLast(4)}
        guard matchesRepo(repo) else {throw Problem("仓库地址无法核实")}
        return repo
    }

    private func matchesRepo(_ name:String) -> Bool {
        name.range(of:#"^[a-zA-Z0-9_][a-zA-Z0-9_.-]*(/[a-zA-Z0-9_][a-zA-Z0-9_.-]*)+$"#,options:.regularExpression) != nil && !name.contains("\n")
    }

    func inspect(_ path:String) throws -> Checkout {
        guard validDirectory(path), let info=metadata(path),
              roots.contains(where:{validDirectory($0) && path.hasPrefix($0+"/") && path.dropFirst($0.count+1).split(separator:"/").count<=2}),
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
        let main=String(first.dropFirst(9))
        guard main != path,validDirectory(main),common==main+"/.git",
              !entries.contains(where:{$0.hasPrefix("worktree "+path+"/")}),
              let record=entries.dropFirst().first(where:{$0.hasPrefix("worktree "+path+"\0")}) else {
            throw Problem("主工作区缺失或包含嵌套工作树")
        }
        let head=try git(path,["rev-parse","--verify","HEAD"])
        let name=try git(path,["branch","--show-current"])
        let branch=name.isEmpty ? nil:name
        let expected=["worktree "+path,"HEAD "+head,branch.map{"branch refs/heads/"+$0} ?? "detached"]
        guard record.split(separator:"\0").map(String.init)==expected else {throw Problem("Git 工作树已锁定或登记异常")}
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
        let repo=try repository(main)
        guard try repository(path)==repo else {throw Problem("工作树远端与主仓库不一致")}
        return Checkout(path:path,main:main,repository:repo,branch:branch,source:source,head:head,inode:info.st_ino,admin:admin)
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
        let open=try request(checkout,status:"open")
        if !open.isEmpty {throw Problem("MR #\(open[0].Number) 仍在进行")}
        let direct=try request(checkout,status:"merged")
        if direct.isEmpty,let closed=try request(checkout,status:"closed").first {
            throw Problem("MR #\(closed.Number) 已关闭，未合入")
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
            return MergeProof(number:mr.Number,source:mr.SourceBranchName,target:mr.TargetBranchName,tip:tip,url:url)
        }
        throw Problem(list.isEmpty ? "未找到已合入的 MR":"本地提交与合入版本不匹配")
    }

    private func verifyTarget(_ tree:Checkout,_ proof:MergeProof) throws {
        guard (try? git(tree.path,["merge-base","--is-ancestor",tree.head,"refs/remotes/origin/"+proof.target])) != nil
        else {throw Problem("目标分支本地记录不足，请先同步仓库")}
    }

    func checkFiles(_ tree:Checkout, usage:Usage) throws {
        let path=tree.path
        if !usage.valid || usage.contains(path) || usage.contains(tree.admin) {throw Problem("文件正在使用或占用未知")}
        let markers=["locked","index.lock","MERGE_HEAD","REVERT_HEAD","CHERRY_PICK_HEAD","rebase-apply","rebase-merge","BISECT_START","sequencer"]
        guard !markers.contains(where:{metadata(tree.admin+"/"+$0) != nil}) else {throw Problem("Git 操作进行中")}
        let flags=try git(path,["ls-files","-v","-z"]).split(separator:"\0")
        guard flags.allSatisfy({$0.hasPrefix("H ")}) else {throw Problem("索引含隐藏改动或冲突")}
        guard try git(path,["ls-files","--stage","-z"]).split(separator:"\0").allSatisfy({!$0.hasPrefix("160000 ")}) else {throw Problem("包含 Git 子模块")}
        guard try git(path,["status","--porcelain=v1","-z","-uall","--ignore-submodules=none"]).isEmpty else {
            throw Problem("有未提交或未跟踪的文件")
        }
        let ignored=try git(path,["ls-files","-o","-i","--exclude-standard","--directory","-z"])
        let generated:Set<String>=["node_modules",".eden-mono","dist","doc_build","__pycache__","jest_cache",".turbo"]
        for file in ignored.split(separator:"\0") {
            let components=file.split(separator:"/").map(String.init)
            guard components.contains(where:{generated.contains($0)}) else {throw Problem("含需保留的忽略文件")}
        }
    }

    func evaluate(_ path:String,usage:Usage) -> TreeRow {
        var row=TreeRow(path:path)
        do {
            let tree=try inspect(path)
            row.checkout=tree
            let evidence=try proof(tree)
            row.proof=evidence
            try checkFiles(tree,usage:usage)
            try verifyTarget(tree,evidence)
        } catch {row.reason=error.localizedDescription}
        return row
    }

    func remove(_ row:TreeRow) throws -> String {
        guard row.ready,let tree=row.checkout,let mr=row.proof,try inspect(row.path)==tree,
              try proof(tree)==mr else {throw Problem("MR 或工作树已变化")}
        try verifyTarget(tree,mr)
        try checkFiles(tree,usage:Usage())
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
        let destination="refs/remotes/origin/"+mr.target
        let args=["-c","branch."+branch+".remote=.","-c","branch."+branch+".merge="+destination,"branch","-d","--",branch]
        guard (try? git(tree.main,args,mutation:true)) != nil,
              (try? git(tree.main,["for-each-ref","--format=%(refname)",ref]))=="" else {return kept}
        return "已移除工作树和本地分支"
    }
}
