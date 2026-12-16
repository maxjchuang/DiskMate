import SwiftUI

// A review record may explain why a tree must be kept. Only MergeProof
// participates in removal checks, never this informational state.
struct ReviewState:LocalizedError {
    let label:String
    let status:String
    let target:String
    let url:URL?
    var errorDescription:String? {label+" · "+status}
}

struct TreeActivity {
    var commit:Date?
    var git:Date?
    var session:Date?
    var latest:Date? {[commit,git,session].compactMap{$0}.max()}
    static func read(_ tree:LinkedTree,inspector:TreeInspector,sessions:[String:Int64]) -> TreeActivity {
        var result=TreeActivity()
        if let s=try? inspector.git(tree.path,["log","-1","--format=%ct"]),let n=Int64(s),n>0 {
            result.commit=Date(timeIntervalSince1970:Double(n))
        }
        result.git=[tree.path,tree.path+"/.git",tree.admin+"/HEAD",tree.admin+"/index",tree.admin+"/logs/HEAD"]
            .compactMap{metadata($0).map(currentDate)}.max()
        if let n=sessions.filter({covers(tree.path,$0.key)}).values.max() {
            result.session=Date(timeIntervalSince1970:Double(n))
        }
        return result
    }
}

extension TreeRow {
    var branchName:String {checkout?.branch ?? impact.branch ?? (impact.head.isEmpty ? "未核实":"游离 HEAD")}
    var gitFields:JSONObject {
        var info:JSONObject=["path":short,"branchDisplay":branchName,"head":impact.head,"mergeStatus":mergeState,
            "gitStatusComplete":impact.complete,"inUse":impact.inUse,"treeRemovalViaAgent":false]
        info["branch"]=checkout?.branch ?? impact.branch
        info["sourceBranch"]=checkout?.source
        info["targetBranch"]=proof?.target ?? pending?.target
        info["review"]=proof?.label ?? pending?.label
        info["reviewURL"]=(proof?.url ?? pending?.url)?.absoluteString
        info["mergedAt"]=proof?.mergedAt
        info["lastCommit"]=activity.commit.map(agentDate)
        info["lastActivity"]=activity.latest.map(agentDate)
        info["lastGitChange"]=activity.git.map(agentDate)
        info["lastSessionActivity"]=activity.session.map(agentDate)
        info["keepReason"]=reason
        if impact.complete {
            info["trackedChanges"]=impact.tracked
            info["untrackedFiles"]=impact.untracked
        }
        return info
    }
}

enum TreeContext {
    static func root(_ path:String) -> String? {
        guard path.hasPrefix("/"),!FolderProbe.privateArea(path),
              URL(fileURLWithPath:path).resolvingSymlinksInPath().path==path else {return nil}
        var dir=path
        while dir != "/" && !dir.isEmpty && dir != home {
            if let marker=metadata(dir+"/.git") {
                return marker.st_mode & S_IFMT==S_IFREG ? dir:nil
            }
            dir=(dir as NSString).deletingLastPathComponent
        }
        // A Codex checkout may be wrapped in a single per-task directory.
        if (path as NSString).deletingLastPathComponent==home+"/.codex/worktrees" {
            let matches=children(path).map{path+"/"+$0}.filter{(metadata($0+"/.git")?.st_mode ?? 0) & S_IFMT==S_IFREG}
            if matches.count==1 {return matches.first}
        }
        return nil
    }
    static func read(_ path:String,verify:Bool) -> TreeRow? {
        guard let dir=root(path) else {return nil}
        let inspector=TreeInspector(host:UserDefaults.standard.string(forKey:"treeHost") ?? "",cli:verify ? TreeInspector.findCLI():nil)
        guard let tree=try? inspector.linkedTree(dir) else {return nil}
        let activity=(try? SessionIndex().directoryActivity()) ?? [:]
        if verify {return inspector.evaluate(dir,usage:Usage(),activity:activity)}
        var row=TreeRow(path:dir)
        row.impact.branch=tree.branch
        row.impact.head=tree.head
        row.activity=TreeActivity.read(tree,inspector:inspector,sessions:activity)
        return row
    }
}

struct GitFacts:View {
    let row:TreeRow
    var verified=true
    private func field(_ key:String,_ value:String) -> some View {
        HStack(alignment:.firstTextBaseline) {
            Text(key).foregroundStyle(dim)
            Spacer(minLength:5)
            Text(value).textSelection(.enabled).multilineTextAlignment(.trailing)
        }.font(.callout)
    }
    private func stamp(_ date:Date?) -> String {date?.formatted(date:.numeric,time:.standard) ?? "未核实"}
    var body:some View {
        VStack(alignment:.leading,spacing:8) {
            Label("Git 工作树",systemImage:"arrow.triangle.branch").fontWeight(.semibold)
            field("分支",row.branchName)
            if let source=row.checkout?.source,source != row.branchName {field("原分支",source)}
            if !row.impact.head.isEmpty {field("HEAD",String(row.impact.head.prefix(12)))}
            field("最后提交",stamp(row.activity.commit))
            field("最近活动",stamp(row.activity.latest))
            if let git=row.activity.git {field("Git 与目录变更",stamp(git))}
            if row.activity.session != nil {field("Codex 活动",stamp(row.activity.session))}
            if verified {
                HStack {
                    if let url=row.proof?.url ?? row.pending?.url {Link(row.reviewLabel,destination:url)}
                    else {Text(row.reviewLabel)}
                    Spacer()
                    Text(row.mergeState).foregroundStyle(row.proof==nil ? amber:teal)
                }.font(.callout)
                if let target=row.proof?.target ?? row.pending?.target {field("目标分支",target)}
                if let date=row.proof?.mergedAt {field("合入时间",date)}
                if row.impact.complete {field("本地改动","已跟踪 \(row.impact.tracked) · 未跟踪 \(row.impact.untracked)")}
                if let reason=row.reason, row.pending==nil {Text(reason).foregroundStyle(amber).font(.callout)}
            }
            Text("最近活动取提交、工作树目录、Git 元数据与关联会话的最新时间。合入后也需核对本地改动。")
                .font(.caption).foregroundStyle(dim).fixedSize(horizontal:false,vertical:true)
        }.padding(11).background(teal.opacity(0.065),in:RoundedRectangle(cornerRadius:9))
    }
}

struct GitLookupView:View {
    let path:String
    @State private var tree:TreeRow?
    @State private var verified=false
    @State private var loading=false
    @State private var request=UUID()
    private func load(_ verify:Bool) {
        let key=UUID()
        request=key; loading=true
        DispatchQueue.global(qos:.utility).async {
            let value=TreeContext.read(path,verify:verify)
            DispatchQueue.main.async {
                guard request==key else {return}
                tree=value;verified=verify;loading=false
                if !verify && value != nil {
                    DispatchQueue.main.asyncAfter(deadline:.now()+0.45) {
                        if request==key {load(true)}
                    }
                }
            }
        }
    }
    var body:some View {
        VStack(alignment:.leading,spacing:6) {
            if let tree {
                GitFacts(row:tree,verified:verified)
                Button(loading ? "核实中…":verified ? "重新核实 MR / PR":"核实 MR / PR 与合入状态"){load(true)}
                    .disabled(loading).help("调用本机代码托管工具检查相关分支，不修改工作树")
            }
        }.onAppear {load(false)}
        .onChange(of:path){_,_ in tree=nil;load(false)}
        .onDisappear {request=UUID()}
    }
}
