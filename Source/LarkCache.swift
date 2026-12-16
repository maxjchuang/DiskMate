import Foundation
import AppKit

// These IDs represent a class of verified cache leaves, never a path or a
// whole Lark profile. Persist only the aggregate fingerprint, not account IDs.
enum LarkCacheKind:String,CaseIterable {
    case http="lark-http", code="lark-code"
    var label:String {self == .http ? "HTTP 普通缓存":"编译脚本缓存"}
    var suffixes:[String] {self == .http ? ["Cache/Cache_Data"]:["Code Cache/js","Code Cache/wasm"]}
    var impact:String {
        self == .http ? "图片等资源可能需要联网重新加载，离线预览可能暂时不可用。":"下次打开网页时会重新编译脚本，首次加载可能稍慢。"
    }
}

enum LarkCache {
    private static let root=home+"/Library/Caches/LarkShell"
    private static let changed=Problem("飞书缓存结构、权限或内容发生变化，请重新检查")
    private static let running="请先保存工作，切换到飞书按 ⌘Q 退出，等后台进程结束后点「重新检查」"
    private static let entryPattern=try! NSRegularExpression(pattern:#"^[a-f0-9]{16}_[01s]$"#)
    private struct FileStamp:Equatable {
        let name:String
        let stamp:String
        let bytes:Int64
    }
    private struct Leaf:Equatable {
        let path:String
        let inode:ino_t
        let indexInode:ino_t
        let files:[FileStamp]
        var bytes:Int64 {files.reduce(0){$0+$1.bytes}}
    }

    private static func lockReason() -> String? {
        let usage=Usage()
        if !usage.valid {return "无法核实文件占用"}
        if usage.bundles.contains("com.electron.lark") {return running}
        let ps=run(["/bin/ps","-axo","comm="],timeout:5)
        guard ps.ok,!ps.text.isEmpty else {return "无法核实飞书进程"}
        if ps.text.split(separator:"\n").contains(where:{line in
            let name=(String(line) as NSString).lastPathComponent.lowercased()
            return ["feishu","lark","飞书"].contains(name) || name.hasPrefix("lark helper") ||
                name.hasPrefix("feishu helper") || line.lowercased().contains("/lark.app/contents/")
        }) {return running}
        if usage.contains(root) || usage.contains(home+"/Library/Application Support/LarkShell") {
            return "飞书文件仍被占用，稍后再检查"
        }
        return nil
    }
    private static func directory(_ path:String) throws -> stat? {
        guard let s=metadata(path) else {
            if errno==ENOENT {return nil}
            throw changed
        }
        guard s.st_mode & S_IFMT==S_IFDIR,s.st_uid==getuid(),s.st_dev==metadata(home)?.st_dev,
              URL(fileURLWithPath:path).resolvingSymlinksInPath().path==path else {throw changed}
        return s
    }
    private static func names(_ path:String) throws -> [String] {
        guard try directory(path) != nil else {return []}
        do {return try fm.contentsOfDirectory(atPath:path).sorted()}
        catch {throw changed}
    }

    private static func file(_ name:String,_ s:stat,_ device:dev_t) throws -> FileStamp {
        guard s.st_mode & S_IFMT==S_IFREG,s.st_nlink==1,s.st_uid==getuid(),s.st_dev==device else {throw changed}
        let stamp="\(s.st_ino):\(s.st_size):\(s.st_mtimespec.tv_sec):\(s.st_mtimespec.tv_nsec):\(s.st_ctimespec.tv_sec):\(s.st_ctimespec.tv_nsec)"
        return FileStamp(name:name,stamp:stamp,bytes:s.st_blocks*512)
    }

    // Chromium simple cache: index, index-dir/the-real-index and hashed
    // payloads only. Reject the entire selection on unfamiliar entries.
    private static func readLeaf(_ path:String,original:String?=nil) throws -> Leaf? {
        guard let top=try directory(path) else {return nil}
        let entries=try names(path)
        if entries.isEmpty {return nil}
        guard entries.contains("index"),entries.contains("index-dir"),
              let index=try directory(path+"/index-dir"),
              try names(path+"/index-dir")==["the-real-index"] else {throw changed}
        var files=[FileStamp]()
        for name in entries where name != "index-dir" {
            guard name=="index" || (name.utf8.count==18 && entryPattern.firstMatch(in:name,range:NSRange(name.startIndex...,in:name)) != nil),
                  let s=metadata(path+"/"+name) else {throw changed}
            files.append(try file(name,s,top.st_dev))
        }
        let relative="index-dir/the-real-index"
        guard let s=metadata(path+"/"+relative) else {throw changed}
        files.append(try file(relative,s,top.st_dev))
        guard files.count>2 else {return nil}
        return Leaf(path:original ?? path,inode:top.st_ino,indexInode:index.st_ino,files:files)
    }

    private static func leaves(_ kind:LarkCacheKind) throws -> [Leaf] {
        var found=[Leaf]()
        for engine in ["aha","iron"] {
            let users=root+"/"+engine+"/users"
            for user in try names(users) where user.utf8.count==32 && matches(user,"^[0-9a-f]{32}$") {
                for profile in ["profile_main","profile_explorer"] {
                    let base=users+"/"+user+"/"+profile
                    guard try directory(base) != nil else {continue}
                    for suffix in kind.suffixes {
                        let path=base+"/"+suffix
                        if let leaf=try readLeaf(path) {
                            guard pathAllowed(path) else {throw changed}
                            found.append(leaf)
                        }
                    }
                }
            }
        }
        return found
    }

    static func review() -> [AgentItem] {
        let lock=lockReason()
        return LarkCacheKind.allCases.map{kind in
            var info:JSONObject=["name":kind.label,"impact":kind.impact,"action":"永久清除已核验的缓存",
                "scope":"所有本机飞书账号","directories":kind.suffixes]
            let items:[Leaf]
            do {items=try leaves(kind)}
            catch {
                info["lock"]="发现未知结构、链接或读取不完整，此类缓存仅供查看"
                info["partial"]=true
                return AgentItem(id:kind.rawValue,bytes:0,detail:info,fingerprint:nil,perform:nil)
            }
            let bytes=items.reduce(Int64(0)){$0+$1.bytes}
            info["folderCount"]=items.count
            info["accountCount"]=Set(items.map{$0.path.split(separator:"/").dropLast(3).last}).count
            info["lock"]=bytes>0 ? lock:"没有符合条件的缓存"
            guard bytes>0,lock==nil else {
                return AgentItem(id:kind.rawValue,bytes:bytes,detail:info,fingerprint:nil,perform:nil)
            }
            var stamps=""
            for item in items {
                stamps+="\(item.path):\(item.inode):\(item.indexInode)\n"
                for file in item.files {stamps+="\(file.name):\(file.stamp):\(file.bytes)\n"}
            }
            return AgentItem(id:kind.rawValue,bytes:bytes,detail:info,fingerprint:digest(Data(stamps.utf8)),perform:{
                try purge(kind,expected:items)
                return "已清除飞书"+kind.label
            })
        }
    }

    // Open each path component relative to its parent, never following a link.
    private static func pinned(_ path:String,expected:ino_t?=nil) throws -> Int32 {
        guard path.hasPrefix(home+"/"),let device=metadata(home)?.st_dev else {throw changed}
        let flags=O_RDONLY|O_CLOEXEC|O_NOFOLLOW|O_DIRECTORY
        var fd=open(home,flags)
        guard fd>=0 else {throw changed}
        for part in path.dropFirst(home.count+1).split(separator:"/") {
            guard part != ".",part != ".." else {close(fd);throw changed}
            let next=openat(fd,String(part),flags)
            close(fd)
            fd=next
            var st=stat()
            guard fd>=0,fstat(fd,&st)==0,st.st_dev==device,st.st_uid==getuid() else {
                if fd>=0 {close(fd)}
                throw changed
            }
        }
        var s=stat()
        guard fstat(fd,&s)==0,expected==nil || expected==s.st_ino else {close(fd);throw changed}
        return fd
    }

    private static func purge(_ kind:LarkCacheKind,expected:[Leaf]) throws {
        guard !expected.isEmpty,try leaves(kind)==expected else {throw changed}
        if let why=lockReason() {throw Problem(why)}
        let rootFD=try pinned(root)
        defer {close(rootFD)}
        let name=".diskmate-"+UUID().uuidString
        guard mkdirat(rootFD,name,0o700)==0 else {throw changed}
        let staging=root+"/"+name
        let stageFD=try pinned(staging)
        defer {close(stageFD);_ = unlinkat(rootFD,name,AT_REMOVEDIR)}
        var moved=[(Int32,String,String,Leaf)]()
        defer {for item in moved {close(item.0)}}
        do {
            for (i,leaf) in expected.enumerated() {
                let url=URL(fileURLWithPath:leaf.path)
                let parent=try pinned(url.deletingLastPathComponent().path)
                let key=String(i)
                var s=stat()
                guard fstatat(parent,url.lastPathComponent,&s,AT_SYMLINK_NOFOLLOW)==0,s.st_ino==leaf.inode,
                      renameatx_np(parent,url.lastPathComponent,stageFD,key,UInt32(RENAME_EXCL))==0 else {
                    close(parent);throw changed
                }
                moved.append((parent,url.lastPathComponent,key,leaf))
            }
            for (_,_,key,leaf) in moved {
                guard try readLeaf(staging+"/"+key,original:leaf.path)==leaf else {throw changed}
            }
            if let why=lockReason() {throw Problem(why)}
            for (_,_,key,leaf) in moved {
                try erase(leaf,folder:staging+"/"+key)
                guard unlinkat(stageFD,key,AT_REMOVEDIR)==0 else {throw changed}
            }
        } catch {
            var retained=false
            for (parent,original,key,_) in moved.reversed() {
                if renameatx_np(stageFD,key,parent,original,UInt32(RENAME_EXCL)) != 0 && errno != ENOENT {retained=true}
            }
            if retained {throw Problem("操作中止，未覆盖已重建的缓存。请检查 ~/Library/Caches/LarkShell/"+name)}
            throw Problem("清理中止，请重新检查剩余缓存。"+error.localizedDescription)
        }
    }

    // No recursive deletion. Unlink exactly the reviewed ordinary files
    // using descriptors pinned to the validated directories.
    private static func erase(_ leaf:Leaf,folder:String) throws {
        let dir=try pinned(folder,expected:leaf.inode)
        defer {close(dir)}
        let index=try pinned(folder+"/index-dir",expected:leaf.indexInode)
        defer {close(index)}
        guard let device=metadata(home)?.st_dev else {throw changed}
        for expected in leaf.files {
            let parent=expected.name=="index-dir/the-real-index" ? index:dir
            let name=parent==index ? "the-real-index":expected.name
            var st=stat()
            guard fstatat(parent,name,&st,AT_SYMLINK_NOFOLLOW)==0,
                  try file(expected.name,st,device)==expected,unlinkat(parent,name,0)==0 else {throw changed}
        }
        guard unlinkat(dir,"index-dir",AT_REMOVEDIR)==0 else {throw changed}
    }
}
