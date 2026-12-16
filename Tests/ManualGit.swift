// Simulate Git registrations and record the exact mutation in the disposable test home.
func fakeGit(_ path:String,_ args:[String],_ mutation:Bool) throws -> String {
    let tree=home+"/manual-fixture",common=home+"/main-fixture/.git"
    if mutation {
        precondition(path==common && args==["worktree","remove","--force","--",tree])
        try fm.moveItem(atPath:tree,toPath:home+"/removed-fixture")
        return ""
    }
    if args.starts(with:["worktree","list"]) {
        let first="worktree "+home+"/main-fixture\0HEAD 000\0branch refs/heads/main\0\0"
        return metadata(tree)==nil ? first:first+"worktree "+tree+"\0HEAD abc\0branch refs/heads/feature\0\0"
    }
    switch args.first {
    case "rev-parse":
        if args.last=="--absolute-git-dir" {return common+"/worktrees/test"}
        if args.last=="--git-common-dir" {return common}
        return args.last=="HEAD" ? "abc":tree
    case "branch":return "feature"
    case "status":return metadata(home+"/changed")==nil ? " M tracked\0?? extra\0":" M another\0?? extra\0"
    case "ls-files":return ""
    default:throw Problem("unexpected test command")
    }
}
func checkManualGit() throws {
    let path=home+"/manual-fixture"
    try fm.createDirectory(atPath:path,withIntermediateDirectories:true)
    try fm.createDirectory(atPath:home+"/main-fixture/.git/worktrees/test",withIntermediateDirectories:true)
    try Data().write(to:URL(fileURLWithPath:path+"/.git"))
    let inspector=TreeInspector(host:"",cli:nil)
    var row=TreeRow(path:path)
    row.linked=try inspector.linkedTree(path)
    row.impact=inspector.inspectImpact(path,usage:Usage())
    row.reason="未合入"
    precondition(row.manualAllowed && !row.ready && row.impact.tracked==1 && row.impact.untracked==1)
    let strict=try? inspector.remove(row)
    let denied=try? inspector.removeReviewed(row,approved:[])
    precondition(strict==nil && denied==nil && metadata(path) != nil)
    try Data().write(to:URL(fileURLWithPath:home+"/changed"))
    let stale=try? inspector.removeReviewed(row,approved:[path])
    precondition(stale==nil && metadata(path) != nil)
    row.impact=inspector.inspectImpact(path,usage:Usage())
    let done=try inspector.removeReviewed(row,approved:[path])
    precondition(done.contains("保留本地分支") && metadata(path)==nil)
    print("OK manual dirty tree, automatic rejection, approval, stale status and branch retention")
}
