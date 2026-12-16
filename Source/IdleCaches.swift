import Foundation

struct DependencyFolder:Equatable {
    let relative:String
    let inode:ino_t
    let modified:Int64
    let latest:Int64
    let bytes:Int64
    let files:Int64
}

struct IdleRow:Identifiable {
    let path:String
    var tree:LinkedTree?
    var last:Int64?
    var commitTime:Int64?
    var reason:String?
    var folders:[DependencyFolder]=[]
    var id:String {path}
    var label:String {TreeRow(path:path).label}
    var short:String {TreeRow(path:path).short}
    var ready:Bool {tree != nil && reason==nil && !folders.isEmpty}
    var bytes:Int64 {folders.reduce(0){$0+$1.bytes}}
    var age:String {
        guard let last else {return "时间未知"}
        let days=max(0,Int(Date().timeIntervalSince1970-Double(last))/86400)
        return days==0 ? "今天有活动":"闲置 \(days) 天"
    }
}

struct IdlePolicy {
    static let thresholds=[30,60,90,180]
    let days:Int
    let inspector:TreeInspector
    private var cutoff:Int64 {Int64(Date().timeIntervalSince1970)-Int64(max(30,days))*86400}

    private func modified(_ path:String) throws -> Int64 {
        guard let st=metadata(path) else {throw Problem("文件时间无法核实")}
        return Int64(st.st_mtimespec.tv_sec)
    }

    private func requireIdle(_ tree:LinkedTree, usage:Usage) throws {
        guard usage.valid,!usage.contains(tree.path),!usage.contains(tree.admin) else {
            throw Problem("正在使用或无法核实占用")
        }
        for marker in ["locked","index.lock","MERGE_HEAD","CHERRY_PICK_HEAD","REVERT_HEAD","BISECT_START","rebase-apply","rebase-merge","sequencer"] {
            if metadata(tree.admin+"/"+marker) != nil || errno != ENOENT {throw Problem("Git 操作进行中或状态不明")}
        }
    }

    private func lastActivity(_ tree:LinkedTree, sessions:[String:Int64],commit:inout Int64?) throws -> Int64 {
        guard let committed=Int64(try inspector.git(tree.path,["log","-1","--format=%ct"])),committed>0 else {
            throw Problem("提交时间无法核实")
        }
        commit=committed
        var latest=committed
        for path in [tree.path,tree.path+"/.git",tree.admin+"/HEAD",tree.admin+"/index"] {
            latest=max(latest,try modified(path))
        }
        let log=tree.admin+"/logs/HEAD"
        if metadata(log) != nil || errno != ENOENT {latest=max(latest,try modified(log))}
        for (cwd,time) in sessions where cwd==tree.path || cwd.hasPrefix(tree.path+"/") {
            latest=max(latest,time)
        }
        return latest
    }

    private func checkGit(_ tree:LinkedTree) throws {
        let path=tree.path
        let entries=try inspector.git(path,["ls-files","-v","-z"]).split(separator:"\0")
        guard entries.allSatisfy({$0.hasPrefix("H ")}) else {throw Problem("索引有隐藏改动或冲突")}
        guard try inspector.git(path,["status","--porcelain=v1","-z","-uall","--ignore-submodules=none"]).isEmpty else {
            throw Problem("有未提交或未跟踪的文件")
        }
    }

    private func candidates(_ tree:LinkedTree) throws -> [String] {
        let path=tree.path
        let manifestNames=["package.json","pnpm-lock.yaml","package-lock.json","npm-shrinkwrap.json","yarn.lock","bun.lock","bun.lockb","eden.monorepo.json"]
        let tracked=try inspector.git(path,["ls-files","-z","--"]+manifestNames).split(separator:"\0").map(String.init)
        let safe=tracked.filter { name in
            guard let f=metadata(path+"/"+name) else {return false}
            return f.st_mode & S_IFMT==S_IFREG
        }
        let js=safe.contains("package.json") && safe.contains{$0 != "package.json" && $0 != "eden.monorepo.json"}
        let ignored=try inspector.git(path,["ls-files","-o","-i","--exclude-standard","--directory","-z"])
        var paths=Set<String>()
        for entry in ignored.split(separator:"\0") {
            guard entry.hasSuffix("/"),!entry.hasPrefix("/"),!entry.contains("\n"),!entry.contains("\u{fffd}") else {continue}
            let relative=String(entry.dropLast())
            let parts=relative.split(separator:"/")
            guard let name=parts.last,!parts.contains(".."),!parts.contains("."),!parts.contains(".git") else {continue}
            if parts.dropLast().contains(where:{["node_modules",".eden-mono","jest_cache","__pycache__"].contains($0)}) {continue}
            if name=="__pycache__" {paths.insert(relative)}
            if js && (name=="node_modules" || name=="jest_cache") {paths.insert(relative)}
            if js && relative==".eden-mono" && safe.contains("eden.monorepo.json") && inspector.validDirectory(path+"/.eden-mono") {
                for version in children(path+"/.eden-mono") where matches(version,#"^(pnpm|eden-mono)@\d+\.\d+\.\d+$"#) {
                    paths.insert(".eden-mono/"+version)
                }
            }
        }
        return paths.sorted()
    }

