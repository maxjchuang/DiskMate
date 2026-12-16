import Foundation

struct TreeFootprint:Codable {
    let bytes:Int64
    let exclusive:Int64?
    let measured:Date
    let inode:ino_t
    let device:dev_t
    let largest:String?
    let largestBytes:Int64?
    let partial:Bool

    func belongs(to path:String) -> Bool {
        guard let st=metadata(path) else {return false}
        return st.st_ino==inode && st.st_dev==device && st.st_mode & S_IFMT==S_IFDIR
    }

    var allocatedLabel:String {(partial ? "≥ ":"")+amount(bytes)}
    var exclusiveLabel:String {exclusive.map{amount($0)} ?? "未核实"}

    static func read(_ path:String) -> TreeFootprint? {
        guard let st=metadata(path),st.st_mode & S_IFMT==S_IFDIR,st.st_uid==getuid() else {return nil}
        var buffer=[CChar](repeating:0,count:Int(PATH_MAX))
        let data=checkoutSize(path,&buffer,Int32(PATH_MAX))
        let directory=String(validatingUTF8:buffer)
        var bytes=data.bytes
        var partial=data.errors>0
        if partial {
            let output=run(["/usr/bin/du","-skx",path],timeout:1800)
            if output.ok,let field=output.text.split(separator:"\t").first,let blocks=Int64(field),blocks>=0,blocks<=Int64.max/1024 {
                bytes=blocks*1024
                partial=false
            } else if bytes==0 {return nil}
        }
        let exclusive=(data.errors==0 && data.unknown==0) ? data.exclusive:nil
        let measured=TreeFootprint(bytes:bytes,exclusive:exclusive,measured:Date(),inode:st.st_ino,device:st.st_dev,
            largest:data.largestBytes>0 ? directory:nil,largestBytes:data.largestBytes>0 ? data.largestBytes:nil,partial:partial)
        return measured.belongs(to:path) ? measured:nil
    }
}

struct TreeImpact {
    var branch:String?
    var head=""
    var tracked=0
    var untracked=0
    var ignored=[String]()
    var examples=[String]()
    var dependencies=false
    var inUse=false
    var submodules=false
    var hidden=false
    var complete=false
    var statusDigest=""

    var consequence:String {
        var notes=[String]()
        if inUse {notes.append("可能中断正在运行的任务")}
        if tracked>0 {notes.append("\(tracked) 个已跟踪文件的改动会丢失")}
        if untracked>0 {notes.append("\(untracked) 个未跟踪文件会被移除")}
        if !complete {notes.append("本地状态未读全，无法判断能否恢复")}
        if submodules {notes.append("会移除子模块工作区")}
        if hidden {notes.append("可能丢失隐藏改动")}
        if !ignored.isEmpty {notes.append("会移除 Git 忽略的 "+ignored.prefix(2).joined(separator:"、"))}
        if dependencies {notes.append("依赖或构建缓存需重新生成")}
        if notes.isEmpty {notes.append(branch==nil ? "移除游离检出，需凭提交号恢复":"移除目录并尝试删除本地分支")}
        return notes.joined(separator:"。")
    }
}

extension TreeInspector {
    private static func priority(_ file:Substring) -> Int {
        if file.hasSuffix(".env") || file.hasSuffix("data/") || file.hasSuffix("backups/") {return 0}
        if file.hasSuffix(".runtime/") || file.hasSuffix(".md") || file.hasSuffix(".mdx") {return 1}
        if file.contains(".husky/") || file.hasSuffix(".DS_Store") {return 3}
        return 2
    }

    func inspectImpact(_ path:String,usage:Usage) -> TreeImpact {
        var result=TreeImpact()
        result.inUse=usage.contains(path)
        do {
            guard validDirectory(path),try git(path,["rev-parse","--show-toplevel"])==path else {return result}
            result.head=try git(path,["rev-parse","--verify","HEAD"])
            let name=try git(path,["branch","--show-current"])
            result.branch=name.isEmpty ? nil:name
            let status=try git(path,["status","--porcelain=v1","-z","--untracked-files=all","--ignore-submodules=none"])
            var entries=status.split(separator:"\0").makeIterator()
            while let entry=entries.next() {
                let flags=entry.prefix(2)
                if flags=="??" {result.untracked+=1} else {result.tracked+=1}
                if result.examples.count<5 {result.examples.append(String(entry.dropFirst(3)))}
                if flags.contains("R") || flags.contains("C") {_=entries.next()}
            }
            result.hidden=try git(path,["ls-files","-v","-z"]).split(separator:"\0").contains{!$0.hasPrefix("H ")}
            result.submodules=try git(path,["ls-files","--stage","-z"]).split(separator:"\0").contains{$0.hasPrefix("160000 ")}
            let ignored=try git(path,["ls-files","-o","-i","--exclude-standard","--directory","-z"])
            let ignoredEntries=ignored.split(separator:"\0").sorted { a,b in
                Self.priority(a)<Self.priority(b)
            }
            for entry in ignoredEntries {
                if Self.generatedPath(entry) {result.dependencies=true;continue}
                if result.ignored.count<6 && !result.ignored.contains(where: { $0.hasSuffix("/") && entry.hasPrefix($0) }) {
                    result.ignored.append(String(entry))
                }
            }
            result.statusDigest=digest(Data((status+"\0"+ignored).utf8))
            result.complete=true
        } catch {result.complete=false}
        return result
    }
}
