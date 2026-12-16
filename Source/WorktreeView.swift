import SwiftUI

struct WorktreeView:View {
    @ObservedObject var model:Model
    @ObservedObject var trees:Worktrees
    @State private var idle=CommandLine.arguments.contains("--idle-caches")
    var quick:QuickArea?=nil
    @State private var setup=false
    @State private var confirmAuto=false
    @State private var confirmBatch=false
    @State private var log=false
    @State private var query=""
    @State private var detail:TreeRow?
    @State private var byPrivate=false
    @State private var onlyReady=false
    @State private var approved=Set<String>()
    private var visible:[TreeRow] {
        trees.rows.filter { row in
            (!onlyReady || row.ready) && (query.isEmpty || row.path.localizedCaseInsensitiveContains(query) ||
                (row.checkout?.source ?? "").localizedCaseInsensitiveContains(query) ||
                (row.checkout?.repository ?? "").localizedCaseInsensitiveContains(query))
        }.sorted { a,b in
            let left=byPrivate ? trees.sizes[a.path]?.exclusive:trees.sizes[a.path]?.bytes
            let right=byPrivate ? trees.sizes[b.path]?.exclusive:trees.sizes[b.path]?.bytes
            return left==right ? a.path<b.path : (left ?? -1) > (right ?? -1)
        }
    }

    var body:some View {
        VStack(spacing:0) {
            if quick==nil {
            HStack {
                Picker("工作树操作",selection:$idle) {
                    Text("移除工作树").tag(false)
                    Text("闲置依赖").tag(true)
                }.pickerStyle(.segmented).labelsHidden().frame(width:264)
                    .disabled(trees.busy || model.cleaning || !trees.measuring.isEmpty)
                Spacer()
                Text(idle ? "仅清理可重建缓存":"手动逐项复核，自动移除仅限已合入且无改动的工作树").font(.callout).foregroundStyle(dim)
            }.padding(.horizontal,22).padding(.top,12)
            }
            if quick == .dependencies || (quick==nil && idle) {
                IdleCacheView(model:model,trees:trees,showingLog:$log,quick:quick != nil)
            } else {
                HStack(spacing:0) {
                    mergedView.onAppear {
                        if (!trees.inspected || (trees.quickMerged && quick==nil)) && !trees.busy {
                            trees.scan(model,quick:quick != nil)
                        }
                    }
                    if let row=detail {
                        Divider()
                        treeDetails(row).frame(width:325).background(paper)
                    }
                }.onChange(of:trees.scanning){_,active in if active {detail=nil}}
            }
        }
        .sheet(isPresented:$log) {historyView}
    }

