import Foundation

struct WatchRoot {
    let id:String
    let name:String
    let group:String
    let relative:String
    var path:String {
        if relative=="$TMP" {return fm.temporaryDirectory.resolvingSymlinksInPath().path}
        return relative.hasPrefix("/") ? relative : home+"/"+relative
    }
    var display:String {relative=="$TMP" ? "用户临时目录":abbreviated(path)}
    init(_ id:String,_ name:String,_ group:String,_ relative:String) {
        self.id=id; self.name=name; self.group=group; self.relative=relative
    }
    // These roots must be disjoint. Large trees have their own sampling queue.
    static let fast=[
        WatchRoot("npm","npm 下载缓存","开发",".npm/_cacache"),
        WatchRoot("pnpmIndex","pnpm 元数据","开发","Library/Caches/pnpm"),
        WatchRoot("go","Go 编译缓存","开发","Library/Caches/go-build"),
        WatchRoot("pip","Python 下载缓存","开发","Library/Caches/pip"),
        WatchRoot("chrome","Chrome 网页与脚本缓存","应用缓存","Library/Caches/Google/Chrome"),
        WatchRoot("doubao","豆包缓存","应用缓存","Library/Caches/Doubao"),
        WatchRoot("codexSessions","Codex 会话","个人数据",".codex/sessions"),
        WatchRoot("downloads","下载","个人数据","Downloads"),
        WatchRoot("desktop","桌面","个人数据","Desktop"),
        WatchRoot("temp","用户临时目录","临时文件","$TMP"),
        WatchRoot("sharedTemp","系统临时目录","临时文件","/private/tmp"),
        WatchRoot("globalNode","全局 Node 工具","开发","/opt/homebrew/lib/node_modules")
    ]
    static let slow=[
        WatchRoot("documents","文稿与 Codex 任务","个人数据","Documents"),
        WatchRoot("pnpm","pnpm 包存储","开发","Library/pnpm/store"),
        WatchRoot("npx","npx 临时工具","开发",".npm/_npx"),
        WatchRoot("derived","Xcode 构建缓存","开发","Library/Developer/Xcode/DerivedData"),
        WatchRoot("models","模型缓存","开发",".cache/huggingface"),
        WatchRoot("worktrees","Codex 工作树","开发",".codex/worktrees"),
        WatchRoot("projects","源码项目","开发","Projects")
    ]
    static let lark=[
        WatchRoot("web","飞书网页资源","应用缓存","Library/Application Support/LarkShell"),
        WatchRoot("cache","飞书普通与脚本缓存","应用缓存","Library/Caches/LarkShell"),
        WatchRoot("chat","聊天相关数据库","个人数据","Library/Application Support/LarkShell/sdk_storage"),
        WatchRoot("media","附件与媒体资源","个人数据","Library/Application Support/LarkShell/sdk_storage"),
        WatchRoot("other","飞书其他本地资料","个人数据","Library/Application Support/LarkShell")
    ]
    static let all=fast+slow+lark
    static let byID=Dictionary(uniqueKeysWithValues:all.map{($0.id,$0)})
    static func read(_ path:String) -> Int64? {
        guard metadata(path) != nil else {return errno==ENOENT ? 0:nil}
        guard URL(fileURLWithPath:path).resolvingSymlinksInPath().path==path,
              metadata(path)?.st_dev==metadata(home)?.st_dev else {return nil}
        let m=measureTree(path,0)
        return m.incomplete==0 ? m.bytes:nil
    }
}

// Classify allowlisted browser stores only. Unknown data remains protected.
// No database opens, file contents, account identifiers or per-file logs.
enum LarkMeter {
    static func measure(base:String=home) -> [String:Int64] {
        let support=base+"/Library/Application Support/LarkShell"
        let cache=base+"/Library/Caches/LarkShell"
        var result=[String:Int64]()
        result["cache"]=WatchRoot.read(cache)
        guard let total=WatchRoot.read(support) else {return result}
        var web:Int64=0,chat:Int64=0,media:Int64=0
        func directories(_ path:String) throws -> [String] {
            guard let s=metadata(path) else {
                if errno==ENOENT {return []}
                throw Problem("目录不可读")
            }
            guard s.st_mode & S_IFMT==S_IFDIR,URL(fileURLWithPath:path).resolvingSymlinksInPath().path==path else {
                throw Problem("目录身份不明")
            }
            return try fm.contentsOfDirectory(atPath:path)
        }
        func bytes(_ path:String) throws -> Int64 {
            guard let n=WatchRoot.read(path) else {throw Problem("部分目录未读全")}
            return n
        }
        do {
            for engine in ["iron","aha"] {
                let users=support+"/"+engine+"/users"
                for name in try directories(users) where metadata(users+"/"+name).map({$0.st_mode & S_IFMT==S_IFDIR}) == true {
                    let profile=users+"/"+name
                    for child in try directories(profile) where child.hasPrefix("profile_") {
                        let root=profile+"/"+child+"/Service Worker"
                        for store in ["CacheStorage","ScriptCache"] { web += try bytes(root+"/"+store) }
                    }
                }
            }
            let sdk=support+"/sdk_storage"
            for name in try directories(sdk) where matches(name,"^[a-fA-F0-9]{32}$") {
                let user=sdk+"/"+name
                for file in try directories(user) {
                    if matches(file,#"^(im|messages|secretchat[^/]*)\.db(-wal|-shm|-journal)?$"#) {
                        chat += try bytes(user+"/"+file)
                    } else if ["resources","drive_download_tmp"].contains(file) {
                        media += try bytes(user+"/"+file)
                    }
                }
            }
            guard total>=web+chat+media else {return result}
            result["web"]=web; result["chat"]=chat; result["media"]=media
            result["other"]=total-web-chat-media
        } catch {return result}
        return result
    }
}
