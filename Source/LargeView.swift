import SwiftUI

struct LargeView:View {
    @ObservedObject var model:Model
    @ObservedObject var browser:LargeBrowser
    @StateObject private var level=LayerReader()
    @StateObject private var review=LayerReader()
    private struct Position {
        let folder:String?
        let query:String
        let kind:Int
        let threshold:Int64
        let access:Int
    }
    @State private var stack=[Position]()
    @State private var links:FolderLinks?
    private func refreshLinks() {
        DispatchQueue.global(qos:.userInitiated).async {
            let info=try? SessionIndex().folderSessions(titles:true)
            DispatchQueue.main.async {links=info}
        }
    }
    @State private var query=""
    @State private var folder:String?
    @State private var kind=0
    @State private var threshold:Int64=GB
    @State private var access=0
    @State private var confirm=false
    @State private var idlePreset=0
    @State private var customDays=45
    private var days:Int {idlePreset<0 ? min(36500,max(1,customDays)):idlePreset}
    private var idleFilter:some View {
        HStack(spacing:5) {
            Picker("闲置时间",selection:$idlePreset) {
                Text("不限闲置时间").tag(0)
                ForEach([7,14,30,60,90,180,365],id:\.self) { n in
                    Text("闲置 ≥ \(n) 天").tag(n)
                }
                Text("自定义天数").tag(-1)
            }.labelsHidden().frame(width:141)
            if idlePreset<0 {
                Text("≥")
                TextField("天数",value:$customDays,format:.number.grouping(.never))
                    .frame(width:52).textFieldStyle(.roundedBorder)
                    .onSubmit {customDays=days}
                Stepper("天",value:$customDays,in:1...36500)
            }
        }.help("按最近写入与关联会话活动中较晚的时间计算。占用中、置顶及时间不明的项目不参与闲置筛选。")
    }

