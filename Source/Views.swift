import SwiftUI

let teal=Color(red:0.02,green:0.52,blue:0.46)
let amber=Color(red:0.82,green:0.47,blue:0.09)
let paper=Color(nsColor:.controlBackgroundColor)
let dim=Color.secondary
struct Dashboard:View {
    @ObservedObject var model:Model
    @StateObject private var browser=LargeBrowser()
    @ObservedObject var trees:Worktrees
    let monitor:SpaceMonitor
    @State private var openEvents=false
    @StateObject private var sessions=Sessions()
    @State private var page=CommandLine.arguments.contains("--trends") ? 4 : CommandLine.arguments.contains("--sessions") ? 3 : (CommandLine.arguments.contains("--worktrees") ? 2 : (CommandLine.arguments.contains("--explore") ? 1:0))
    @State private var area:QuickArea?
    @State private var expanded=false
    @State private var confirm=false
    @State private var history=false
    var body:some View {
        VStack(spacing:0) {
            header
            Divider()
            if page==4 {
                TrendsView(monitor:monitor,model:model,openEvents:openEvents)
            } else if page==3 {
                SessionView(sessions:sessions,model:model)
            } else if page==2 {
                WorktreeView(model:model,trees:trees)
            } else if page==1 {
                LargeView(model:model,browser:browser)
                    .onAppear { if !browser.running && browser.items.isEmpty { browser.openLastScan() } }
            } else if let active=area {
                HStack {
                    Button {area=nil} label:{Label("返回快速清理",systemImage:"chevron.left")}
                        .disabled(model.cleaning)
                    Text(active.rawValue).font(.headline)
                    Spacer()
                    Text(active.impact).font(.callout).foregroundStyle(dim)
                }.padding(.horizontal,20).padding(.vertical,10)
                Divider()
                if active == .workspace {
                    SessionView(sessions:sessions,model:model,quick:true)
                } else {
                    WorktreeView(model:model,trees:trees,quick:active).id(active.rawValue)
                }
            } else {
            ScrollView {
                VStack(spacing:16) {
                    QuickMaintenance(trees:trees,sessions:sessions,model:model,area:$area)
                    HStack(alignment:.top,spacing:16) {
                        group("可安全清理",icon:"checkmark.shield.fill",tint:teal,rows:model.safe)
                        group("按需确认",icon:"hand.raised.fill",tint:amber,rows:model.large)
                    }
                    DisclosureGroup(isExpanded:$expanded) {
                        VStack(spacing:2) {
                            ForEach(model.others) { t in row(t,color:dim) }
                            if model.others.isEmpty { Text("暂无其他项目").foregroundStyle(dim).padding() }
                        }.padding(.top,8)
                    } label:{
                        Text("其他项目与受保护占用").fontWeight(.medium)
                        Spacer()
                        Text("小于 1 GB 或仅供查看").foregroundStyle(dim).font(.caption)
                    }.padding(15).background(paper,in:RoundedRectangle(cornerRadius:14))
                }.padding(18)
            }
            Divider()
            footer
            }
        }
        .background(Color(nsColor:.windowBackgroundColor))
        .overlay(alignment:.trailing) {
            if let t=model.focus {
                Color.black.opacity(0.12).onTapGesture{ model.focus=nil }
                drawer(t).frame(width:350).background(.regularMaterial).shadow(color:.black.opacity(0.14),radius:16)
                    .transition(.move(edge:.trailing))
            }
        }
        .animation(.easeOut(duration:0.2),value:model.focus?.id)
        .frame(minWidth:855,minHeight:560)
        .onChange(of:sessions.removed) { _, paths in
            guard !paths.isEmpty else {return}
            if browser.running {browser.stop()}
            browser.clearSelection()
            browser.details=nil
            browser.items.removeAll { row in paths.contains{covers($0,row.path) || covers(row.path,$0)} }
            browser.status="会话已处理 · 重新扫描可刷新占用"
        }
        .onChange(of:trees.removedPaths) { _,paths in
            guard !paths.isEmpty else {return}
            if browser.running {browser.stop()}
            browser.clearSelection()
            browser.details=nil
            browser.items.removeAll { row in paths.contains{covers($0,row.path) || covers(row.path,$0)} }
            browser.status="工作树已清理 · 重新扫描可刷新目录占用"
        }
        .onReceive(NotificationCenter.default.publisher(for:.showTrends)) { notice in
            guard !model.cleaning else {return}
            openEvents=notice.object as? String=="alerts"
            page=4
        }
        .onChange(of:page){_,value in if value != 4 {openEvents=false}; if value != 0 {area=nil}}
        .sheet(isPresented:$confirm) { confirmation }
        .sheet(isPresented:$history) { timeline }
        .sheet(item:$model.report) { r in result(r) }
        .alert(appTitle,isPresented:Binding(get:{model.failure != nil},set:{if !$0 {model.failure=nil}})) {
            Button("知道了"){ model.failure=nil }
        } message:{ Text(model.failure ?? "") }
    }
    var header:some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Image(systemName:"externaldrive.fill").font(.title2).foregroundStyle(teal)
                Text(appTitle).font(.title3.bold())
                Picker("扫描方式",selection:$page) {
                    Text("快速清理").tag(0)
                    Text("大文件与文件夹").tag(1)
                    Text("工作树").tag(2)
                    Text("Codex 会话").tag(3)
                    Text("空间动态").tag(4)
                }.labelsHidden().pickerStyle(.segmented).frame(minWidth:415,idealWidth:505,maxWidth:520).disabled(model.cleaning)
                Spacer()
                if page>=3,let disk=model.disk {
                    Text(amount(disk.free)+" 可用").fontWeight(.medium).foregroundStyle(disk.free<25*GB ? amber:teal)
                }
                Button {history=true} label:{Label("体检记录",systemImage:"clock.arrow.circlepath")}
                if page==0 && area==nil {
                    Button {
                        model.scan()
                        if sessions.selected.isEmpty && sessions.unlocked.isEmpty {sessions.scan()}
                        if trees.idleSelected.isEmpty && !trees.knownRegistries.isEmpty {trees.scanIdle(model,quick:true)}
                    } label:{Label("重新体检",systemImage:"arrow.clockwise")}.disabled(model.scanning || model.cleaning)
                }
            }
            if page < 3 && !(page==0 && area != nil) {
            if let d=model.disk {
                let ratio=Double(d.free)/Double(d.total)
                HStack(alignment:.firstTextBaseline,spacing:9) {
                    Text(amount(d.free)).font(.system(size:33,weight:.semibold,design:.rounded)).monospacedDigit()
                    Text("可用 / "+amount(d.total)).foregroundStyle(dim)
                    Spacer()
                    if d.vm>=0 { Text("虚拟内存  "+amount(d.vm)).foregroundStyle(dim).monospacedDigit() }
                    Text(String(format:"剩余 %.1f%%",ratio*100)).fontWeight(.semibold)
                        .foregroundStyle(d.free<25*GB ? amber : teal)
                }
                GeometryReader { proxy in
                    Capsule().fill(teal.opacity(0.22)).overlay(alignment:.leading) {
                        Capsule().fill(d.free<25*GB ? amber : teal).frame(width:proxy.size.width*(1-ratio))
                    }
                }.frame(height:7)
                if let msg=model.warningText {
                    Label(msg,systemImage:"exclamationmark.triangle.fill").font(.callout).foregroundStyle(amber)
                }
            } else { Text("磁盘读数暂不可用") }
            }
        }.padding(.horizontal,26).padding(.top,12).padding(.bottom,18).background(paper)
    }
    func group(_ title:String,icon:String,tint:Color,rows:[Target]) -> some View {
        VStack(alignment:.leading,spacing:0) {
            HStack {
                Image(systemName:icon).foregroundStyle(tint)
                Text(title).font(.system(size:16,weight:.semibold))
                Spacer()
                if tint==teal {
                    Button("一键勾选") { model.selected.formUnion(rows.filter{model.canSelect($0)}.map(\.id)) }
                        .buttonStyle(.plain).foregroundStyle(teal).disabled(!rows.contains{model.canSelect($0)})
                } else { Text("≥ 1 GB").font(.callout).foregroundStyle(dim) }
            }.padding(16)
            Divider().padding(.horizontal,14)
            if rows.isEmpty {
                VStack(spacing:9) {
                    if model.scanning { ProgressView().controlSize(.small) }
                    else { Image(systemName:"checkmark.circle").font(.title2) }
                    Text(model.scanning ? "正在统计…" : "暂无符合条件的项目")
                }.foregroundStyle(dim).frame(maxWidth:.infinity,minHeight:112)
            }
            ForEach(rows) { t in row(t,color:tint) }
        }.padding(.bottom,5).frame(maxWidth:.infinity).background(paper,in:RoundedRectangle(cornerRadius:15))
    }
    func row(_ t:Target,color:Color) -> some View {
        let r=model.readings[t.id]
        let on=model.selected.contains(t.id)
        return HStack(spacing:10) {
            if t.action == .view || r?.lock != nil {
                Image(systemName:"lock.fill").foregroundStyle(dim).frame(width:18).help(r?.lock ?? "仅查看")
            } else {
                Button { model.toggle(t) } label:{
                    Image(systemName:on ? "checkmark.square.fill":"square").font(.system(size:17))
                        .foregroundStyle(on ? teal : dim).frame(width:18)
                }.buttonStyle(.plain).disabled(!model.canSelect(t)).accessibilityLabel("勾选 "+t.name)
            }
            Button { model.focus=t } label:{
                HStack(spacing:9) {
                    Image(systemName:t.icon).font(.system(size:15)).foregroundStyle(color)
                        .frame(width:31,height:31).background(color.opacity(0.1),in:RoundedRectangle(cornerRadius:9))
                    VStack(alignment:.leading,spacing:5) {
                        Text(t.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                        Text(r?.lock ?? t.hint).font(.caption).foregroundStyle(dim).lineLimit(1)
                    }
                    Spacer(minLength:2)
                    VStack(alignment:.trailing,spacing:4) {
                        Text(r.map{ $0.partial ? "未读全" : amount($0.size) } ?? "按需统计").fontWeight(.medium).monospacedDigit()
                        if let old=model.last[t.id],let r=r,!r.partial,r.size != old {
                            Text(amount(r.size-old,signed:true)).font(.caption).foregroundStyle(r.size>old ? amber:teal)
                        }
                    }.fixedSize()
                    Image(systemName:"chevron.right").font(.caption2).foregroundStyle(.tertiary)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).help(t.name+" · "+t.hint)
        }.padding(.horizontal,14).padding(.vertical,10).background(on ? teal.opacity(0.07):Color.clear)
    }
    var footer:some View {
        HStack(spacing:13) {
            if model.scanning || model.cleaning { ProgressView().controlSize(.small) }
            Text(model.status).foregroundStyle(dim).lineLimit(1)
            Spacer()
            if !model.selected.isEmpty {
                Button("取消勾选"){model.selected=[]}.buttonStyle(.plain).foregroundStyle(dim).disabled(model.cleaning)
            }
            Text("已选 \(model.selected.count) 项 · "+amount(model.nominal)).fontWeight(.medium)
            Button("复核清理…"){ confirm=true }.controlSize(.large).buttonStyle(.borderedProminent).tint(teal)
                .disabled(model.selected.isEmpty || model.cleaning || model.checking)
        }.padding(.horizontal,24).padding(.vertical,15).background(paper)
    }
    func drawer(_ t:Target) -> some View {
        VStack(alignment:.leading,spacing:19) {
            HStack {
                Image(systemName:t.icon).font(.title).foregroundStyle(teal)
                Spacer()
                Button { model.focus=nil } label:{Image(systemName:"xmark.circle.fill").font(.title2).foregroundStyle(dim)}
                    .buttonStyle(.plain).keyboardShortcut(.cancelAction)
            }
            Text(t.name).font(.title2.bold()).textSelection(.enabled).lineLimit(4)
            if let r=model.readings[t.id] {
                Text((r.partial ? "已读部分  ":"")+amount(r.size)).font(.title.bold().monospacedDigit())
                if let note=r.lock { Label(note,systemImage:"lock.fill").foregroundStyle(amber) }
                if let old=model.last[t.id], !r.partial { Text("较上次  "+amount(r.size-old,signed:true)).foregroundStyle(dim) }
            }
            Divider()
            Text(t.action.label).font(.headline).textSelection(.enabled)
            Text(t.impact).foregroundStyle(dim).lineSpacing(4).fixedSize(horizontal:false,vertical:true)
            Text("所在位置").font(.headline)
            Text(t.short).font(.system(.callout,design:.monospaced)).textSelection(.enabled).lineLimit(6)
            Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath:t.path)]) }
            Spacer()
            if t.slow && model.readings[t.id]==nil {
                Button("完整统计受保护目录（可能需数分钟）"){model.scan(includeSlow:true)}.disabled(model.scanning || model.cleaning)
            } else if t.action != .view {
                Button(model.selected.contains(t.id) ? "取消勾选":"勾选此项") {model.toggle(t);model.focus=nil}
                    .buttonStyle(.borderedProminent).tint(teal).disabled(!model.canSelect(t))
            }
        }.padding(25).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
    }
    var confirmation:some View {
        VStack(alignment:.leading,spacing:16) {
            Text("复核 \(model.chosen.count) 项 · "+amount(model.nominal)).font(.title2.bold())
            Text("将逐项复查路径和占用。缓存清除后无法撤销，移入废纸篓的项目仍占用空间。").foregroundStyle(dim)
            ScrollView {
                VStack(alignment:.leading,spacing:12) {
                    ForEach(model.chosen) { t in
                        Text(t.name+" · "+t.action.label).fontWeight(.semibold)
                        Text(t.short).font(.caption).foregroundStyle(dim).textSelection(.enabled)
                        Text(t.impact).font(.callout)
                        Divider()
                    }
                }.frame(maxWidth:.infinity,alignment:.leading)
            }.frame(maxHeight:300)
            HStack {
                Spacer()
                Button("取消"){confirm=false}.keyboardShortcut(.cancelAction)
                Button("确认处理",role:.destructive){confirm=false;browser.stop();browser.items=[];browser.selected=[];model.clean()}.buttonStyle(.borderedProminent).tint(.red)
            }
        }.padding(25).frame(width:510)
    }
    func result(_ r:Report) -> some View {
        VStack(alignment:.leading,spacing:14) {
            Text("处理结果").font(.title.bold())
            Text("所选表面体积  "+amount(r.nominal))
            if let after=r.after {
                Text("磁盘可用空间净变化  "+amount(after-r.before,signed:true)).font(.title2.bold())
                Text(amount(r.before)+"  →  "+amount(after)).foregroundStyle(dim)
            } else { Text("未能读取处理后的可用空间") }
            Text("净变化包含同期虚拟内存和其他应用写入。共享文件块及废纸篓可能影响回收量。").foregroundStyle(dim)
            ScrollView { VStack(alignment:.leading,spacing:10) {
                ForEach(r.notes.indices,id:\.self){ i in Text(r.notes[i]) }
            }.frame(maxWidth:.infinity,alignment:.leading) }.frame(maxHeight:200)
            Button("完成"){model.report=nil}.keyboardShortcut(.defaultAction)
        }.padding(24).frame(width:490)
    }
    var timeline:some View {
        VStack(alignment:.leading,spacing:14) {
            Text("体检记录").font(.title2.bold())
            Text("本机保留最近 60 次体检。列表中的增减量与上次读数比较。").foregroundStyle(dim)
            List(Array(model.history.reversed()),id:\.date) { snap in
                HStack {
                    Text(snap.date.formatted(date:.abbreviated,time:.standard))
                    Spacer()
                    Text(amount(snap.free)+" 可用").monospacedDigit()
                }.padding(.vertical,5)
            }.frame(height:210)
            Text("菜单栏每分钟检查一次。低于 25 GB、低于 10 GB 或 15 分钟下降 5 GB 时提醒。").font(.callout).foregroundStyle(dim)
            HStack {
                Toggle("登录时启动",isOn:Binding(get:{model.login},set:{_ in model.toggleLogin()}))
                Spacer()
                Button("完成"){history=false}.keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width:470)
    }
}

