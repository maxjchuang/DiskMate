import Foundation

// Registry paths are hints only. Git must list the checkout, and the checkout
// must point back to this same common directory before it is considered.
final class GitDiscovery {
    private let token = newScanToken()!
    private var catalogHit: ((String) -> Void)?
    private(set) var registries = Set<String>()
    private(set) var missing = 0
    private(set) var skipped = 0
    private(set) var volumes = 0
    private var searched = Set<String>()
    private var paths = Set<String>()
    var cancelled: Bool { scanStopped(token) != 0 }
    func cancel() { stopScan(token) }
    deinit { freeScanToken(token) }

    static func localVolumes() -> [String] {
        let keys:[URLResourceKey] = [.volumeIsLocalKey,.volumeIsReadOnlyKey,.volumeIsBrowsableKey]
        let mounted = fm.mountedVolumeURLs(includingResourceValuesForKeys:keys,options:[]) ?? []
        var storage=statfs()
        guard statfs(home,&storage)==0 else {return []}
        let data = withUnsafeBytes(of:&storage.f_mntonname) { raw in
            String(decoding:raw.prefix(while:{$0 != 0}),as:UTF8.self)
        }
        var roots=Set<String>()
        if storage.f_flags & UInt32(MNT_LOCAL) != 0 && storage.f_flags & UInt32(MNT_RDONLY)==0 {
            roots.insert(data)
        }
        for url in mounted {
            var mount=statfs()
            guard statfs(url.path,&mount)==0,mount.f_flags & UInt32(MNT_RDONLY)==0,
                  let attrs=try? url.resourceValues(forKeys:Set(keys)),
                  attrs.volumeIsLocal==true,attrs.volumeIsReadOnly==false,
                  attrs.volumeIsBrowsable==true else {continue}
            roots.insert(url.path)
        }
        return roots.sorted()
    }

    func run(inspector:TreeInspector, cached:[String], cachedOnly:Bool=false, onTree:@escaping (String)->Void) throws {
        let mounts=Self.localVolumes()
        guard !mounts.isEmpty else {throw Problem("无法读取本机磁盘列表")}
        volumes=mounts.count
        func check(_ registry:String) {
            guard !cancelled, searched.insert(registry).inserted else {return}
            let common=(registry as NSString).deletingLastPathComponent
            guard (registry as NSString).lastPathComponent=="worktrees",
                  inspector.validDirectory(registry),inspector.validDirectory(common),
                  metadata(common+"/HEAD") != nil,metadata(common+"/objects") != nil else {return}
            do {
                let result=try inspector.registered(common)
                registries.insert(registry)
                for path in result {
                    guard inspector.validDirectory(path),metadata(path+"/.git") != nil else {
                        missing+=1
                        continue
                    }
                    if paths.insert(path).inserted {onTree(path)}
                }
            } catch {skipped+=1}
        }
        for entry in cached {check(entry)}
        if cachedOnly {return}
        catalogHit=check
        defer {catalogHit=nil}
        for volume in mounts where !cancelled {
            let errors=searchGitRegistries(volume,token,Unmanaged.passUnretained(self).toOpaque()) { pointer,raw in
                guard let pointer,let raw,let path=String(validatingUTF8:raw) else {return}
                Unmanaged<GitDiscovery>.fromOpaque(pointer).takeUnretainedValue().catalogHit?(path)
            }
            skipped+=errors < 0 ? 1:Int(errors)
        }
    }
}