    private var mergedView:some View {
        VStack(spacing:0) {
            HStack(spacing:14) {
                Toggle("每天自动移除",isOn:Binding(get:{trees.enabled},set:{value in
                    if value {confirmAuto=true} else {trees.setAutomatic(false,model:model)}
                })).toggleStyle(.switch).tint(teal)
                    .disabled(trees.busy || model.cleaning || !trees.measuring.isEmpty)
                Text(trees.enabled ? "下次检查 "+trees.nextRun.formatted(date:.abbreviated,time:.shortened) : "自动模式仅处理已合入、无改动且空闲的工作树")
                    .font(.callout).foregroundStyle(dim)
                Spacer()
                Button("核查设置"){setup=true}.disabled(trees.busy || model.cleaning || !trees.measuring.isEmpty)
                Button("清理记录"){log=true}
                if trees.scanning {
                    Button("停止检查"){trees.stopScan()}
                } else {
                    Button(quick==nil ? "重新检查":"完整检查"){trees.scan(model)}.disabled(trees.busy || model.cleaning || !trees.measuring.isEmpty)
                }
            }.padding(.horizontal,22).padding(.vertical,14)
            Divider()
            HStack(spacing:12) {
                Label(trees.scanning ? "正在搜索全部本地磁盘":trees.coverage,systemImage:"externaldrive")
                    .font(.callout).foregroundStyle(dim).lineLimit(1)
                Spacer()
                Picker("排序",selection:$byPrivate) {
                    Text("目录占用 ↓").tag(false)
                    Text("独占空间 ↓").tag(true)
                }.labelsHidden().frame(width:130)
                Toggle("仅符合自动条件",isOn:$onlyReady)
                TextField("搜索仓库、分支或路径",text:$query).textFieldStyle(.roundedBorder).frame(width:detail==nil ? 208:125)
            }.padding(.horizontal,22).padding(.vertical,10)
            Divider()
            if !visible.isEmpty {
                HStack(spacing:10) {
                    Text("目录占用 "+trees.selectedSize(visible)).fontWeight(.medium)
                    Text("独占空间 "+trees.selectedSize(visible,exclusive:true)).foregroundStyle(teal)
                    Spacer()
                    if !trees.measuring.isEmpty {
                        ProgressView().controlSize(.small)
                        Text("还有 \(trees.measuring.count) 项在测量").foregroundStyle(dim)
                    } else {
                        Text("独占空间是单独移除时的释放参考").foregroundStyle(dim)
                        Button("重新测量"){for row in visible {trees.measure(row.path)}}
                            .disabled(trees.busy || model.cleaning)
                    }
                }.font(.callout).padding(.horizontal,22).padding(.vertical,9)
                Divider()
            }
            if visible.isEmpty {
                VStack(spacing:12) {
                    if trees.busy {ProgressView().controlSize(.small)}
                    else {Image(systemName:"arrow.triangle.branch").font(.title).foregroundStyle(teal)}
                    Text(trees.busy || !trees.inspected ? trees.status:onlyReady ? "暂无符合自动条件的项目，取消筛选可手动选择":"没有符合条件的工作树")
                }.frame(maxWidth:.infinity,maxHeight:.infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing:0) {
                        ForEach(visible) { row in
                            item(row).padding(.vertical,12).padding(.horizontal,22)
                            Divider().padding(.leading,57)
                        }
                    }
                }.background(paper)
            }
            Divider()
            HStack(spacing:12) {
                if trees.busy {ProgressView().controlSize(.small)}
                Text(trees.status).lineLimit(1).truncationMode(.middle).foregroundStyle(dim)
                Spacer()
                Button("全选符合自动条件项"){trees.selected=Set(visible.filter{$0.ready}.map(\.path))}
                    .buttonStyle(.plain).foregroundStyle(teal).disabled(trees.busy || !visible.contains{$0.ready})
                Button("复核清理 · \(trees.selected.count)"){approved=[];confirmBatch=true}
                    .controlSize(.large).buttonStyle(.borderedProminent).tint(teal)
                    .disabled(trees.busy || trees.selected.isEmpty || model.cleaning || trees.chosen.contains{trees.measuring.contains($0.path)})
            }.padding(18).background(paper)
        }
        .sheet(isPresented:$setup) { TreeSetup(trees:trees,model:model) }
        .sheet(isPresented:$confirmAuto) { confirmation(auto:true) }
        .sheet(isPresented:$confirmBatch) { confirmation(auto:false) }
    }

    private var historyView:some View {
            VStack(alignment:.leading,spacing:14) {
                Text("工作树清理记录").font(.title2.bold())
                if trees.history.isEmpty {Text("暂无清理记录").foregroundStyle(dim)}
                ScrollView {
                    VStack(alignment:.leading,spacing:14) {
                        ForEach(trees.history) { entry in
                            Text(entry.date.formatted()+" · "+(entry.automatic ? "自动":"手动")).fontWeight(.semibold)
                            if let bytes=entry.cacheBytes {
                                Text("闲置依赖 · 清理 \(entry.removed) / \(entry.checked) 个工作树的缓存 · "+amount(bytes))
                            } else {
                                Text("工作树 · 移除 \(entry.removed) / \(entry.checked) 个")
                            }
                            Text("可用空间净变化 "+(entry.delta.map{amount($0,signed:true)} ?? "未知"))
                            ForEach(entry.messages.indices,id:\.self){i in Text(entry.messages[i]).font(.callout).foregroundStyle(dim).textSelection(.enabled)}
                            Divider()
                        }
                    }.frame(maxWidth:.infinity,alignment:.leading)
                }
                Button("完成"){log=false}.keyboardShortcut(.cancelAction)
            }.padding(24).frame(width:595,height:415)
    }

    private func item(_ row:TreeRow) -> some View {
        HStack(spacing:14) {
            if row.manualAllowed {
                Toggle("",isOn:Binding(get:{trees.selected.contains(row.path)},set:{value in
                    if value {trees.selected.insert(row.path)} else {trees.selected.remove(row.path)}
                })).toggleStyle(.checkbox).labelsHidden().accessibilityLabel("选择工作树 "+row.label).disabled(trees.busy || model.cleaning)
            } else {Color.clear.frame(width:16,height:16)}
            Button {detail=row} label:{
                HStack(spacing:10) {
                    VStack(alignment:.leading,spacing:5) {
                        Text(row.label).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                        Text(row.branchName).font(.callout).foregroundStyle(teal).lineLimit(1).truncationMode(.middle)
                        Text(row.activity.latest.map{"活动 "+$0.formatted(date:.numeric,time:.shortened)} ?? "活动时间未核实").font(.caption).foregroundStyle(dim)
                    }.frame(maxWidth:.infinity,alignment:.leading)
                    VStack(alignment:.trailing,spacing:5) {
                        Text(row.ready ? "符合自动条件":row.manualAllowed ? "手动确认风险":"暂不可处理").foregroundStyle(row.ready ? teal:amber).lineLimit(2)
                        Text(row.reviewLabel+" · "+row.mergeState)
                            .font(.caption).foregroundStyle(dim)
                    }.frame(width:detail==nil ? 183:130,alignment:.trailing)
                    VStack(alignment:.trailing,spacing:5) {
                        Text(trees.sizeLabel(row.path)).fontWeight(.semibold)
                        Text("独占 "+(trees.sizes[row.path]?.exclusiveLabel ?? "—")).font(.caption).foregroundStyle(teal)
                    }.monospacedDigit().frame(width:124,alignment:.trailing)
                    Image(systemName:"chevron.right").foregroundStyle(.tertiary)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).help(row.path)
            Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath:row.path)]) } label:{
                Image(systemName:"folder")
            }.buttonStyle(.plain).help("在访达中显示")
        }
    }

    private func treeDetails(_ row:TreeRow) -> some View {
        let impact=row.impact
        return VStack(alignment:.leading,spacing:14) {
            Text(row.label).font(.title3.bold()).textSelection(.enabled)
            ScrollView {
                VStack(alignment:.leading,spacing:12) {
                    Text(row.path).font(.callout.monospaced()).textSelection(.enabled)
                    GitFacts(row:row)
                    Divider()
                    if let size=trees.sizes[row.path] {
                        LabeledContent("目录占用",value:size.allocatedLabel)
                        LabeledContent("独占空间",value:size.exclusiveLabel)
                        if let folder=size.largest,let bytes=size.largestBytes {
                            LabeledContent("最大一级子目录",value:folder+"   "+amount(bytes))
                        }
                        Text("测量于 "+size.measured.formatted(date:.abbreviated,time:.standard)).font(.caption).foregroundStyle(dim)
                        Text("目录占用包含共享块。独占空间剔除目录外硬链接和 APFS 共享块，最终以实际磁盘净变化为准。")
                            .font(.callout).foregroundStyle(dim)
                    }
                    if trees.unreadable.contains(row.path) {Text("本次测量未完成，已有数字来自上次测量。").foregroundStyle(amber)}
                    Divider()
                    Label(row.reason ?? "符合清理条件",systemImage:row.ready ? "checkmark.circle":"info.circle")
                        .fontWeight(.medium).foregroundStyle(row.ready ? teal:amber)
                    Text(row.lossSummary)
                    if impact.complete {
                        Text("已跟踪改动 \(impact.tracked) 项，未跟踪文件 \(impact.untracked) 项")
                        if !impact.examples.isEmpty {
                            Text("本地改动示例").fontWeight(.medium)
                            Text(impact.examples.joined(separator:"\n")).font(.caption.monospaced()).textSelection(.enabled)
                        }
                        if !impact.ignored.isEmpty {
                            Text("忽略项示例").fontWeight(.medium)
                            Text(impact.ignored.joined(separator:"\n")).font(.caption.monospaced()).textSelection(.enabled)
                        }
                    }
                    Text(row.removalEffect+"。远程分支保留。")
                    Text("操作不经过废纸篓。").foregroundStyle(amber)
                }.frame(maxWidth:.infinity,alignment:.leading)
            }
            HStack {
                Button("访达"){NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath:row.path)])}
                Button(trees.measuring.contains(row.path) ? "测量中…":"重新测量"){trees.measure(row.path)}
                    .disabled(trees.busy || model.cleaning || trees.measuring.contains(row.path))
                Spacer()
                Button("收起"){detail=nil}.keyboardShortcut(.cancelAction)
            }
        }.padding(14).frame(maxHeight:.infinity)
    }

    private func reviewRow(_ row:TreeRow) -> some View {
        VStack(alignment:.leading,spacing:8) {
            HStack {
                Text(row.label).fontWeight(.semibold).textSelection(.enabled)
                Spacer()
                Text(trees.sizeLabel(row.path)).monospacedDigit()
            }
            Text(row.path).font(.callout).textSelection(.enabled)
            Text(row.branchName+" · "+row.reviewLabel+" · "+row.mergeState).foregroundStyle(dim)
            Text(row.lossSummary).font(.callout)
            Text(row.removalEffect).font(.callout)
            if !row.ready {
                Text(row.reason ?? "合入情况不确定").foregroundStyle(amber)
                if !row.impact.examples.isEmpty {
                    Text(row.impact.examples.joined(separator:"、")).font(.caption).textSelection(.enabled)
                }
                Toggle("已了解上述风险，仍移除此工作树",isOn:Binding(get:{
                    approved.contains(row.path)
                },set:{value in
                    if value {approved.insert(row.path)} else {approved.remove(row.path)}
                })).toggleStyle(.checkbox).foregroundStyle(approved.contains(row.path) ? teal:amber)
                    .accessibilityLabel("确认风险 "+row.label)
            }
        }.frame(maxWidth:.infinity,alignment:.leading).padding(10)
            .background(!row.ready && !approved.contains(row.path) ? amber.opacity(0.08):Color.clear,
                        in:RoundedRectangle(cornerRadius:9))
            .id(row.path)
    }

    private func confirmation(auto:Bool) -> some View {
        let batch=trees.chosen
        let risks=batch.filter{!$0.ready}
        let pending=risks.filter{!approved.contains($0.path)}
        let complete=pending.isEmpty
        return ScrollViewReader { proxy in
            VStack(alignment:.leading,spacing:13) {
                Text(auto ? "开启工作树自动清理？":"移除 \(batch.count) 个工作树？").font(.title2.bold())
                if auto {
                    Text("开启后立即检查一次。此后 \(appTitle) 在后台运行时，每隔 24 小时自动发现本地可写磁盘上的工作树，包括新仓库与已挂载的外接磁盘。")
                } else {
                    Text("目录占用 "+trees.selectedSize(batch)+"，独占空间 "+trees.selectedSize(batch,exclusive:true))
                    ScrollView {
                        VStack(spacing:8) {
                            ForEach(batch) {row in reviewRow(row)}
                        }.padding(.trailing,10)
                    }.scrollIndicators(.visible).frame(maxHeight:305)
                    Divider()
                    if !risks.isEmpty {
                        HStack {
                            Toggle("确认全部风险",isOn:Binding(get:{complete},set:{value in
                                approved=value ? Set(risks.map(\.path)):[]
                            })).toggleStyle(.checkbox)
                            Spacer()
                            Text("已确认风险 \(risks.count-pending.count)/\(risks.count)")
                                .monospacedDigit().fontWeight(.medium).foregroundStyle(complete ? teal:amber)
                        }
                        ProgressView(value:Double(risks.count-pending.count),total:Double(risks.count))
                            .tint(complete ? teal:amber)
                    }
                }
                Text(auto ? "仅自动处理已核实合入且无改动的空闲工作树，随后尝试安全删除本地分支。操作不经过废纸篓。" : "Git 会直接移除整个目录，不经过废纸篓。未提交、未跟踪和被忽略的文件会丢失，保留分支也无法恢复这些内容。")
                    .foregroundStyle(amber).fixedSize(horizontal:false,vertical:true)
                HStack {
                    if !auto && !complete {
                        Text("还有 \(pending.count) 项需要确认").foregroundStyle(dim).font(.callout)
                    }
                    Spacer()
                    Button("取消"){approved=[];confirmAuto=false;confirmBatch=false}.keyboardShortcut(.cancelAction)
                    if !auto,let next=pending.first {
                        Button("查看未确认项") {
                            withAnimation {proxy.scrollTo(next.path,anchor:.top)}
                        }.buttonStyle(.borderedProminent).tint(teal)
                    } else {
                        Button(auto ? "开启并执行":"确认移除",role:.destructive) {
                            confirmAuto=false
                            confirmBatch=false
                            if auto {trees.setAutomatic(true,model:model)}
                            else {detail=nil;trees.cleanSelected(model,approved:approved);approved=[]}
                        }.buttonStyle(.borderedProminent).tint(.red)
                            .disabled(!auto && (batch.isEmpty || !complete || trees.busy || model.cleaning))
                    }
                }
            }.padding(22).frame(width:550)
        }
    }
}