    private var live:FolderReport? {
        guard let folder,level.report?.parent.row.path==folder else {return nil}
        return level.report
    }
    private var filtered:[LargeItem] {
        let source:[LargeItem]
        if let live {
            let known=Dictionary(browser.items.map{($0.path,$0)},uniquingKeysWith:{a,_ in a})
            source=live.children.map{entry in
                if let row=known[entry.row.path],row.inode==entry.row.inode {return row}
                return entry.row.forInspection()
            }
        } else if let folder {
            source=browser.items.filter{LargeLookup.direct($0.path,in:folder)}
        } else {source=browser.items}
        return source.filter {row in
            (days==0 || (row.idle(links) ?? -1)>=days) && row.bytes>=threshold && (kind==0 || row.directory==(kind==2)) &&
            (access==0 || (access==1 && row.selectable) || (access==2 && browser.selected.contains(row.id)) || (access==3 && !row.selectable)) &&
            (query.isEmpty || (folder==nil ? row.short:row.name).localizedCaseInsensitiveContains(query))
        }
    }
    private func navigate(_ row:LargeItem) {
        guard row.directory,!model.cleaning else {return}
        browser.details=row
        review.clear()
        if folder != row.path {
            stack.append(Position(folder:folder,query:query,kind:kind,threshold:threshold,access:access))
        }
        folder=row.path;query="";kind=0;threshold=minimumBytes;access=0
        level.inspect(row.path,browser:browser,model:model)
    }
    private func restore(_ index:Int) {
        guard stack.indices.contains(index) else {return}
        let pos=stack[index]
        stack.removeSubrange(index...)
        folder=pos.folder;query=pos.query;threshold=pos.threshold;kind=pos.kind;access=pos.access
        browser.details=nil; review.clear(); level.clear()
        if let folder {focusFolder(folder)}
    }
    private func up() {
        guard let folder else {return}
        let parent=(folder as NSString).deletingLastPathComponent
        if let i=stack.lastIndex(where:{$0.folder==parent}) {restore(i)}
        else if let row=browser.items.first(where:{$0.directory && $0.path==parent}) {
            if stack.count>1 {stack.removeLast()}
            self.folder=parent; query="";kind=0;threshold=minimumBytes;access=0
            focusFolder(row.path)
        } else {restore(max(0,stack.count-1))}
    }
    private func focusFolder(_ path:String) {
        review.clear()
        browser.details=browser.items.first{$0.path==path} ?? live?.parent.row.forInspection()
        level.inspect(path,browser:browser,model:model)
    }
    private func show(_ row:LargeItem) {
        guard !model.cleaning else {return}
        browser.details=browser.items.first{$0.path==row.path} ?? row.forInspection()
        review.clear()
        if folder != row.path {review.inspect(row.path,browser:browser,model:model)}
    }
    private var location:some View {
        HStack(spacing:8) {
            if let folder {
                Button("全部位置"){restore(0)}
                Button {up()} label:{Label("上一级",systemImage:"chevron.up")}
                if stack.count>1 {
                    Button {restore(stack.count-1)} label:{Image(systemName:"chevron.left")}.help("返回之前浏览的位置")
                }
                Button {if let row=live?.parent.row ?? browser.items.first(where:{$0.path==folder}) {show(row)}} label:{
                    Text(abbreviated(folder)).lineLimit(1).truncationMode(.middle)
                }.buttonStyle(.plain).help("显示当前目录信息")
                Spacer()
                if level.loading {ProgressView().controlSize(.small);Button("停止实测"){level.cancel()}}
                else {Button("实测本层"){focusFolder(folder)}}
            } else {
                Text("启动磁盘").fontWeight(.medium)
                Text("点文件夹进入下一层，点 ⓘ 查看判断依据").foregroundStyle(dim)
                Spacer()
                if days==0 {Text("文件夹含子项，避免重复计算").foregroundStyle(dim)}
            }
            idleFilter
        }.disabled(model.cleaning).font(.callout).padding(.horizontal,22).padding(.bottom,10)
    }
    private func resetFilters() {
        idlePreset=0;query="";kind=0;access=0;threshold=folder==nil ? minimumBytes:0
    }
    private func reload() {
        if !stack.isEmpty {restore(0)}
        level.clear();review.clear();browser.start()
    }
    private func status(_ count:Int) -> String {
        if let live {
            let stamp=live.measured.formatted(date:.omitted,time:.standard)
            return "本层实测 "+stamp+" · 显示 \(count) / \(live.children.count) 项"+(live.skipped>0 ? " · 跳过 \(live.skipped) 项":"")
        }
        return (folder != nil ? "本层快照":"全部位置")+" · \(count) 项 · "+browser.status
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
                    if folder != nil {Text("全部大小").tag(Int64(0))}
                    Text("≥ 100 MB").tag(Int64(100_000_000))
                    Text("≥ 500 MB").tag(Int64(500_000_000))
                    Text("≥ 1 GB").tag(GB)
                    Text("≥ 5 GB").tag(GB*5)
                }.labelsHidden().frame(width:116)
                Picker("筛选",selection:$access) {
                    Text("全部状态").tag(0)
                    Text("可选择").tag(1)
                    Text("已选择").tag(2)
                    Text("仅查看").tag(3)
                }.labelsHidden().frame(width:112)
                Spacer()
                TextField("搜索名称或路径",text:$query).textFieldStyle(.roundedBorder).frame(maxWidth:240)
                Button {browser.refreshUsage()} label:{
                    Image(systemName:"arrow.triangle.2.circlepath")
                }.help("重新检查文件占用").disabled(model.cleaning || browser.checking || browser.items.isEmpty)
                if browser.running {
                    Button("停止扫描"){browser.stop()}
                } else {
                    Button("重新扫描"){reload()}.disabled(model.cleaning)
                }
            }.padding(.horizontal,22).padding(.vertical,13)
            location
            Divider()
            GeometryReader { geo in
                HStack(spacing:0) {
                    list(results).frame(maxWidth:.infinity,maxHeight:.infinity)
                    Divider()
                    sidebar.frame(width:min(395,max(304,geo.size.width*0.34)))
                        .frame(maxHeight:.infinity).background(Color(nsColor:.controlBackgroundColor))
                }
            }
            Divider()
            HStack(spacing:12) {
                if browser.running || model.cleaning {ProgressView().controlSize(.small)}
                Text(status(results.count)).foregroundStyle(dim).font(.callout).lineLimit(1)
                Spacer()
                if !browser.selected.isEmpty {
                    Button("清空选择"){browser.selected=[]}.buttonStyle(.plain).disabled(model.cleaning)
                }
                Text("已选 \(browser.selected.count) 项 · "+amount(browser.nominal)).monospacedDigit()
                Button("复核清理…"){refreshLinks();confirm=true}.buttonStyle(.borderedProminent).tint(teal).controlSize(.large)
                    .disabled(model.cleaning || browser.checking || level.loading || review.loading || browser.selected.isEmpty)
            }.padding(.horizontal,20).padding(.vertical,13).background(paper)
        }
        .onAppear {refreshLinks()}
        .onChange(of:days){_,n in
            browser.selected=[]
            if n>0 {refreshLinks();browser.refreshUsage()}
        }
        .onChange(of:level.report?.measured){_,stamp in
            if stamp != nil,threshold==minimumBytes,let first=live?.children.first,first.row.bytes<minimumBytes {threshold=0}
        }
        .onDisappear {level.clear();review.clear();browser.details=nil}
        .onChange(of:browser.details?.id){_,id in if id==nil {review.clear()}}
        .onChange(of:model.cleaning){_,busy in
            level.clear();review.clear()
            if !busy,let folder {level.inspect(folder,browser:browser,model:model)}
        }
        .sheet(isPresented:$confirm) {
            VStack(alignment:.leading,spacing:14) {
                Text("复核 \(browser.chosen.count) 项 · "+amount(browser.nominal)).font(.title2.bold())
                if days>0 {Text("闲置至少 \(days) 天 · 处理前会重新核对所有子项的写入及会话活动。").foregroundStyle(teal)}
                Text("手选文件和文件夹会整体移入废纸篓。专用命令可能永久移除缓存或设备数据。执行前复查路径、文件大小及占用。")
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
                                Text(FileAdvice.describe(row).impact).font(.callout)
                            }
                            if FolderLinks.relevant(row.path) {
                                SessionEvidence(path:row.path,sessions:links?.sessions(row.path),lastWrite:row.modified)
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
                    Button("确认处理",role:.destructive){confirm=false;browser.clean(using:model,idleDays:days)}
                        .buttonStyle(.borderedProminent).tint(.red).disabled(browser.selected.isEmpty)
                }
            }.frame(width:530).padding(24)
        }
    }

    private func list(_ results:[LargeItem])->some View {
        VStack(spacing:0) {
            if let note=level.note {Text(note).font(.callout).foregroundStyle(amber).padding(8)}
            HStack {
                Text((folder==nil ? "全部位置":"仅本层")+" · \(results.count) 项")
                Spacer()
                if days>0 {Text("≥ \(days) 天 · 估算项清理前复核").foregroundStyle(teal)}
                Text("占用从大到小 ↓")
            }.font(.caption).foregroundStyle(dim).padding(.horizontal,17).padding(.vertical,8)
            Divider()
            if results.isEmpty {
                VStack(spacing:12) {
                    if browser.running || level.loading {ProgressView().controlSize(.small)}
                    else {Image(systemName:"folder.badge.questionmark").font(.largeTitle)}
                    Text(browser.running || level.loading ? "正在检查本层项目…" : "没有符合条件的项目")
                    if !level.loading && (days>0 || threshold>0 || kind != 0 || access != 0 || !query.isEmpty) {
                        Button(days>0 ? "重置筛选":folder==nil ? "查看 100 MB 以上的全部项目":"显示本层所有大小"){resetFilters()}
                    }
                }.foregroundStyle(dim).frame(maxWidth:.infinity,maxHeight:.infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing:0) {
                        ForEach(results) { row in
                            line(row).padding(.horizontal,15)
                                .background(browser.details?.id==row.id ? teal.opacity(0.12):browser.selected.contains(row.path) ? teal.opacity(0.065):Color.clear)
                            Divider().padding(.leading,43)
                        }
                    }
                }.id(folder)
            }
        }.background(paper)
    }
    private func line(_ row:LargeItem) -> some View {
        let on=browser.selected.contains(row.path)
        let facts=live?.children.first(where:{$0.row.path==row.path})
        let advice=FileAdvice.describe(row)
        let recent=facts?.sessions?.first ?? links?.sessions(row.path)?.first
        return HStack(spacing:9) {
            if row.selectable && (days==0 || (row.idle(links) ?? -1)>=days) {
                Toggle("",isOn:Binding(get:{on},set:{value in
                    if value != browser.selected.contains(row.id) {browser.toggle(row)}
                })).toggleStyle(.checkbox).labelsHidden().frame(width:18)
                    .disabled(model.cleaning || browser.checking || level.loading || review.loading)
                    .accessibilityLabel("选择 "+row.name)
            } else {
                Color.clear.frame(width:18,height:18)
            }
            Button {if row.directory {navigate(row)} else {show(row)}} label:{
                HStack(spacing:9) {
                    Image(systemName:row.directory ? "folder.fill":"doc.fill")
                        .font(.system(size:18)).foregroundStyle(row.directory ? Color.accentColor:teal).frame(width:22)
                    VStack(alignment:.leading,spacing:4) {
                        Text(row.name).lineLimit(1).fontWeight(.medium).truncationMode(.middle)
                        if let recent {
                            Text(recent.display+" · 会话闲置 "+String(recent.idle)+" 天").font(.caption).foregroundStyle(teal).lineLimit(1)
                        }
                        Text(folder==nil ? row.short:(facts?.advice.role ?? advice.role)+" · "+(facts.map{String($0.files)+" 个文件"} ?? "快照"))
                            .lineLimit(1).truncationMode(.middle).font(.caption).foregroundStyle(dim)
                    }.frame(maxWidth:.infinity,alignment:.leading)
                    VStack(alignment:.trailing,spacing:4) {
                        HStack(spacing:5) {
                            if let old=browser.previous[row.path],!row.incomplete,old != row.bytes {
                                Text(amount(row.bytes-old,signed:true)).font(.caption).foregroundStyle(old<row.bytes ? amber:teal)
                            }
                            Text((row.incomplete ? "≥ ":"")+amount(row.bytes)).fontWeight(.semibold).monospacedDigit()
                        }
                        if days>0,let n=row.idle(links) {
                            Text((row.estimated ? "估算 ":"")+"闲置 \(n) 天").font(.caption).foregroundStyle(teal)
                        }
                        Text(row.lock ?? facts?.decision ?? advice.decision)
                            .foregroundStyle(row.level == .sensitive ? amber:dim).font(.caption).lineLimit(1)
                    }.frame(maxWidth:171,alignment:.trailing)
                    Image(systemName:"chevron.right").font(.caption).foregroundStyle(dim).opacity(row.directory ? 1:0)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).help(row.path).disabled(model.cleaning)
                .accessibilityLabel((row.directory ? "进入 ":"文件详情 ")+row.name)
            Button {show(row)} label:{Image(systemName:"info.circle").font(.title3).foregroundStyle(dim)}
                .buttonStyle(.plain).help("在右栏查看影响").accessibilityLabel("查看详情 "+row.name)
        }.padding(.vertical,9)
    }
    @ViewBuilder private var sidebar:some View {
        if let row=browser.details {
            details(row).id(row.path)
        } else {
            VStack(alignment:.leading,spacing:14) {
                Label("项目详情",systemImage:"sidebar.right").font(.headline)
                Divider()
                Text("点文件夹进入下一层，点文件查看详情。")
                Text("点行尾的 ⓘ 可以留在当前列表，查看文件类型、最近活动、占用进程和清理影响。")
                Text("勾选只加入待复核清单。选择整个文件夹也会包含没有显示的小文件。").foregroundStyle(dim)
                Spacer()
            }.fixedSize(horizontal:false,vertical:false).padding(18).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
        }
    }
    private func details(_ row:LargeItem) -> some View {
        let reader=row.path==folder ? level:review
        let report=reader.report?.parent.row.path==row.path ? reader.report:nil
        let advice=FileAdvice.describe(row)
        return VStack(alignment:.leading,spacing:10) {
            HStack {
                Label(row.directory ? "文件夹详情":"文件详情",systemImage:row.directory ? "folder":"doc")
                    .foregroundStyle(dim).font(.callout)
                Spacer()
                if row.directory && row.path != folder {
                    Button("进入文件夹"){navigate(row)}.disabled(model.cleaning)
                }
            }
            ScrollView {
                VStack(alignment:.leading,spacing:12) {
                    Text(row.name).font(.title3.bold()).textSelection(.enabled).lineLimit(3)
                    HStack(alignment:.firstTextBaseline) {
                        Text((row.incomplete ? "≥ ":"")+amount(row.bytes)).font(.title.bold())
                        Text(report==nil ? "扫描记录":"本次实测").foregroundStyle(dim).font(.caption)
                    }
                    Text(row.short).textSelection(.enabled).font(.system(.caption,design:.monospaced))
                        .fixedSize(horizontal:false,vertical:true)
                    if let reason=row.lock {
                        Label(reason,systemImage:"info.circle").foregroundStyle(amber)
                    }
                    Divider()
                    GitLookupView(path:row.path).id(row.path)
                    if FolderLinks.relevant(row.path) {
                        SessionEvidence(path:row.path,sessions:report?.parent.sessions ?? links?.sessions(row.path),
                                        lastWrite:report?.parent.latest ?? row.modified)
                    }
                    if let report {
                        FolderDecision(report:report) {child in
                            if child.directory {navigate(child)} else {show(child)}
                        }
                    } else {
                        Text(advice.role+" · "+advice.decision).fontWeight(.medium).foregroundStyle(teal)
                        Text(advice.impact)
                        Text(advice.next).foregroundStyle(dim)
                        if reader.loading {ProgressView("核对内容和占用…").controlSize(.small);Button("停止实测"){reader.cancel()}}
                        if let note=reader.note {Text(note).foregroundStyle(amber)}
                    }
                    if row.selectable,let target=row.target {
                        Divider()
                        Label(target.action.label,systemImage:row.level == .sensitive ? "exclamationmark.triangle":"info.circle")
                            .foregroundStyle(row.level == .sensitive ? amber:dim)
                        if target.action == .manual {
                            Text(row.directory ? "整目录移入废纸篓，包括筛选范围外的文件。":"移入废纸篓后可在清空前放回。").font(.callout)
                        }
                    }
                }.frame(maxWidth:.infinity,alignment:.leading)
            }
            Divider()
            HStack {
                Button("在访达中显示"){NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath:row.path)])}
                Spacer()
                if row.selectable && (days==0 || (row.idle(links) ?? -1)>=days) {
                    Button(browser.selected.contains(row.path) ? "取消选择":"选择此项"){browser.toggle(row)}
                        .disabled(model.cleaning || browser.checking || review.loading || level.loading)
                } else {Text("仅查看").foregroundStyle(dim).font(.callout)}
            }
        }.padding(16)
    }
}
