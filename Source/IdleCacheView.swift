import SwiftUI

struct IdleCacheView:View {
    @ObservedObject var model:Model
    @ObservedObject var trees:Worktrees
    @Binding var showingLog:Bool
    var quick=false
    @State private var onlyReady=false
    @State private var query=""
    @State private var detail:IdleRow?
    @State private var confirmAuto=false
    @State private var confirmBatch=false
    private var locked:Bool {trees.busy || model.cleaning || !trees.measuring.isEmpty}
    private var visible:[IdleRow] {
        trees.idleRows.filter { row in
            (!onlyReady || row.ready) && (query.isEmpty || row.path.localizedCaseInsensitiveContains(query) ||
                (row.tree?.branch ?? "").localizedCaseInsensitiveContains(query))
        }
    }
    var body:some View {
        HStack(spacing:0) {
            cacheList
            if let row=detail {
                Divider()
                ScrollView {
                    VStack(alignment:.leading,spacing:12) {
                        HStack {
                            Text(row.label).font(.headline).lineLimit(2)
                            Spacer()
                            Button("收起"){detail=nil}
                        }
                        GitLookupView(path:row.path).id(row.path)
                        Text(row.path).font(.caption.monospaced()).textSelection(.enabled)
                        if let last=row.last {Text("缓存核查活动时间 "+Date(timeIntervalSince1970:Double(last)).formatted(date:.abbreviated,time:.shortened))}
                        if let reason=row.reason {Text(reason).foregroundStyle(amber)}
                        else {
                            folderList(row)
                            Text("缓存清理后，需重装依赖或重新运行测试。").foregroundStyle(dim)
                        }
                        Button("在访达中显示"){NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath:row.path)])}
                    }.padding(14).frame(maxWidth:.infinity,alignment:.leading)
                }.frame(width:325).background(paper)
            }
        }.onChange(of:trees.idleScanning){_,running in if running {detail=nil}}
    }
    private var cacheList:some View {
        VStack(spacing:0) {
            HStack(spacing:14) {
                Toggle("每天自动清缓存",isOn:Binding(get:{trees.idleEnabled},set:{value in
                    if value {confirmAuto=true} else {trees.setIdleAutomatic(false,model:model)}
                })).toggleStyle(.switch).tint(teal).disabled(locked)
                Picker("闲置",selection:Binding(get:{trees.idleDays},set:{trees.setIdleDays($0,model:model)})) {
                    ForEach(IdlePolicy.thresholds,id:\.self) {d in Text("≥ \(d) 天").tag(d)}
                }.frame(width:148).disabled(locked || trees.idleEnabled)
                    .help("调整闲置时间前请先关闭自动清缓存")
                Spacer()
                Button("清理记录"){showingLog=true}
                if trees.idleScanning {Button("停止检查"){trees.stopScan()}}
                else {Button(quick ? "完整检查":"重新检查"){trees.scanIdle(model)}.disabled(locked)}
            }.padding(.horizontal,22).padding(.vertical,12)
            HStack(spacing:12) {
                Label("保留工作树、源码和分支，复用时需重新安装依赖",systemImage:"checkmark.shield")
                    .font(.callout).foregroundStyle(dim).lineLimit(1)
                Spacer()
                Toggle("仅可清缓存",isOn:$onlyReady)
                TextField("搜索工作树或分支",text:$query).textFieldStyle(.roundedBorder).frame(width:195)
            }.padding(.horizontal,22).padding(.bottom,12)
            Divider()
            HStack {
                Text("可清缓存 "+amount(trees.idleCandidates.reduce(0){$0+$1.bytes})).fontWeight(.semibold).foregroundStyle(teal)
                Spacer()
                if trees.idleEnabled {
                    Text("下次检查 "+trees.idleDue.formatted(date:.abbreviated,time:.shortened)).foregroundStyle(dim)
                } else {Text("按 Git 操作、文件写入和 Codex 活动核查").foregroundStyle(dim)}
            }.font(.callout).padding(.horizontal,22).padding(.vertical,9)
            Divider()
            if visible.isEmpty {
                VStack(spacing:12) {
                    if trees.busy {ProgressView().controlSize(.small)}
                    else {Image(systemName:"shippingbox").font(.title2)}
                    Text(trees.busy || !trees.idleInspected ? trees.idleStatus:onlyReady ? "暂无可清缓存，取消候选筛选可查看保留原因":"没有符合条件的依赖缓存")
                }.foregroundStyle(dim).frame(maxWidth:.infinity,maxHeight:.infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing:0) {
                        ForEach(visible) {row in
                            HStack(spacing:12) {
                                if row.ready {
                                    Toggle("",isOn:Binding(get:{trees.idleSelected.contains(row.id)},set:{on in
                                        if on {trees.idleSelected.insert(row.id)} else {trees.idleSelected.remove(row.id)}
                                    })).labelsHidden().toggleStyle(.checkbox).disabled(locked)
                                } else { Color.clear.frame(width:16,height:16) }
                                Button {detail=row} label:{
                                    HStack {
                                        VStack(alignment:.leading,spacing:4) {
                                            Text(row.label).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                                            Text(row.tree?.branch ?? row.short).font(.caption).foregroundStyle(dim).lineLimit(1).truncationMode(.middle)
                                        }.frame(maxWidth:.infinity,alignment:.leading)
                                        Text(row.age).foregroundStyle(dim).frame(width:detail==nil ? 105:78,alignment:.trailing)
                                        Text(row.reason ?? "\(row.folders.count) 个缓存目录").foregroundStyle(row.ready ? teal:dim)
                                            .font(.callout).lineLimit(2).frame(width:detail==nil ? 206:128,alignment:.trailing)
                                        Text(row.ready ? amount(row.bytes):"—").monospacedDigit().fontWeight(.medium).frame(width:detail==nil ? 106:76,alignment:.trailing)
                                        Image(systemName:"chevron.right").foregroundStyle(.tertiary)
                                    }.contentShape(Rectangle())
                                }.buttonStyle(.plain)
                            }.padding(.horizontal,22).padding(.vertical,11)
                            Divider().padding(.leading,52)
                        }
                    }
                }.background(paper)
            }
            Divider()
            HStack(spacing:10) {
                if trees.busy {ProgressView().controlSize(.small)}
                Text(trees.idleStatus).lineLimit(1).truncationMode(.middle).foregroundStyle(dim)
                Spacer()
                Button("全选可清缓存"){trees.idleSelected=Set(visible.filter{$0.ready}.map(\.id))}
                    .buttonStyle(.plain).foregroundStyle(teal).disabled(locked || !visible.contains{$0.ready})
                Button("复核缓存 · "+amount(trees.idleChosen.reduce(0){$0+$1.bytes})){confirmBatch=true}
                    .buttonStyle(.borderedProminent).tint(teal).controlSize(.large)
                    .disabled(locked || trees.idleChosen.isEmpty)
            }.padding(16).background(paper)
        }
        .onAppear {
            if quick {onlyReady=true}
            if (!trees.idleInspected || (trees.quickIdle && !quick)) && !locked {trees.scanIdle(model,quick:quick)}
        }
        .sheet(isPresented:$confirmAuto){confirmation(auto:true)}
        .sheet(isPresented:$confirmBatch){confirmation(auto:false)}
    }
    private func folderList(_ row:IdleRow) -> some View {
        VStack(alignment:.leading,spacing:8) {
            ForEach(row.folders,id:\.relative) {folder in
                HStack {
                    Text(folder.relative).font(.callout.monospaced()).textSelection(.enabled)
                    Spacer()
                    Text(amount(folder.bytes)).monospacedDigit()
                }
            }
        }
    }
    private func confirmation(auto:Bool) -> some View {
        VStack(alignment:.leading,spacing:15) {
            Text(auto ? "每天自动清理闲置依赖？":"清理所选工作树里的缓存？").font(.title2.bold())
            if auto {
                Text("立即检查一次，此后 \(appTitle) 在后台运行时每隔 24 小时检查所有本地 Git 工作树，包含新建工作树和已挂载的本地外接磁盘。")
            } else {
                ScrollView {
                    VStack(alignment:.leading,spacing:10) {
                        ForEach(trees.idleChosen) {row in
                            Text(row.short).fontWeight(.semibold).textSelection(.enabled)
                            folderList(row)
                            Divider()
                        }
                    }
                }.frame(maxHeight:225)
            }
            Text("只处理闲置至少 \(trees.idleDays) 天、无改动且空闲的工作树。核对 Git 忽略规则、依赖清单和文件占用后，直接清除可重建的 node_modules、Jest 缓存、Python 字节码及 Eden 工具副本。")
            Text("工作树和本地分支保留。缓存不经过废纸篓，下次构建可能需要联网安装依赖。").foregroundStyle(amber)
            HStack {
                Spacer()
                Button("取消"){confirmAuto=false;confirmBatch=false}.keyboardShortcut(.cancelAction)
                Button(auto ? "开启并执行":"确认清缓存") {
                    confirmAuto=false
                    confirmBatch=false
                    if auto {trees.setIdleAutomatic(true,model:model)} else {trees.cleanIdleSelected(model)}
                }.buttonStyle(.borderedProminent).tint(teal).disabled(locked)
            }
        }.padding(24).frame(width:520)
    }
}