enum QuickArea:String,CaseIterable {
    case dependencies="闲置工作树依赖"
    case merged="已合入工作树"
    case workspace="Codex 工作区"
    var icon:String {
        switch self {
        case .dependencies:return "shippingbox"
        case .merged:return "arrow.triangle.branch"
        case .workspace:return "folder.badge.gearshape"
        }
    }
    var impact:String {
        switch self {
        case .dependencies:return "仅清依赖，保留源码和分支"
        case .merged:return "核实合入后移除工作树及本地分支"
        case .workspace:return "按文件复核，保留对话和成果"
        }
    }
}

struct QuickMaintenance:View {
    @ObservedObject var trees:Worktrees
    @ObservedObject var sessions:Sessions
    @ObservedObject var model:Model
    @Binding var area:QuickArea?

    private func summary(_ item:QuickArea) -> String {
        switch item {
        case .dependencies:
            if trees.idleScanning {return "检查中 · 已查 \(trees.idleRows.count) 项"}
            guard trees.idleInspected else {return "检查闲置 ≥ \(trees.idleDays) 天的依赖"}
            let rows=trees.idleCandidates
            if rows.isEmpty {return "已查 \(trees.idleRows.count) 项 · 暂无候选"}
            return "\(rows.count) 项 · "+amount(rows.reduce(Int64(0)){$0+$1.bytes})
        case .merged:
            if trees.scanning && !trees.idleScanning {return "核实中 · 已查 \(trees.rows.count) 项"}
            guard trees.inspected else {return "点击核查 MR / PR 和本地改动"}
            let rows=trees.candidates
            if rows.isEmpty {return "已查 \(trees.rows.count) 项 · 暂无候选"}
            return "\(rows.count) 项 · "+trees.selectedSize(rows)
        case .workspace:
            if sessions.busy {return "正在核对会话与占用…"}
            guard sessions.loaded else {return "检查闲置工作文件"}
            if sessions.inventory.protectionError != nil || sessions.inventory.rows.isEmpty {return sessions.status}
            let rows=sessions.inventory.rows.filter{$0.part == .scratch && $0.days>=sessions.days && sessions.reason($0)==nil}
            let days=max(7,sessions.days)
            return "≥ \(days) 天 · \(rows.count) 项 · "+amount(rows.reduce(Int64(0)){$0+$1.bytes})
        }
    }
    private func card(_ item:QuickArea) -> some View {
        let waiting=item != .workspace && (trees.busy && (item == .dependencies) != trees.idleScanning || !trees.measuring.isEmpty && !trees.scanning)
        return Button {
            if item == .workspace {sessions.part = .scratch}
            area=item
        } label:{
            VStack(alignment:.leading,spacing:7) {
                HStack {
                    Image(systemName:item.icon).foregroundStyle(teal)
                    Text(item.rawValue).fontWeight(.semibold)
                    Spacer()
                    Image(systemName:"chevron.right").font(.caption).foregroundStyle(dim)
                }
                Text(waiting ? "等待当前工作树检查完成":summary(item)).foregroundStyle(teal)
                    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
                Text(item.impact).font(.callout).foregroundStyle(dim).lineLimit(1).minimumScaleFactor(0.85)
            }.padding(14).frame(maxWidth:.infinity,alignment:.leading)
                .background(paper,in:RoundedRectangle(cornerRadius:13)).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(item.rawValue).accessibilityValue(summary(item))
            .disabled(model.cleaning || waiting)
    }
    var body:some View {
        VStack(alignment:.leading,spacing:9) {
            HStack {
                Text("智能清理").font(.headline)
                Spacer()
                Text("候选单独复核 · 不计入一键勾选").font(.caption).foregroundStyle(dim)
            }
            HStack(spacing:12) {ForEach(QuickArea.allCases,id:\.self){card($0)}}
        }.onAppear {
            if !sessions.loaded && !model.cleaning {sessions.scan()}
            if !trees.idleInspected && !trees.busy && !trees.knownRegistries.isEmpty && trees.idleSelected.isEmpty {
                trees.scanIdle(model,quick:true)
            }
        }
    }
}
