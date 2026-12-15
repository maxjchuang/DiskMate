import SwiftUI

struct LargeView:View {
    @ObservedObject var model:Model
    @ObservedObject var browser:LargeBrowser
    @State private var query=""
    @State private var folder:String?
    @State private var kind=0
    @State private var threshold:Int64=GB
    @State private var access=0
    @State private var challenge:LargeItem?
    @State private var confirm=false

    private var filtered:[LargeItem] {
        browser.items.filter { row in
            row.bytes>=threshold && (kind==0 || row.directory==(kind==2)) &&
            (access==0 || (access==1 && row.canUnlock) || (access==2 && row.selectable)) &&
            (query.isEmpty || row.short.localizedCaseInsensitiveContains(query)) &&
            (folder.map{row.path.hasPrefix($0+"/")} ?? true)
        }
    }
    var body:some View {
        let results=filtered
        VStack(spacing:0) {
            HStack(spacing:12) {
                Picker("类型",selection:$kind) {
                    Text("全部").tag(0)
                    Text("文件").tag(1)
                    Text("文件夹").tag(2)
                }.pickerStyle(.segmented).labelsHidden().frame(width:192)
                Picker("大小",selection:$threshold) {
                    Text("≥ 100 MB").tag(Int64(100_000_000))
                    Text("≥ 500 MB").tag(Int64(500_000_000))
                    Text("≥ 1 GB").tag(GB)
                    Text("≥ 5 GB").tag(GB*5)
                }.labelsHidden().frame(width:116)
                Picker("保护状态",selection:$access) {
                    Text("全部状态").tag(0)
                    Text("可解锁").tag(1)
                    Text("已解锁").tag(2)
                }.labelsHidden().frame(width:112)
                Spacer()
                TextField("搜索名称或路径",text:$query).textFieldStyle(.roundedBorder).frame(maxWidth:240)
                Button {browser.refreshUsage()} label:{
                    Image(systemName:"arrow.triangle.2.circlepath")
                }.help("重新检查文件占用").disabled(model.cleaning || browser.unlocking != nil || browser.items.isEmpty)
                if browser.running {
                    Button("停止扫描"){browser.stop()}
                } else {
                    Button("重新扫描"){folder=nil;browser.start()}.disabled(model.cleaning)
                }
            }.padding(.horizontal,22).padding(.vertical,13)
            HStack(spacing:8) {
                if let folder {
                    Button { self.folder=nil } label:{Label("全部位置",systemImage:"chevron.left")}
                    Text(folder).lineLimit(1).truncationMode(.middle)
                } else {
                    Text("启动磁盘 · \(results.count) 项")
                    Label("普通保护",systemImage:"lock.fill").foregroundStyle(teal).padding(.leading,6)
                    Label("高风险保护",systemImage:"lock.fill").foregroundStyle(amber)
                    Label("系统保护",systemImage:"lock.shield.fill").foregroundStyle(Color.red)
                    Text("点击绿锁或橙锁解锁").foregroundStyle(dim)
                }
                Spacer()
                if browser.hasGrants {
                    Button("全部上锁"){browser.relock()}.disabled(model.cleaning)
                }
                Text("占用从大到小 ↓").foregroundStyle(dim)
            }.font(.callout).padding(.horizontal,24).padding(.bottom,10)
            Divider()
            if results.isEmpty {
                VStack(spacing:12) {
                    if browser.running {ProgressView().controlSize(.small)}
                    else {Image(systemName:"folder.badge.questionmark").font(.largeTitle)}
                    Text(browser.running ? "正在查找符合条件的项目…" : "没有符合条件的项目")
                    Button("查看 100 MB 以上的全部项目") {
                        threshold=100_000_000; access=0; query=""; folder=nil; kind=0
                    }
                }.foregroundStyle(dim).frame(maxWidth:.infinity,maxHeight:.infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing:0) {
                        ForEach(results) { row in
                            line(row).padding(.horizontal,24)
                                .background(browser.selected.contains(row.path) ? teal.opacity(0.075):Color.clear)
                            Divider().padding(.leading,54)
                        }
                    }
                }.background(paper)
            }
            Divider()
            HStack(spacing:12) {
                if browser.running || model.cleaning {ProgressView().controlSize(.small)}
                Text(browser.status).foregroundStyle(dim).font(.callout).lineLimit(1)
                Spacer()
                if !browser.selected.isEmpty {
                    Button("清空选择"){browser.selected=[]}.buttonStyle(.plain).disabled(model.cleaning)
                }
                Text("已选 \(browser.selected.count) 项 · "+amount(browser.nominal)).monospacedDigit()
                Button("复核清理…"){confirm=true}.buttonStyle(.borderedProminent).tint(teal).controlSize(.large)
                    .disabled(model.cleaning || browser.unlocking != nil || browser.selected.isEmpty)
            }.padding(.horizontal,20).padding(.vertical,13).background(paper)
        }
        .overlay(alignment:.trailing) {
            if let row=browser.details {
                Color.black.opacity(0.13).onTapGesture{browser.details=nil}
                details(row).frame(width:355).background(.regularMaterial).shadow(color:.black.opacity(0.15),radius:12)
            }
        }
        .sheet(item:$challenge) { row in
            VStack(alignment:.leading,spacing:16) {
                Label("临时解锁高风险项目？",systemImage:"exclamationmark.triangle.fill")
                    .font(.title2.bold()).foregroundStyle(amber)
                Text(row.path).font(.system(.body,design:.monospaced)).textSelection(.enabled)
                    .fixedSize(horizontal:false,vertical:true)
                Text((row.directory ? "整个文件夹及其内容 · ":"文件 · ")+amount(row.bytes)).fontWeight(.semibold)
                Text(row.warning).fixedSize(horizontal:false,vertical:true)
                Text("只解锁这一项。解锁后需手动勾选，再复核清理。"+(row.directory ? "选择文件夹会一起处理所有子项。":"")+"重新扫描或退出应用后恢复保护。")
                    .foregroundStyle(dim).fixedSize(horizontal:false,vertical:true)
                HStack {
                    Spacer()
                    Button("取消"){challenge=nil}.keyboardShortcut(.cancelAction)
                    Button("确认临时解锁"){
                        challenge=nil
                        browser.unlock(row,confirmed:true)
                    }.buttonStyle(.borderedProminent).tint(amber)
                }
            }.padding(24).frame(width:475)
        }
        .alert("无法解锁",isPresented:Binding(get:{browser.message != nil},set:{if !$0 {browser.message=nil}})) {
            Button("知道了"){browser.message=nil}
        } message:{Text(browser.message ?? "")}
        .sheet(isPresented:$confirm) {
            VStack(alignment:.leading,spacing:14) {
                Text("复核 \(browser.chosen.count) 项 · "+amount(browser.nominal)).font(.title2.bold())
                Text("手选文件和文件夹会整体移入废纸篓。专用命令可能永久移除缓存或设备数据。执行前将复查占用，处理后全部上锁。")
                    .foregroundStyle(dim).fixedSize(horizontal:false,vertical:true)
                ScrollView {
                    VStack(alignment:.leading,spacing:10) {
                        ForEach(browser.chosen) { row in
                            HStack {
                                Text(row.target?.action.label ?? "").fontWeight(.semibold)
                                Spacer()
                                Text(amount(row.bytes)).monospacedDigit()
                                Button("移除"){browser.toggle(row)}
                            }
                            if row.level == .sensitive {
                                Label(row.directory ? "高风险 · 整个文件夹及其内容":"高风险文件",systemImage:"exclamationmark.triangle.fill")
                                    .foregroundStyle(amber).fontWeight(.semibold)
                                Text(row.warning).font(.callout)
                            }
                            Text(row.path).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                            if row.target?.action != .manual {Text(row.target?.impact ?? "").font(.caption).foregroundStyle(dim)}
                            Divider()
                        }
                    }
                }.frame(maxHeight:310)
                HStack {
                    Spacer()
                    Button("取消"){confirm=false}.keyboardShortcut(.cancelAction)
                    Button("确认处理",role:.destructive){confirm=false;browser.clean(using:model)}
                        .buttonStyle(.borderedProminent).tint(.red).disabled(browser.selected.isEmpty)
                }
            }.frame(width:530).padding(24)
        }
    }

    private func line(_ row:LargeItem) -> some View {
        let on=browser.selected.contains(row.path)
        return HStack(spacing:12) {
            if row.selectable {
                Button {browser.toggle(row)} label:{
                    Image(systemName:on ? "checkmark.square.fill":"square")
                        .font(.system(size:17)).foregroundStyle(on ? teal:dim).frame(width:19)
                }.buttonStyle(.plain).disabled(model.cleaning).accessibilityLabel("选择 "+row.name)
            } else {
                Button {activateLock(row)} label:{
                    if browser.unlocking==row.id {
                        ProgressView().controlSize(.small).frame(width:19)
                    } else {
                        Image(systemName:row.canUnlock ? "lock.fill":"lock.shield.fill")
                            .foregroundStyle(tint(row)).frame(width:19,height:28).contentShape(Rectangle())
                    }
                }.buttonStyle(.plain).help(row.lock ?? (row.level.rawValue+" · 点击临时解锁"))
                    .accessibilityLabel((row.canUnlock ? "解锁 ":"查看保护原因 ")+row.name)
                    .disabled(model.cleaning || browser.unlocking != nil)
            }
            Button {browser.details=row} label:{
                HStack(spacing:12) {
                    Image(systemName:row.directory ? "folder.fill":"doc.fill")
                        .font(.system(size:20)).foregroundStyle(row.directory ? Color.accentColor:teal).frame(width:26)
                    VStack(alignment:.leading,spacing:4) {
                        Text(row.name).lineLimit(1).fontWeight(.medium).truncationMode(.middle)
                        Text(row.short).lineLimit(1).truncationMode(.middle).font(.caption).foregroundStyle(dim)
                    }
                    Spacer(minLength:4)
                    Text(row.selectable ? "已解锁" : (row.lock ?? row.level.rawValue))
                        .foregroundStyle(row.selectable ? teal : (row.canUnlock ? tint(row):dim))
                        .font(.callout).lineLimit(1).frame(width:145,alignment:.trailing)
                    VStack(alignment:.trailing,spacing:2) {
                        Text((row.incomplete ? "≥ ":"")+amount(row.bytes)).fontWeight(.semibold).monospacedDigit()
                        if let old=browser.previous[row.path],!row.incomplete,old != row.bytes {
                            Text(amount(row.bytes-old,signed:true)).font(.caption).foregroundStyle(old<row.bytes ? amber:teal)
                        }
                    }.frame(width:114,alignment:.trailing)
                    Image(systemName:"chevron.right").foregroundStyle(.tertiary)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).help(row.path)
        }.padding(.vertical,8)
    }
    private func tint(_ row:LargeItem) -> Color {
        switch row.level {
        case .ordinary:return teal
        case .sensitive:return amber
        case .system:return .red
        }
    }
    private func activateLock(_ row:LargeItem) {
        guard row.canUnlock else {browser.details=row;return}
        if row.level == .sensitive {challenge=row}
        else {browser.unlock(row)}
    }
    private func details(_ row:LargeItem) -> some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Text(row.directory ? "文件夹":"文件").foregroundStyle(dim)
                Spacer()
                Button {browser.details=nil} label:{Image(systemName:"xmark.circle.fill").font(.title2)}
                    .buttonStyle(.plain).keyboardShortcut(.cancelAction)
            }
            ScrollView {
                VStack(alignment:.leading,spacing:13) {
                    Text(row.name).font(.title3.bold()).textSelection(.enabled)
                    Text((row.incomplete ? "至少 ":"")+amount(row.bytes)).font(.title.bold())
                    if let date=row.modified {Text("修改于 "+date.formatted(date:.abbreviated,time:.shortened)).foregroundStyle(dim)}
                    Divider()
                    Label(row.level.rawValue+(row.selectable ? " · 本次已解锁":""),systemImage:row.selectable ? "lock.open.fill":"lock.fill")
                        .foregroundStyle(tint(row)).fontWeight(.medium)
                    if let reason=row.lock {
                        Text(reason).foregroundStyle(dim)
                        if row.target != nil && reason != "缺少匹配的 pnpm" {
                            Button("重新检查占用"){browser.refreshUsage()}.disabled(browser.unlocking != nil || model.cleaning)
                        }
                    }
                    if row.level == .sensitive {Text(row.warning).foregroundStyle(dim)}
                    if row.canUnlock,let target=row.target {
                        Text(target.action.label).bold()
                        Text(target.impact).foregroundStyle(dim).lineSpacing(3)
                    }
                    Text(row.path).textSelection(.enabled).font(.system(.callout,design:.monospaced))
                    Button("在访达中显示"){NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath:row.path)])}
                    if row.directory {
                        Button("查看此目录下的大项") {
                            folder=row.path; query=""; kind=0; threshold=100_000_000
                            access=0; browser.details=nil
                        }
                    }
                }.frame(maxWidth:.infinity,alignment:.leading)
            }
            if row.selectable {
                HStack {
                    Button("重新上锁"){browser.relock(row.path)}
                    Spacer()
                    Button(browser.selected.contains(row.path) ? "取消选择":"选择此项") {
                        browser.toggle(row);browser.details=nil
                    }.buttonStyle(.borderedProminent).tint(teal)
                }.disabled(model.cleaning)
            } else if row.canUnlock {
                Button(browser.unlocking==row.path ? "核查占用中…":"临时解锁此项"){activateLock(row)}
                    .buttonStyle(.borderedProminent).tint(tint(row)).disabled(model.cleaning || browser.unlocking != nil)
            }
        }.padding(21).frame(maxHeight:.infinity)
    }
}
