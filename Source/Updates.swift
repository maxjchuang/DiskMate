import AppKit
import UserNotifications

struct Release: Decodable {
    let tag_name: String
    let draft: Bool
    let prerelease: Bool

    func newer(than installed: String) -> Bool? {
        let version = tag_name.hasPrefix("v") ? String(tag_name.dropFirst()) : tag_name
        guard !draft, !prerelease,
              version.range(of: #"^[0-9]+(\.[0-9]+){1,2}$"#, options: .regularExpression) != nil else { return nil }
        return version.compare(installed, options: .numeric) == .orderedDescending
    }
}

final class Updates: NSObject {
    static let page = URL(string: "https://github.com/maxjchuang/YuLiang/releases/latest")!
    private let api = URL(string: "https://api.github.com/repos/maxjchuang/YuLiang/releases/latest")!
    private let installed = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
    private let defaults = UserDefaults.standard
    private let item = NSMenuItem()
    private var checking = false
    private var latest: String?

    func attach(to menu: NSMenu) {
        item.title = "检查更新…  ·  v"+installed
        item.target = self
        item.action = #selector(manual)
        menu.addItem(item)
        let download = menu.addItem(withTitle:"查看发布记录",action:#selector(openPage),keyEquivalent:"")
        download.target = self
        checkIfDue()
    }

    @objc private func openPage() { NSWorkspace.shared.open(Self.page) }
    @objc private func manual() {
        if latest != nil { openPage() } else { check(manual:true) }
    }
    func checkIfDue() {
        if let date = defaults.object(forKey:"lastReleaseQuery") as? Date,
           (0..<86400).contains(Date().timeIntervalSince(date)) {
            if let tag = defaults.string(forKey:"availableRelease"),
               Release(tag_name:tag,draft:false,prerelease:false).newer(than:installed) == true {
                latest = tag
                item.title = "下载新版本 "+tag+"…"
            }
            return
        }
        check(manual:false)
    }

    private func check(manual: Bool) {
        guard !checking else { return }
        checking = true
        item.isEnabled = false
        item.title = "正在查询版本…"
        defaults.set(Date(),forKey:"lastReleaseQuery")
        var request = URLRequest(url:api,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:15)
        request.setValue("YuLiang/"+installed,forHTTPHeaderField:"User-Agent")
        request.setValue("application/vnd.github+json",forHTTPHeaderField:"Accept")
        let session = URLSession(configuration:.ephemeral)
        session.dataTask(with:request) { data,response,_ in
            let status = (response as? HTTPURLResponse)?.statusCode
            let release = status == 200 ? data.flatMap{try? JSONDecoder().decode(Release.self,from:$0)} : nil
            DispatchQueue.main.async {
                self.finish(release,manual:manual)
            }
        }.resume()
        session.finishTasksAndInvalidate()
    }

    private func finish(_ release: Release?, manual: Bool) {
        checking = false
        item.isEnabled = true
        item.title = "检查更新…  ·  v"+installed
        var message = "当前无法获取正式版本，请稍后重试。"
        if let release, let newer = release.newer(than:installed) {
            latest = newer ? release.tag_name : nil
            defaults.set(latest,forKey:"availableRelease")
            if newer {
                item.title = "下载新版本 "+release.tag_name+"…"
                message = "发现 "+release.tag_name+"，可在发布页查看变更并下载。"
                if !manual && defaults.string(forKey:"announcedVersion") != release.tag_name {
                    let note = UNMutableNotificationContent()
                    note.title = "余量有新版本"
                    note.body = message
                    UNUserNotificationCenter.current().add(UNNotificationRequest(identifier:"release",content:note,trigger:nil)) { error in
                        if error == nil { self.defaults.set(release.tag_name,forKey:"announcedVersion") }
                    }
                }
            } else { message = "当前已是最新正式版本。" }
        }
        guard manual else { return }
        NSApp.activate(ignoringOtherApps:true)
        let alert = NSAlert()
        alert.messageText = "余量 v"+installed
        alert.informativeText = message
        alert.addButton(withTitle:"好")
        alert.addButton(withTitle:"查看发布页")
        if alert.runModal() == .alertSecondButtonReturn { openPage() }
    }
}
