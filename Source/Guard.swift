import Foundation
import AppKit

struct Problem:LocalizedError {
    let message:String
    init(_ text:String) { message=text }
    var errorDescription:String? { message }
}
struct Output { let ok:Bool; let text:String }
func run(_ args:[String], env:[String:String]=[:], timeout:Double=25) -> Output {
    let process=Process(), pipe=Pipe()
    process.executableURL=URL(fileURLWithPath:args[0])
    process.arguments=Array(args.dropFirst())
    process.currentDirectoryURL=URL(fileURLWithPath:"/private/tmp")
    process.environment=["PATH":"/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin","HOME":home,"LANG":"en_US.UTF-8","USER":NSUserName(),"NO_UPDATE_NOTIFIER":"1","GOTOOLCHAIN":"local","GOENV":"off","PYTHONDONTWRITEBYTECODE":"1"].merging(env){_,new in new}
    process.standardOutput=pipe
    process.standardError=FileHandle.nullDevice
    process.standardInput=FileHandle.nullDevice
    do { try process.run() } catch { return Output(ok:false,text:"") }
    let stop=DispatchWorkItem { if process.isRunning { process.terminate() } }
    DispatchQueue.global().asyncAfter(deadline:.now()+timeout,execute:stop)
    let data=pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    stop.cancel()
    return Output(ok:process.terminationStatus==0,text:String(decoding:data,as:UTF8.self))
}
func unavailableDevices() -> [String] {
    let result=run(["/usr/bin/xcrun","simctl","list","devices","unavailable","--json"],timeout:8)
    guard result.ok, let obj=try? JSONSerialization.jsonObject(with:Data(result.text.utf8)) as? [String:Any],
          let groups=obj["devices"] as? [String:[[String:Any]]] else { return [] }
    return groups.values.flatMap{$0}.compactMap { dev in
        guard let id=dev["udid"] as? String, UUID(uuidString:id) != nil,
              dev["isAvailable"] as? Bool == false, dev["state"] as? String == "Shutdown",
              dev["dataPath"] as? String == home+"/Library/Developer/CoreSimulator/Devices/"+id else { return nil }
        return id
    }
}
let temporaryRoots = ["/private/tmp",fm.temporaryDirectory.resolvingSymlinksInPath().path]
func actionRoot(_ path:String) -> String? {
    if path.hasPrefix(home+"/") {return home}
    return temporaryRoots.first{path.hasPrefix($0+"/")}
}
struct Usage {
    private var occupied=Set<String>()
    var bundles:Set<String>=[]
    var valid=false
    private var holders=[String:Set<String>]()
    func processes(_ path:String) -> [String] {Array(holders[path.lowercased()] ?? []).sorted()}
    init(describe:String?=nil) {
        let result=run(["/usr/sbin/lsof","-nP",describe==nil ? "-F0n":"-F0cn","-p","^"+String(getpid())],timeout:12)
        bundles=Set(NSWorkspace.shared.runningApplications.compactMap{$0.bundleIdentifier})
        guard result.ok else { return }
        var command=""
        for field in result.text.split(separator:"\0") {
            if field.hasPrefix("c") { command=String(field.dropFirst().prefix(48));continue }
            guard field.hasPrefix("n/") else {continue}
            let path=String(field.dropFirst())
                .replacingOccurrences(of:"/System/Volumes/Data/",with:"/",options:.anchored)
                .replacingOccurrences(of:"/var/",with:"/private/var/",options:.anchored)
                .replacingOccurrences(of:"/tmp/",with:"/private/tmp/",options:.anchored)
            if let describe,!command.isEmpty,covers(describe,path) {
                holders[describe.lowercased(),default:[]].insert(command)
                let child=path.dropFirst(describe.count+1).prefix(while:{$0 != "/"})
                if !child.isEmpty {holders[(describe+"/"+child).lowercased(),default:[]].insert(command)}
            }
            let base=actionRoot(path) ?? "/"
            var current=path
            while current.count>base.count && occupied.insert(current.lowercased()).inserted {
                current=(current as NSString).deletingLastPathComponent
            }
        }
        valid = result.text.contains("\0n/")
    }
    func contains(_ path:String) -> Bool { occupied.contains(path.lowercased()) }
    func lock(_ t:Target) -> String? {
        if t.action == .view { return nil }
        if !valid { return "无法确认文件占用" }
        if bundles.contains(t.owner) { return "请先退出相关应用" }
        if contains(t.path) { return "文件正在使用" }
        if (t.action == .installer || t.action == .manual) && t.path.lowercased().hasSuffix(".dmg") {
            let mounts=run(["/usr/bin/hdiutil","info","-plist"])
            guard mounts.ok, let data=try? PropertyListSerialization.propertyList(from:Data(mounts.text.utf8),format:nil) as? [String:Any],
                  let images=data["images"] as? [[String:Any]] else { return "挂载状态未知" }
            if images.contains(where:{ image in
                guard let path=image["image-path"] as? String else {return false}
                return metadata(path)?.st_ino == metadata(t.path)?.st_ino
            }) { return "磁盘映像已挂载" }
        }
        return nil
    }
}
struct Reading {
    var size:Int64
    var inode:ino_t
    var lock:String?
    var partial:Bool=false
    var keys:[String]=[]
    var modified:Date?
}
func pathAllowed(_ path:String, allowProject:Bool=false) -> Bool {
    guard let base=actionRoot(path), !path.contains("\0"),
          URL(fileURLWithPath:path).resolvingSymlinksInPath().path == path,
          let st=metadata(path),st.st_uid==getuid(),st.st_dev==metadata(home)?.st_dev else { return false }
    if allowProject {return true}
    var dir=(path as NSString).deletingLastPathComponent
    while dir != base && dir.hasPrefix(base+"/") {
        for flag in [".git",".hg",".svn",".jj",".gitmodules","Package.swift","go.mod","Cargo.toml","pyproject.toml","package.json",".xcodeproj","CMakeLists.txt","Makefile","pom.xml","go.work","build.gradle","Gemfile",".idea","requirements.txt","composer.json"] {
            if metadata(dir+"/"+flag) != nil { return false }
        }
        dir=(dir as NSString).deletingLastPathComponent
    }
    return dir == base
}
func installerSignature(_ path:String) -> Bool {
    guard let file=FileHandle(forReadingAtPath:path) else { return false }
    defer { try? file.close() }
    do {
        let dmg=path.lowercased().hasSuffix(".dmg")
        if dmg {
            let size=try file.seekToEnd()
            guard size>=512 else { return false }
            try file.seek(toOffset:size-512)
        }
        return try file.read(upToCount:4)==Data((dmg ? "koly":"xar!").utf8)
    } catch { return false }
}
func readTarget(_ t:Target) -> Reading {
    if t.path == "/System/Volumes/VM" {
        let n=Disk.read()?.vm ?? -1
        return Reading(size:max(0,n),inode:0,partial:n<0)
    }
    let st=metadata(t.path)
    if st == nil && errno == ENOENT { return Reading(size:0,inode:0) }
    let mode:Int32
    switch t.action {
    case .view: mode=0
    case .manual: mode=5
    case .npx: mode=3
    case .plugin,.simulator: mode=1
    case .pnpm: mode=4
    default: mode=2
    }
    if t.action != .view && !pathAllowed(t.path) {
        return Reading(size:0,inode:0,lock:"路径或权限异常",partial:true)
    }
    var m=Measurement()
    var keys:[String]=[]
    var reason:String?
    if t.action == .npx {
        for key in children(t.path).sorted() where matches(key,#"^[0-9a-f]{16}$"#) {
            let root=t.path+"/"+key
            let names=Set(children(root))
            guard names.contains("node_modules"),
                  names.isSubset(of:["node_modules","package.json","package-lock.json"]),
                  pathAllowed(root), (metadata(root+"/node_modules")?.st_mode ?? 0) & S_IFMT == S_IFDIR else { continue }
            let part=measureTree(root,mode)
            guard part.protectedTree==0 && part.incomplete==0 else {continue}
            keys.append(key)
            m.bytes+=part.bytes
        }
    } else { m=measureTree(t.path,mode) }
    if case .pnpm(let version)=t.action, m.bytes>0, (try? pnpmCommand(t,version)) == nil {
        reason="本机缺少匹配的 pnpm，仅供查看"
    }
    if t.action == .installer, !installerSignature(t.path) { reason="无法核实安装包格式" }
    if m.incomplete != 0 { reason="未能完整读取" }
    if m.protectedTree != 0 { reason="检测到受保护内容" }
    return Reading(size:m.bytes,inode:st?.st_ino ?? 0,lock:reason,partial:m.incomplete != 0,keys:keys,modified:st.map{Date(timeIntervalSince1970:Double($0.st_mtimespec.tv_sec)+Double($0.st_mtimespec.tv_nsec)/1e9)})
}

