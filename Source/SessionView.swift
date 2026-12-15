import SwiftUI

struct SessionView:View {
    @ObservedObject var sessions:Sessions
    @ObservedObject var model:Model
    @State private var search=""
    @State private var scope=0
    @State private var onlyFree=false
    @State private var detail:SessionItem?
    @State private var challenge:SessionItem?
    @State private var review=false
    @State private var breakdown=false

    var filtered:[SessionItem] {
        sessions.idle.filter { row in
            (!onlyFree || sessions.reason(row)==nil) &&
            (scope==0 || sessions.part == .scratch || row.archived==(scope==2)) &&
            (search.isEmpty || [row.title,row.cwd,row.path,row.id].contains{$0.localizedCaseInsensitiveContains(search)})
        }
    }
    private var scratch:Bool {sessions.part == .scratch}
    private func metric(_ part:SessionPart) -> some View {
        let rows=sessions.inventory.rows.filter{$0.part==part && $0.days>=sessions.days}
        let size=rows.reduce(Int64(0)){$0+$1.bytes}
        return Button {
            sessions.part=part
            search=""
            scope=0
            onlyFree=false
        } label:{
            HStack(spacing:10) {
                Image(systemName:part == .scratch ? "folder":"bubble.left.and.bubble.right")
                Text(part.rawValue).fontWeight(.semibold)
                Text("\(rows.count) 项").font(.callout).foregroundStyle(dim)
                Spacer()
                Text(amount(size)).font(.system(size:17,weight:.semibold,design:.rounded)).monospacedDigit()
            }.padding(.horizontal,14).padding(.vertical,12)
                .background(sessions.part==part ? teal.opacity(0.11):paper,in:RoundedRectangle(cornerRadius:11))
                .overlay(RoundedRectangle(cornerRadius:11).stroke(sessions.part==part ? teal:Color.clear))
        }.buttonStyle(.plain).disabled(sessions.busy || model.cleaning)
    }
    var body:some View {
        let rows=filtered
        VStack(spacing:0) {
            VStack(spacing:12) {
                HStack(spacing:10) {
                    metric(.scratch)
                    metric(.conversation)
                    Button("占用明细"){breakdown=true}
                    Button {sessions.scan()} label:{Image(systemName:"arrow.clockwise")}.help("重新分析")
                }
                HStack(spacing:12) {
                    Picker("闲置",selection:$sessions.days) {
                        Text("全部").tag(0)
                        ForEach([7,14,30,60,90,180],id:\.self){d in Text("≥ \(d) 天").tag(d)}
                    }.frame(width:137)
                    if !scratch {
                        Picker("归档状态",selection:$scope) {
                            Text("全部").tag(0)
                            Text("未归档").tag(1)
                            Text("已归档").tag(2)
                        }.labelsHidden().pickerStyle(.segmented).frame(width:192)
                    }
                    Toggle("仅可解锁",isOn:$onlyFree)
                    Spacer()
                    TextField("搜索会话、路径或 ID",text:$search).textFieldStyle(.roundedBorder).frame(maxWidth:230)
                }
                HStack {
                    Text(scratch ? "只将 work 移入废纸篓，保留对话和 outputs 成品。" : "会话记录将通过 Codex 永久删除。含子会话的记录已锁定。")
                        .foregroundStyle(scratch ? dim:amber)
                    Spacer()
                    Text("\(rows.count) 项 · "+amount(rows.reduce(0){$0+$1.bytes})).foregroundStyle(dim)
                }.font(.callout)
            }.padding(.horizontal,22).padding(.vertical,13).disabled(sessions.busy || model.cleaning)
            Divider()
            if rows.isEmpty {
                VStack(spacing:12) {
                    if sessions.busy {ProgressView().controlSize(.small)}
                    else {Image(systemName:"tray").font(.title2)}
                    Text(sessions.busy || sessions.inventory.rows.isEmpty ? sessions.status:"没有符合条件的项目")
                }.foregroundStyle(dim).frame(maxWidth:.infinity,maxHeight:.infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing:0) {
                        ForEach(rows) { row in
                            line(row).padding(.horizontal,22).padding(.vertical,10)
                                .background(sessions.selected.contains(row.id) ? teal.opacity(0.08):Color.clear)
                            Divider().padding(.leading,55)
                        }
                    }
                }.background(paper).id(sessions.part.rawValue+String(sessions.days))
            }
            Divider()
            HStack(spacing:12) {
                if sessions.busy {ProgressView().controlSize(.small)}
                if !sessions.busy && sessions.inventory.protectionError==nil && !rows.isEmpty {
                    let available=rows.filter{sessions.reason($0)==nil}
                    Text("可解锁 \(available.count) 项 · "+amount(available.reduce(0){$0+$1.bytes})).foregroundStyle(dim)
                } else {Text(sessions.status).foregroundStyle(dim).lineLimit(1)}
                Spacer()
                if !sessions.unlocked.isEmpty { Button("全部上锁"){sessions.reset()} }
                Text("已选 \(sessions.chosen.count) 项 · "+amount(sessions.bytes)).monospacedDigit()
                Button(scratch ? "复核移入废纸篓…":"复核永久删除…"){review=true}
                    .buttonStyle(.borderedProminent).tint(scratch ? teal:Color.red).controlSize(.large)
                    .disabled(sessions.chosen.isEmpty || sessions.busy || model.cleaning)
            }.padding(16).background(paper)
        }
        .onAppear {if !sessions.loaded {sessions.scan()}}
        .sheet(item:$detail) {item in information(item)}
        .sheet(item:$challenge) {item in unlockSheet(item)}
        .sheet(isPresented:$review) {reviewSheet}
        .sheet(isPresented:$breakdown) {storageSheet}
    }

    private func line(_ item:SessionItem) -> some View {
        let reason=sessions.reason(item)
        let unlocked=sessions.unlocked.contains(item.id)
        let checked=sessions.selected.contains(item.id)
        return HStack(spacing:13) {
            Button {
                if reason != nil {detail=item}
                else if !unlocked {challenge=item}
                else if !sessions.selected.insert(item.id).inserted {sessions.selected.remove(item.id)}
            } label:{
                Image(systemName:reason != nil ? "lock.shield.fill":(!unlocked ? "lock.fill":(checked ? "checkmark.square.fill":"square")))
                    .foregroundStyle(reason != nil ? dim:(!unlocked ? amber:teal)).font(.system(size:16))
                    .frame(width:21,height:30).contentShape(Rectangle())
            }.buttonStyle(.plain).help(reason ?? (unlocked ? "勾选或取消":"临时解锁"))
            Button {detail=item} label:{
                HStack(spacing:10) {
                    VStack(alignment:.leading,spacing:5) {
                        Text(item.title).fontWeight(.medium).lineLimit(1)
                        Text(scratch ? item.short:item.detail+" · "+(item.cwd as NSString).lastPathComponent)
                            .foregroundStyle(dim).font(.caption).lineLimit(1).truncationMode(.middle)
                    }.frame(maxWidth:.infinity,alignment:.leading)
                    VStack(alignment:.trailing,spacing:4) {
                        Text("闲置 \(item.days) 天")
                        Text(reason ?? (unlocked ? "已解锁":(scratch ? "\(item.ids.count) 个会话 · 点击锁头":"点击锁头解锁")))
                            .font(.caption).foregroundStyle(reason != nil ? dim:(unlocked ? teal:amber))
                    }.lineLimit(1).frame(width:205,alignment:.trailing)
                    Text(amount(item.bytes)).fontWeight(.semibold).monospacedDigit().frame(width:100,alignment:.trailing)
                    Image(systemName:"chevron.right").foregroundStyle(.tertiary)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
        }.disabled(sessions.busy || model.cleaning)
    }

    private func information(_ item:SessionItem) -> some View {
        VStack(alignment:.leading,spacing:14) {
            Text(item.title).font(.title3.bold()).lineLimit(3).textSelection(.enabled)
            Text(amount(item.bytes)+" · "+item.detail)
            Text("最近活动  "+item.date.formatted(date:.abbreviated,time:.shortened)).foregroundStyle(dim)
            Text(item.path).font(.system(.callout,design:.monospaced)).textSelection(.enabled)
            if !scratch {Text("工作目录  "+item.cwd).textSelection(.enabled)}
            if let reason=sessions.reason(item) {Label(reason,systemImage:"lock.fill").foregroundStyle(amber)}
            if item.children>0 && !scratch {Text("删除父会话可能连带删除子会话。请逐条核对后再处理。")}
            HStack {
                Button("在访达中显示"){NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath:item.path)])}
                Spacer()
                if sessions.unlocked.contains(item.id) {
                    Button("重新上锁"){sessions.unlocked.remove(item.id);sessions.selected.remove(item.id);detail=nil}
                }
                Button("完成"){detail=nil}.keyboardShortcut(.cancelAction)
            }
        }.padding(24).frame(width:530)
    }

    private func unlockSheet(_ item:SessionItem) -> some View {
        VStack(alignment:.leading,spacing:15) {
            Label("临时解锁"+item.part.rawValue+"？",systemImage:"lock.open").font(.title2.bold()).foregroundStyle(amber)
            Text(item.title).fontWeight(.semibold).lineLimit(3)
            Text(item.path).font(.callout).textSelection(.enabled)
            Text(scratch ? "该目录关联 \(item.ids.count) 个会话，可能包含中间数据和手写脚本。复核后会将整个 work 目录移入废纸篓。" : "复核后将通过 Codex 永久删除这条对话及其历史，无法从废纸篓找回。")
                .fixedSize(horizontal:false,vertical:true)
            Text("解锁后还需手动勾选和复核。").foregroundStyle(dim)
            HStack {
                Spacer()
                Button("取消"){challenge=nil}.keyboardShortcut(.cancelAction)
                Button("临时解锁"){sessions.unlocked.insert(item.id);challenge=nil}.buttonStyle(.borderedProminent).tint(amber)
            }
        }.frame(width:470).padding(24)
    }

    private var reviewSheet:some View {
        VStack(alignment:.leading,spacing:15) {
            Text(scratch ? "复核工作文件":"永久删除所选会话？").font(.title2.bold())
            Text(scratch ? "整个 work 目录将移入废纸篓。清空前仍占磁盘空间。" : "此操作不可撤销。共享数据库可能保留已分配空间，实际释放量以磁盘读数为准。").foregroundStyle(amber)
            ScrollView {
                VStack(alignment:.leading,spacing:10) {
                    ForEach(sessions.chosen) { row in
                        Text(row.title+" · "+amount(row.bytes)).fontWeight(.semibold).lineLimit(3)
                        Text(row.path).textSelection(.enabled).font(.callout)
                        Divider()
                    }
                }.frame(maxWidth:.infinity,alignment:.leading)
            }.frame(maxHeight:265)
            HStack {
                Text("\(sessions.chosen.count) 项 · "+amount(sessions.bytes))
                Spacer()
                Button("取消"){review=false}.keyboardShortcut(.cancelAction)
                Button(scratch ? "移入废纸篓":"确认永久删除",role:.destructive){
                    review=false
                    sessions.clean(model)
                }.buttonStyle(.borderedProminent).tint(.red).disabled(model.cleaning || sessions.busy)
            }
        }.frame(width:530).padding(24)
    }

    private var storageSheet:some View {
        let data=sessions.inventory
        return VStack(alignment:.leading,spacing:15) {
            Text("Codex 本地占用").font(.title2.bold())
            Text("含最近活动的会话。共享目录按路径去重。").foregroundStyle(dim)
            LabeledContent("已关联工作文件",value:amount(data.rows.filter{$0.part == .scratch}.reduce(0){$0+$1.bytes}))
            LabeledContent("未归档会话日志",value:amount(data.rows.filter{$0.part == .conversation && !$0.archived}.reduce(0){$0+$1.bytes}))
            LabeledContent("已归档会话日志",value:amount(data.rows.filter{$0.part == .conversation && $0.archived}.reduce(0){$0+$1.bytes}))
            Divider()
            Text("仅统计").font(.headline)
            LabeledContent("关联任务的 outputs 成品",value:amount(data.outputBytes))
            LabeledContent("共享历史数据库",value:amount(data.history))
            LabeledContent("历史修复备份",value:amount(data.backups))
            LabeledContent("生成的图片和附件",value:amount(data.generated))
            LabeledContent("未匹配的日志占用",value:amount(data.unassigned))
            Text("闲置天数按最近活动、归档时间和文件修改时间计算。多个会话共用工作目录时，以最近一次为准。占用是文件分配大小，实际回收量以磁盘读数为准。").font(.callout).foregroundStyle(dim)
            Button("完成"){breakdown=false}.keyboardShortcut(.defaultAction)
        }.padding(24).frame(width:440)
    }
}
