import SwiftUI

struct SessionView:View {
    @ObservedObject var sessions:Sessions
    @ObservedObject var model:Model
    var quick=false
    @State private var search=""
    @State private var scope=0
    @State private var onlyFree=false
    @State private var sharedOnly=false
    @State private var priorDays=30
    private var sharedCount:Int {
        sessions.inventory.rows.filter{$0.part == .scratch && sessions.inventory.graph.sharedIDs($0).count>1}.count
    }
    private func sharedFilter(_ enabled:Bool) {
        sharedOnly=enabled
        if enabled {
            priorDays=sessions.days
            sessions.days=0
            search=""
            onlyFree=false
        } else {sessions.days=priorDays}
    }
    @State private var focusedID:String?
    @State private var fileTarget:SessionItem?
    @State private var fileReport:Report?
    @State private var challenge:SessionItem?
    @State private var review=false
    @State private var breakdown=false

    var filtered:[SessionItem] {
        sessions.idle.filter { row in
            (!onlyFree || sessions.reason(row)==nil) &&
            (!sharedOnly || sessions.inventory.graph.sharedIDs(row).count>1) &&
            (scope==0 || sessions.part == .scratch || row.archived==(scope==2)) &&
            sessions.inventory.graph.matches(row,search)
        }
    }
    private var scratch:Bool {sessions.part == .scratch}
    private func metric(_ part:SessionPart) -> some View {
        let rows=sessions.inventory.rows.filter{$0.part==part && $0.days>=sessions.days}
        let size=rows.reduce(Int64(0)){$0+$1.bytes}
        return Button {
            if sharedOnly {sharedFilter(false)}
            if sessions.part != part {sessions.part=part}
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
                    if !quick {metric(.conversation)}
                    else {Text("仅处理 work，保留会话与 outputs").foregroundStyle(teal).font(.callout)}
                    Button("占用明细"){breakdown=true}
                    Button {sessions.scan()} label:{Image(systemName:"arrow.clockwise")}.help("重新分析")
                }
                HStack(spacing:12) {
                    Picker("闲置",selection:$sessions.days) {
                        Text("全部").tag(0)
                        ForEach([7,14,30,60,90,180],id:\.self){d in Text("≥ \(d) 天").tag(d)}
                    }.frame(width:137).disabled(sharedOnly)
                    if scratch && sharedCount>0 {
                        Toggle("多会话共用（\(sharedCount)）",isOn:Binding(get:{sharedOnly},set:sharedFilter))
                            .help("查看全部闲置时长的共享任务目录。切换筛选会重新上锁。")
                    }
                    if !scratch {
                        Picker("归档状态",selection:$scope) {
                            Text("全部").tag(0)
                            Text("未归档").tag(1)
                            Text("已归档").tag(2)
                        }.labelsHidden().pickerStyle(.segmented).frame(width:192)
                    }
                    Toggle("仅可解锁",isOn:$onlyFree)
                    Spacer()
                    TextField("搜索标题、关联会话、路径或 ID",text:$search).textFieldStyle(.roundedBorder).frame(maxWidth:230)
                }
                HStack {
                    Text(scratch ? "点右侧「按文件选择」可单独处理文件。左侧锁头用于整个 work 目录。" : "会话记录将通过 Codex 永久删除。含子会话的记录已锁定。")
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
                let focus=rows.first(where:{$0.id==focusedID}) ?? rows[0]
                GeometryReader { box in
                    HStack(spacing:0) {
                        ScrollView {
                            LazyVStack(spacing:0) {
                                ForEach(rows) { row in
                                    line(row).padding(.horizontal,15).padding(.vertical,11)
                                        .background(focus.id==row.id ? teal.opacity(0.1):Color.clear)
                                        .overlay(alignment:.leading){if focus.id==row.id {Rectangle().fill(teal).frame(width:3)}}
                                    Divider().padding(.leading,48)
                                }
                            }
                        }.background(paper).id(sessions.part.rawValue+String(sessions.days)+search)
                        Divider()
                        SessionInspector(root:focus,sessions:sessions,onFiles:{fileTarget=$0},onUnlock:{challenge=$0})
                            .id(focus.id).frame(width:min(525,max(357,box.size.width*0.42)))
                            .disabled(sessions.busy || model.cleaning)
                    }
                }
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
                Button(scratch ? "复核整目录清理…":"复核永久删除…"){review=true}
                    .buttonStyle(.borderedProminent).tint(scratch ? teal:Color.red).controlSize(.large)
                    .disabled(sessions.chosen.isEmpty || sessions.busy || model.cleaning)
            }.padding(16).background(paper)
        }
        .onAppear {
            if quick {onlyFree=true}
            if !sessions.loaded {sessions.scan()}
        }
        .onChange(of:sessions.loaded) { _,ready in
            if !quick && ready && scratch && sharedCount>0 && CommandLine.arguments.contains("--shared-sessions") {
                sharedFilter(true)
            }
        }
        .onChange(of:sharedCount) {_,count in
            if count==0 && sharedOnly {sharedFilter(false)}
        }
        .onChange(of:sessions.part) {_,_ in focusedID=nil}
        .onChange(of:sessions.days) {_,_ in focusedID=nil}
        .sheet(item:$fileTarget,onDismiss:{
            if let report=fileReport {
                fileReport=nil
                sessions.scan()
                model.tick()
                model.report=report
            }
        }) {item in
            SessionFileView(item:item,sessions:sessions,model:model,result:$fileReport)
        }
        .sheet(item:$challenge) {item in unlockSheet(item)}
        .sheet(isPresented:$review) {reviewSheet}
        .sheet(isPresented:$breakdown) {storageSheet}
    }

    private func line(_ item:SessionItem) -> some View {
        let reason=sessions.reason(item)
        let unlocked=sessions.unlocked.contains(item.id)
        let checked=sessions.selected.contains(item.id)
        let graph=sessions.inventory.graph
        return HStack(spacing:10) {
            Button {
                focusedID=item.id
                guard reason==nil else {return}
                if !unlocked {challenge=item}
                else if !sessions.selected.insert(item.id).inserted {sessions.selected.remove(item.id)}
            } label:{
                Image(systemName:reason != nil ? "lock.shield.fill":(!unlocked ? "lock.fill":(checked ? "checkmark.square.fill":"square")))
                    .foregroundStyle(reason != nil ? dim:(!unlocked ? amber:teal)).font(.system(size:16))
                    .frame(width:21,height:32).contentShape(Rectangle())
            }.buttonStyle(.plain).help(reason ?? (unlocked ? "勾选或取消":"临时解锁"))
            Button {focusedID=item.id} label:{
                VStack(alignment:.leading,spacing:6) {
                    HStack(alignment:.top) {
                        Text(graph.title(for:item)).fontWeight(.semibold).lineLimit(2).multilineTextAlignment(.leading)
                            .frame(maxWidth:.infinity,alignment:.leading)
                        Text(amount(item.bytes)).monospacedDigit().fontWeight(.semibold).fixedSize()
                    }
                    HStack {
                        Text(graph.relationLabel(item)).foregroundStyle(teal).lineLimit(1)
                        Spacer()
                        Text("闲置 \(item.days) 天").foregroundStyle(dim)
                    }.font(.caption)
                    HStack {
                        Text(reason ?? (scratch ? "移入废纸篓 · 保留对话":"永久删除会话")).foregroundStyle(reason == nil ? amber:dim)
                            .lineLimit(1)
                        Spacer()
                        Text(scratch ? item.title:item.detail).lineLimit(1).truncationMode(.middle)
                            .foregroundStyle(dim).frame(maxWidth:162,alignment:.trailing)
                    }.font(.caption)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).help(graph.title(for:item))
        }.disabled(sessions.busy || model.cleaning)
    }

    private func unlockSheet(_ item:SessionItem) -> some View {
        VStack(alignment:.leading,spacing:15) {
            Label("临时解锁"+item.part.rawValue+"？",systemImage:"lock.open").font(.title2.bold()).foregroundStyle(amber)
            ScrollView {
                SessionReviewItem(item:item,graph:sessions.inventory.graph)
            }.frame(maxHeight:300)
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
                        SessionReviewItem(item:row,graph:sessions.inventory.graph)
                        Button("从本次清理中移除"){sessions.selected.remove(row.id)}.buttonStyle(.link)
                        Divider()
                    }
                }.frame(maxWidth:.infinity,alignment:.leading)
            }.frame(maxHeight:330)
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