// Only the explicitly selected cache and a fresh private scratch space are writable.
func restricted(_ args:[String], target:String?, env:[String:String]=[:]) throws -> Output {
    let tmp=fm.temporaryDirectory.appendingPathComponent("DiskMate-"+UUID().uuidString)
    try fm.createDirectory(at:tmp,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
    defer { try? fm.removeItem(at:tmp) }
    let scratch=tmp.resolvingSymlinksInPath().path
    var policy="(version 1)(allow default)(deny network*)(deny file-write*)(allow file-write* (literal \"/dev/null\") (subpath (param \"TMP\")))"
    var params=["-D","TMP="+scratch]
    if let target=target {
        policy+="(allow file-write* (subpath (param \"ROOT\")))"
        params+=["-D","ROOT="+target]
    }
    var vars=env
    vars["TMPDIR"]=scratch
    vars["npm_config_logs_dir"]=scratch
    vars["npm_config_userconfig"]="/dev/null"
    vars["npm_config_globalconfig"]=scratch+"/npmrc"
    vars["XDG_STATE_HOME"]=scratch
    return run(["/usr/bin/sandbox-exec"]+params+["-p",policy]+args,env:vars,timeout:180)
}
func pnpmCommand(_ t:Target,_ version:String) throws -> [String] {
    let root=home+"/.cache/node/corepack/v1/pnpm"
    let parent=(t.path as NSString).deletingLastPathComponent
    let supported=["v3":"9.","v10":"10.","v11":"12."]
    guard let major=supported[version] else { throw Problem("未适配这一代存储，仅供查看") }
    let candidates=children(root).filter{$0.hasPrefix(major) && matches($0,#"^[0-9]+\.[0-9]+\.[0-9]+$"#)}.sorted{$0.compare($1,options:.numeric) == .orderedDescending}
    for candidate in candidates {
        let file=root+"/"+candidate+"/bin/pnpm."+(major=="12." ? "mjs":"cjs")
        guard fm.fileExists(atPath:file) else { continue }
        let command=["/opt/homebrew/bin/node",file,"store"]
        let flags=["--store-dir",parent]
        let output=try restricted(command+["path"]+flags,target:nil)
        if output.ok && output.text.trimmingCharacters(in:.whitespacesAndNewlines)==t.path {
            return command+["prune"]+flags
        }
    }
    throw Problem("本地 pnpm 无法核实此版本的存储路径，已跳过")
}
func execute(_ t:Target, expected:Reading) throws -> String {
    guard t.action != .view, catalog().contains(t), pathAllowed(t.path),
          expected.lock==nil,expected.size>0, !expected.partial else { throw Problem("保护规则已拦截") }
    var env:[String:String]=[:]
    var args:[String]=[]
    switch t.action {
    case .go:
        args=["/opt/homebrew/bin/go","clean","-cache"]
        env=["GOCACHE":t.path,"GO111MODULE":"off"]
    case .npm,.npx:
        guard t.action != .npx || !expected.keys.isEmpty else { throw Problem("缺少可核实的 npx 工具目录") }
        args=["/opt/homebrew/bin/npm","cache"]+(t.action == .npm ? ["clean","--force"] : ["npx","rm"]+expected.keys)+["--cache",home+"/.npm","--offline","--ignore-scripts"]
    case .pip:
        args=["/opt/homebrew/bin/pip3","--isolated","--disable-pip-version-check","--cache-dir",t.path,"cache","purge"]
    case .pnpm(let version): args=try pnpmCommand(t,version)
    case .cache: args=["/bin/rm","-rf","--",t.path]
    case .simulator,.installer,.plugin,.backup: break
    case .view,.manual: throw Problem("仅供查看")
    }
    let current=readTarget(t)
    guard current.inode==expected.inode, current.modified==expected.modified, current.keys==expected.keys, current.size==expected.size, current.lock==nil, !current.partial else {
        throw Problem(current.lock ?? "扫描后内容已变化，请重新体检")
    }
    if let reason=Usage().lock(t) { throw Problem(reason) }
    guard pathAllowed(t.path), metadata(t.path)?.st_ino == expected.inode else { throw Problem("路径已变化") }
    if t.action.trash {
        guard catalog().contains(t) else { throw Problem("已失去移入废纸篓的条件") }
        try fm.trashItem(at:URL(fileURLWithPath:t.path),resultingItemURL:nil)
        return "已移入废纸篓"
    }
    if t.action == .simulator {
        let id=(t.path as NSString).lastPathComponent
        guard unavailableDevices().contains(id),run(["/usr/bin/xcrun","simctl","delete",id]).ok else {
            throw Problem("模拟器状态已变化或命令未完成")
        }
    } else {
        guard !args.isEmpty,try restricted(args,target:t.path,env:env).ok else {
            throw Problem("命令未完成，可能只处理了部分文件。请查看复扫结果")
        }
    }
    return "命令已完成"
}