private struct TreeSetup:View {
    @ObservedObject var trees:Worktrees
    @ObservedObject var model:Model
    @Environment(\.dismiss) var dismiss
    @State private var host=""
    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            Text("工作树核查设置").font(.title2.bold())
            Text("自动发现所有本地可写磁盘上的 Git 工作树。扫描包括隐藏目录、裸仓库和任意深度的链接工作树。").fixedSize(horizontal:false,vertical:true)
            Divider()
            Text("Codebase 主机名（可选）").fontWeight(.medium)
            TextField("例如 git.example.com",text:$host)
            Text("匹配的仓库使用 Codebase CLI 核查 MR。GitHub 仓库通过 gh 核查 PR，其他仓库只依据本机 Git 合并记录。修改主机后需重新开启自动清理。").foregroundStyle(dim).fixedSize(horizontal:false,vertical:true)
            HStack {
                Spacer()
                Button("取消"){dismiss()}.keyboardShortcut(.cancelAction)
                Button("保存并检查"){
                    trees.configure(host:host.lowercased())
                    dismiss()
                    trees.scan(model)
                }.disabled((!host.isEmpty && !matches(host,#"^[A-Za-z0-9.-]+$"#)) || model.cleaning || trees.busy).keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width:540)
        .onAppear{host=trees.host}
    }
}
