import SwiftUI

struct WorkFile:Identifiable {
    let relative:String
    let bytes:Int64
    let exclusive:Int64?
    let inode:ino_t
    let device:dev_t
    let modified:timespec
    let changed:timespec
    let lock:String?
    var id:String {relative}
    var name:String {(relative as NSString).lastPathComponent}
    var type:String {(name as NSString).pathExtension.lowercased()}
    var folder:String {(relative as NSString).deletingLastPathComponent}
    var date:Date {Date(timeIntervalSince1970:Double(modified.tv_sec))}
    func matchesFile(_ st:stat) -> Bool {
        st.st_ino==inode && st.st_dev==device && st.st_blocks*512==bytes &&
        st.st_mtimespec.tv_sec==modified.tv_sec && st.st_mtimespec.tv_nsec==modified.tv_nsec &&
        st.st_ctimespec.tv_sec==changed.tv_sec && st.st_ctimespec.tv_nsec==changed.tv_nsec
    }
}

struct WorkFileInventory {
    var files=[WorkFile]()
    var skipped=0
    var incomplete=false
}

struct WorkFilePolicy {
    let item:SessionItem
    let index:SessionIndex

    private func directory() throws -> stat {
        guard item.part == .scratch, item.path==item.cwd+"/work",
              item.path.hasPrefix(index.workspaceBase.path+"/"),
              URL(fileURLWithPath:item.path).resolvingSymlinksInPath().path==item.path,
              let st=metadata(item.path),st.st_mode & S_IFMT==S_IFDIR,
              st.st_uid==getuid(),st.st_ino==item.inode else {throw Problem("工作目录已变化，请重新分析")}
        return st
    }

    private func fileLock(_ path:String,_ st:stat,root:stat,usage:Usage) -> String? {
        guard path.hasPrefix(item.path+"/"),st.st_mode & S_IFMT==S_IFREG,st.st_dev==root.st_dev,
              st.st_uid==getuid(),st.st_nlink==1,URL(fileURLWithPath:path).resolvingSymlinksInPath().path==path else {
            return "链接、共享文件或权限限制"
        }
        let parts=path.dropFirst(item.path.count+1).lowercased().split(separator:"/")
        let protected:Set<Substring>=[".git",".svn",".hg",".ssh",".env",".gnupg",".codex",".aws",".kube","id_rsa","id_ed25519",".npmrc",".netrc"]
        guard !parts.contains(where:{protected.contains($0) || $0.hasPrefix(".env.") || $0.hasSuffix(".app") ||
            $0.hasSuffix(".keychain-db") || $0.hasSuffix(".key") || $0.hasSuffix(".pem")}) else {return "受保护的文件"}
        if item.repositories.contains(where:{$0.relative=="work" || covers(item.path+"/"+$0.relative,path)}) {return "请单独复核仓库"}
        if let reason=item.lock {return reason}
        if item.days<7 || Date().timeIntervalSince1970-Double(st.st_mtimespec.tv_sec)<604800 {return "最近 7 天有活动"}
        let target=Target(name:"工作文件",hint:"",path:path,action:.manual,icon:"doc",owner:"",slow:false)
        return usage.lock(target)
    }

    func read() throws -> WorkFileInventory {
        let root=try directory()
        let usage=Usage()
        var results=WorkFileInventory()
        let base=URL(fileURLWithPath:item.path,isDirectory:true)
        guard let walker=fm.enumerator(at:base,includingPropertiesForKeys:nil,options:[.skipsPackageDescendants],
            errorHandler:{_,_ in results.incomplete=true;return true}) else {throw Problem("无法读取工作目录")}
        while let url=walker.nextObject() as? URL {
            let path=url.path
            guard path.hasPrefix(item.path+"/"),let st=metadata(path),st.st_dev==root.st_dev else {
                walker.skipDescendants()
                results.incomplete=true
                continue
            }
            if item.repositories.contains(where:{$0.relative=="work" || item.path+"/"+$0.relative==path}) {
                walker.skipDescendants();results.skipped+=1;continue
            }
            if st.st_mode & S_IFMT==S_IFDIR {
                if [".git",".hg",".svn",".ssh",".codex",".gnupg"].contains(url.lastPathComponent.lowercased()) {
                    walker.skipDescendants()
                    results.skipped+=1
                }
                continue
            }
            guard st.st_mode & S_IFMT==S_IFREG else {results.skipped+=1;continue}
            let bytes=st.st_blocks*512
            let privateBytes=st.st_nlink==1 ? privateFileBytes(path):-1
            results.files.append(WorkFile(relative:String(path.dropFirst(item.path.count+1)),bytes:bytes,
                exclusive:privateBytes>=0 && privateBytes<=bytes ? privateBytes:nil,inode:st.st_ino,
                device:st.st_dev,modified:st.st_mtimespec,changed:st.st_ctimespec,
                lock:fileLock(path,st,root:root,usage:usage)))
        }
        results.files.sort{$0.bytes==$1.bytes ? $0.relative<$1.relative : $0.bytes>$1.bytes}
        return results
    }

    // Only regular files from the reviewed inventory are accepted. This path
    // cannot call the directory or conversation removal operations.
    func trash(_ files:[WorkFile],progress:(Int)->Void) throws -> (Report,[String]) {
        guard !files.isEmpty, item.part == .scratch,item.lock==nil,item.days>=7,
              Set(files.map(\.relative)).count==files.count,files.allSatisfy({$0.lock==nil}) else {
            throw Problem("请重新选择可处理的工作文件")
        }
        let root=try directory()
        let current=try index.scan(only:item)
        guard current.rows.contains(item) else {throw Problem("关联会话、目录内容或占用已变化，请重新分析")}
        func validate(_ file:WorkFile,usage:Usage) throws -> String {
            let path=item.path+"/"+file.relative
            let components=file.relative.split(separator:"/",omittingEmptySubsequences:false)
            guard !components.contains(where:{$0.isEmpty || $0=="." || $0==".."}), !path.contains("\0"),
                  let info=metadata(path), file.matchesFile(info) else {throw Problem("文件已变化")}
            if let reason=fileLock(path,info,root:root,usage:usage) {throw Problem(reason)}
            return path
        }
        var usage=Usage()
        guard usage.valid, !usage.contains(item.cwd) else {throw Problem("工作目录正在使用或占用未知")}
        for file in files {_=try validate(file,usage:usage)}
        guard let before=Disk.read()?.free else {throw Problem("无法核实磁盘空间")}
        var removed=[String]()
        var notes=[String]()
        var sampled=Date()
        for (i,file) in files.enumerated() {
            progress(i+1)
            do {
                if Date().timeIntervalSince(sampled)>1 {
                    usage=Usage()
                    sampled=Date()
                }
                _=try directory()
                guard usage.valid,!usage.contains(item.cwd) else {throw Problem("工作目录正在使用或占用未知")}
                let path=try validate(file,usage:usage)
                try fm.trashItem(at:URL(fileURLWithPath:path),resultingItemURL:nil)
                removed.append(path)
                notes.append(file.relative+" · 已移入废纸篓")
            } catch {
                notes.append(file.relative+" · "+error.localizedDescription)
                if i+1<files.count {notes.append("剩余 \(files.count-i-1) 项已停止处理")}
                break
            }
        }
        notes.insert("已移入废纸篓 \(removed.count) / \(files.count) 个文件，保留目录和会话。",at:0)
        return (Report(before:before,after:Disk.read()?.free,nominal:files.reduce(0){$0+$1.bytes},notes:notes),removed)
    }
}