    private func generated(_ path:String,relative:String) -> Bool {
        let names=children(path)
        guard !names.isEmpty else {return false}
        switch (relative as NSString).lastPathComponent {
        case "node_modules":
            // Exclude ad hoc files placed next to installed packages.
            let metadataNames:Set<String>=[".package-lock.json",".modules.yaml",".pnpm-workspace-state-v1.json",".yarn-integrity",".yarn-state.yml",".DS_Store"]
            return names.allSatisfy { name in
                if metadataNames.contains(name) {return true}
                guard let item=metadata(path+"/"+name) else {return false}
                if item.st_mode & S_IFMT==S_IFLNK {return true}
                guard item.st_mode & S_IFMT==S_IFDIR else {return false}
                return name.hasPrefix("@") || [".bin",".pnpm",".vite",".vite-temp",".cache",".ignored",".yarn"].contains(name)
                    || metadata(path+"/"+name+"/package.json") != nil
            }
        case "jest_cache":
            return names.allSatisfy{$0.hasPrefix("jest-transform-cache-") || $0.hasPrefix("haste-map-") || $0.hasPrefix("perf-cache-")}
        case "__pycache__":
            return names.allSatisfy { name in
                guard name.hasSuffix(".pyc") || name.hasSuffix(".pyo"),let f=metadata(path+"/"+name) else {return false}
                return f.st_mode & S_IFMT==S_IFREG
            }
        default:
            return (relative as NSString).deletingLastPathComponent==".eden-mono"
                && matches((relative as NSString).lastPathComponent,#"^(pnpm|eden-mono)@\d+\.\d+\.\d+$"#)
                && Set(names)==["bin","lib"] && inspector.validDirectory(path+"/lib/node_modules")
                && inspector.validDirectory(path+"/bin")
        }
    }

    private func folder(_ tree:LinkedTree,relative:String) throws -> DependencyFolder? {
        let path=tree.path+"/"+relative
        guard inspector.validDirectory(path),let st=metadata(path),st.st_dev==metadata(tree.path)?.st_dev,
              generated(path,relative:relative) else {return nil}
        guard try inspector.git(tree.path,["--literal-pathspecs","ls-files","-z","--",relative]).isEmpty,
              try inspector.git(tree.path,["check-ignore","--",relative+"/"])==relative+"/" else {return nil}
        let measured=measureTree(path,Int32(InspectDependency))
        guard measured.incomplete==0,measured.protectedTree==0,measured.files>0,measured.latestWrite<=cutoff else {return nil}
        return DependencyFolder(relative:relative,inode:st.st_ino,modified:Int64(st.st_mtimespec.tv_sec),
                                latest:measured.latestWrite,bytes:measured.bytes,files:measured.files)
    }

    func review(_ path:String,usage:Usage,sessions:[String:Int64]) -> IdleRow {
        var row=IdleRow(path:path)
        do {
            let tree=try inspector.linkedTree(path)
            row.tree=tree
            row.last=try lastActivity(tree,sessions:sessions,commit:&row.commitTime)
            try requireIdle(tree,usage:usage)
            guard let last=row.last,last<=cutoff else {throw Problem("最近 \(days) 天内有活动")}
            try checkGit(tree)
            let relative=try candidates(tree)
            guard !relative.isEmpty else {throw Problem("没有可识别的缓存")}
            let measure=measureTree(path,Int32(InspectWorkspace))
            guard measure.incomplete==0 else {throw Problem("目录未读全")}
            row.last=max(last,measure.latestWrite)
            guard measure.latestWrite<=cutoff else {throw Problem("最近 \(days) 天内有文件写入")}
            row.folders=try relative.compactMap{try folder(tree,relative:$0)}
            if row.folders.isEmpty {row.reason="没有可安全重建的缓存"}
        } catch {row.reason=error.localizedDescription}
        return row
    }

    // Move just the verified directories into a private sibling location on
    // the same volume. Restore them on a failed recheck, without replacing
    // anything recreated by another process.
    func remove(_ row:IdleRow) throws -> [String] {
        guard row.ready,let tree=row.tree else {throw Problem("没有通过核查的缓存")}
        let fresh=review(tree.path,usage:Usage(),sessions:try SessionIndex().directoryActivity())
        guard fresh.ready,fresh.tree==tree,fresh.last==row.last,fresh.folders==row.folders else {
            throw Problem(fresh.reason ?? "扫描后缓存或工作树已变化")
        }
        try requireIdle(tree,usage:Usage())
        guard try inspector.linkedTree(tree.path)==tree else {throw Problem("工作树登记已变化")}
        let staging=tree.path+"/.diskmate-deps-"+UUID().uuidString
        guard mkdir(staging,0o700)==0 else {throw Problem("无法暂存依赖目录")}
        var moved=[(source:String,temporary:String)]()
        do {
            for (number,item) in row.folders.enumerated() {
                let source=tree.path+"/"+item.relative
                let temp=staging+"/"+String(number)
                guard inspector.validDirectory(source),metadata(source)?.st_ino==item.inode,
                      renamex_np(source,temp,UInt32(RENAME_EXCL))==0 else {throw Problem("目录已变化，取消处理")}
                moved.append((source,temp))
                let m=measureTree(temp,Int32(InspectDependency))
                guard metadata(temp)?.st_ino==item.inode, m.incomplete==0,m.protectedTree==0,
                      m.bytes==item.bytes,m.files==item.files,m.latestWrite==item.latest else {throw Problem("依赖内容已变化")}
            }
            guard try inspector.linkedTree(tree.path)==tree,
                  moved.allSatisfy({metadata($0.source)==nil && errno==ENOENT}) else {throw Problem("工作树正在更新")}
            try requireIdle(tree,usage:Usage())
        } catch {
            for pair in moved.reversed() {
                _=renamex_np(pair.temporary,pair.source,UInt32(RENAME_EXCL))
            }
            if rmdir(staging) != 0 {throw Problem("部分缓存待放回，暂存位置 "+staging)}
            throw error
        }
        do {
            for pair in moved {try fm.removeItem(atPath:pair.temporary)}
            guard rmdir(staging)==0 else {throw Problem("暂存目录非空")}
        } catch {throw Problem("部分缓存未移除，暂存位置 "+staging)}
        return moved.map{$0.source}
    }
}
