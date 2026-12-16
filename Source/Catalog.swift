import Foundation
import AppKit

let fm = FileManager.default
let home = fm.homeDirectoryForCurrentUser.path
let GB: Int64 = 1_000_000_000
let appTitle = "DiskMate"
let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
func amount(_ n: Int64, signed: Bool = false) -> String {
    let value = abs(Double(n))
    let prefix = n < 0 ? "−" : (signed && n > 0 ? "+" : "")
    if value == 0 { return "0 B" }
    if value >= 1e9 { return prefix + String(format: "%.2f GB", value / 1e9) }
    if value >= 1e6 { return prefix + String(format: "%.1f MB", value / 1e6) }
    return prefix + String(format: "%.0f KB", max(1, value / 1e3))
}
struct Disk {
    var free: Int64
    var total: Int64
    var vm: Int64
    static func read() -> Disk? {
        var d = statfs()
        guard statfs("/System/Volumes/Data",&d) == 0, d.f_blocks > 0 else { return nil }
        let vm = volumeUsage("/System/Volumes/VM")
        return Disk(free:Int64(d.f_bavail)*Int64(d.f_bsize),total:Int64(d.f_blocks)*Int64(d.f_bsize),vm:vm)
    }
}
func children(_ path:String) -> [String] { (try? fm.contentsOfDirectory(atPath:path)) ?? [] }
func matches(_ name:String, _ pattern:String) -> Bool {
    name.range(of:pattern,options:.regularExpression) != nil && !name.contains("/") && !name.contains("\n")
}
func metadata(_ path:String) -> stat? {
    var s = stat()
    return lstat(path,&s) == 0 ? s : nil
}
func expired(_ s:stat, days:Int) -> Bool {
    let newest = max(s.st_mtimespec.tv_sec,s.st_birthtimespec.tv_sec)
    return Date().timeIntervalSince1970 - Double(newest) > Double(days*86400)
}

enum Action: Equatable {
    case view, manual, cache, go, npm, npx, pip, pnpm(String), plugin, installer, backup, simulator
    var trash:Bool { self == .manual || self == .plugin || self == .installer || self == .backup }
    var safe:Bool { [.cache,.go,.npm,.pip].contains(self) }
    var label:String {
        if trash { return "移入废纸篓" }
        switch self {
        case .view: return "仅在访达查看"
        case .cache: return "清除可重建缓存"
        case .go: return "go clean -cache"
        case .npm: return "npm cache clean --force"
        case .npx: return "npm cache npx rm · 仅标准工具目录"
        case .pip: return "pip cache purge"
        case .pnpm: return "pnpm store prune"
        case .simulator: return "simctl delete · 仅失效设备"
        default: return "移入废纸篓"
        }
    }
}
struct Target:Identifiable,Equatable {
    let name:String
    let hint:String
    let path:String
    let action:Action
    let icon:String
    let owner:String
    let slow:Bool
    var id:String { path }
    var short:String { path.hasPrefix(home+"/") ? "~"+String(path.dropFirst(home.count)) : path }
    var impact:String {
        switch action {
        case .cache: return "清除这一处可重建的网页缓存。重新访问时会下载资源，首次加载可能稍慢。书签、密码、登录资料保留。"
        case .go: return "删除编译中间产物。下次编译耗时会增加，已下载的模块保留。"
        case .npm,.pip: return "清除本机下载的包缓存。下次安装需重新下载，离线环境可能无法恢复。已安装环境保留。"
        case .npx: return "仅移除符合 npm 结构的临时工具，跳过自定义目录。下次调用需要重新下载，私有包可能需要登录。"
        case .pnpm: return "先核对这一代存储对应的 pnpm 和实际路径，再由它回收未引用的包。其他版本与项目目录受保护，实际释放可能很少。"
        case .simulator: return "仅删除此失效模拟设备。设备内的应用和测试数据永久丢失，操作前会再次核对 UUID、可用状态及进程占用。"
        case .manual: return "手动选择移入废纸篓。请核对完整路径和内容，应用可能依赖这些文件。清空废纸篓后才能回收空间。"
        case .view: return "受保护或由系统、应用管理。可在访达定位该目录。"
        default: return "将此项单独移入废纸篓，可在访达放回。清空废纸篓前通常不会增加可用空间。"
        }
    }
}
let chromeID = "com.google.Chrome"
let codeID = "com.microsoft.VSCode"
func catalog() -> [Target] {
    var rows:[Target] = []
    func add(_ name:String,_ hint:String,_ relative:String,_ action:Action,_ icon:String,_ owner:String = "",slow:Bool = false) {
        let path = relative.hasPrefix("/") ? relative : home+"/"+relative
        rows.append(Target(name:name,hint:hint,path:path,action:action,icon:icon,owner:owner,slow:slow))
    }
    add("Go 编译缓存","下次构建时自动生成","Library/Caches/go-build",.go,"hammer")
    add("npm 下载缓存","安装依赖时可重新下载",".npm/_cacache",.npm,"shippingbox")
    add("Python 下载缓存","pip 保存的安装包与网络缓存","Library/Caches/pip",.pip,"shippingbox")
    add("npx 临时工具","再次运行时可能需要联网安装",".npm/_npx",.npx,"terminal")
    let chrome = "Library/Caches/Google/Chrome"
    for p in children(home+"/"+chrome).sorted() where matches(p,#"^(Default|Profile [0-9]+|Guest Profile)$"#) {
        let label = p == "Default" ? "默认用户" : p.replacingOccurrences(of:"Profile ",with:"用户 ")
        add("Chrome 网页缓存","\(label) · 图片和网页资源","\(chrome)/\(p)/Cache",.cache,"globe",chromeID)
        add("Chrome 脚本缓存","\(label) · 已编译的网页脚本","\(chrome)/\(p)/Code Cache",.cache,"curlybraces",chromeID)
    }
    for base in ["Library/pnpm/store",".pnpm-store"] {
        for v in children(home+"/"+base).sorted() where matches(v,#"^v[0-9]+$"#) {
            add("pnpm 包存储 · "+v, (base.hasPrefix(".") ? "旧路径" : "独立版本")+" · 仅回收未引用的包",base+"/"+v,.pnpm(v),"shippingbox")
        }
    }
    for f in children(home+"/Downloads") where matches(f,#"(?i)^.+\.(pkg|dmg|mpkg|xip)$"#) {
        let rel="Downloads/"+f
        if let s=metadata(home+"/"+rel), s.st_mode & S_IFMT == S_IFREG, expired(s,days:90) {
            add(f,"下载已超过 90 天的安装包",rel,.installer,"opticaldisc")
        }
    }
    let ext=".vscode/extensions"
    if let data=try? Data(contentsOf:URL(fileURLWithPath:home+"/"+ext+"/.obsolete")),
       let old=try? JSONDecoder().decode([String:Bool].self,from:data) {
        for (key,value) in old where value && matches(key,#"^[A-Za-z0-9_-]+\.[A-Za-z0-9_.-]+-[0-9][A-Za-z0-9_.-]*$"#) {
            let rel=ext+"/"+key
            if let s=metadata(home+"/"+rel), s.st_mode & S_IFMT == S_IFDIR {
                add(key,"VS Code 已标记为过期的扩展",rel,.plugin,"puzzlepiece.extension",codeID)
            }
        }
    }
    for base in ["Library/Caches/UnityHub","Library/Caches/com.microsoft.VSCode.ShipIt","Library/Caches/@deepseek-aidsh-desktop-updater"] {
        for f in children(home+"/"+base) where matches(f,#"(?i)^(update|installer)[-.a-z0-9_]*\.(zip|dmg|pkg)\.(bak|old)$"#) {
            if let s=metadata(home+"/"+base+"/"+f), s.st_mode & S_IFMT == S_IFREG, expired(s,days:90) {
                add(f,"更新器遗留的安装备份 · 超过 90 天",base+"/"+f,.backup,"archivebox")
            }
        }
    }
    let devices="Library/Developer/CoreSimulator/Devices"
    if children(home+"/"+devices).contains(where:{ UUID(uuidString:$0) != nil }) {
        for id in unavailableDevices() {
            add("失效模拟器 · "+id.prefix(8),"将永久删除该设备的测试数据",devices+"/"+id,.simulator,"iphone","com.apple.iphonesimulator")
        }
    }
    add("虚拟内存","系统按内存压力自动调节","/System/Volumes/VM",.view,"memorychip")
    add("Chrome 本地模型","由浏览器管理的离线模型","Library/Application Support/Google/Chrome/OptGuideOnDeviceModel",.view,"brain")
    add("pnpm 元数据","各版本的包索引与查询记录","Library/Caches/pnpm",.view,"shippingbox")
    add("Go 模块依赖","含下载的源码和私有模块","go/pkg/mod",.view,"shippingbox")
    add("iOS 模拟器","设备和应用数据总占用",devices,.view,"iphone")
    add("Colima 容器","虚拟磁盘与容器配置",".colima",.view,"shippingbox")
    add("Docker 容器","开发容器与持久化数据","Library/Containers/com.docker.docker/Data/vms",.view,"shippingbox")
    add("Ollama 模型","本地模型权重",".ollama/models",.view,"brain")
    add("Hugging Face 模型","模型与数据集",".cache/huggingface",.view,"brain")
    add("飞书本地资料","包含消息与附件","Library/Application Support/LarkShell",.view,"bubble.left.and.bubble.right",slow:true)
    add("Codex 工作区","包含会话、工作树和历史",".codex",.view,"folder",slow:true)
    add("源码项目","整个项目目录受保护","Projects",.view,"folder",slow:true)
    add("个人文稿","含 Codex 任务工作区","Documents",.view,"doc",slow:true)
    add("应用程序","已安装的应用本体","/Applications",.view,"square.grid.2x2",slow:true)
    return rows
}
