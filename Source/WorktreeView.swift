import SwiftUI

struct WorktreeView:View {
    @ObservedObject var model:Model
    @ObservedObject var trees:Worktrees
    @State private var setup=false
    @State private var confirmAuto=false
    @State private var confirmBatch=false
    @State private var log=false
    @State private var query=""
    @State private var onlyReady=false
    private var visible:[TreeRow] {
        trees.rows.filter { row in
            (!onlyReady || row.ready) && (query.isEmpty || row.path.localizedCaseInsensitiveContains(query) ||
                (row.checkout?.source ?? "").localizedCaseInsensitiveContains(query) ||
                (row.checkout?.repository ?? "").localizedCaseInsensitiveContains(query))
        }
    }

    var body:some View {
        VStack(spacing:0) {
            HStack(spacing:14) {
                Toggle("每天自动清理",isOn:Binding(get:{trees.enabled},set:{value in
                    if value {confirmAuto=true} else {trees.setAutomatic(false,model:model)}
                })).toggleStyle(.switch).tint(teal)
                    .disabled(trees.busy || model.cleaning)
                Text(trees.enabled ? "下次检查 "+trees.nextRun.formatted(date:.abbreviated,time:.shortened) : "仅处理已合入、无改动且空闲的工作树")
                    .font(.callout).foregroundStyle(dim)
                Spacer()
                Button("核查设置"){setup=true}.disabled(trees.busy || model.cleaning)
                Button("清理记录"){log=true}
                if trees.scanning {
                    Button("停止检查"){trees.stopScan()}
                } else {
                    Button("重新检查"){trees.scan(model)}.disabled(trees.busy || model.cleaning)
                }
            }.padding(.horizontal,22).padding(.vertical,14)
            Divider()
            HStack(spacing:12) {
                Label(trees.scanning ? "正在搜索全部本地磁盘":trees.coverage,systemImage:"externaldrive")
                    .font(.callout).foregroundStyle(dim).lineLimit(1)
                Spacer()
                Toggle("仅可清理",isOn:$onlyReady)
                TextField("搜索仓库、分支或路径",text:$query).textFieldStyle(.roundedBorder).frame(width:208)
            }.padding(.horizontal,22).padding(.vertical,10)
            Divider()
            if visible.isEmpty {
                VStack(spacing:12) {
                    if trees.busy {ProgressView().controlSize(.small)}
                    else {Image(systemName:"arrow.triangle.branch").font(.title).foregroundStyle(teal)}
                    Text(trees.busy || !trees.inspected ? trees.status:"没有符合条件的工作树")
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
                Button("全选可清理项"){trees.selected=Set(visible.filter{$0.ready}.map(\.path))}
                    .buttonStyle(.plain).foregroundStyle(teal).disabled(trees.busy || !visible.contains{$0.ready})
                Button("复核清理 · \(trees.selected.count)"){confirmBatch=true}
                    .controlSize(.large).buttonStyle(.borderedProminent).tint(teal)
                    .disabled(trees.busy || trees.selected.isEmpty || model.cleaning)
            }.padding(18).background(paper)
        }
        .onAppear {if !trees.inspected && !trees.busy {trees.scan(model)}}
        .sheet(isPresented:$setup) { TreeSetup(trees:trees,model:model) }
        .sheet(isPresented:$confirmAuto) { confirmation(auto:true) }
        .sheet(isPresented:$confirmBatch) { confirmation(auto:false) }
        .sheet(isPresented:$log) {
            VStack(alignment:.leading,spacing:14) {
                Text("工作树清理记录").font(.title2.bold())
                if trees.history.isEmpty {Text("暂无清理记录").foregroundStyle(dim)}
                ScrollView {
                    VStack(alignment:.leading,spacing:14) {
                        ForEach(trees.history) { entry in
                            Text(entry.date.formatted()+" · "+(entry.automatic ? "自动":"手动")).fontWeight(.semibold)
                            Text("移除 \(entry.removed) / \(entry.checked) · 可用空间净变化 "+(entry.delta.map{amount($0,signed:true)} ?? "未知"))
                            ForEach(entry.messages.indices,id:\.self){i in Text(entry.messages[i]).font(.callout).foregroundStyle(dim).textSelection(.enabled)}
                            Divider()
                        }
                    }.frame(maxWidth:.infinity,alignment:.leading)
                }
                Button("完成"){log=false}.keyboardShortcut(.cancelAction)
            }.padding(24).frame(width:595,height:415)
        }
    }

    private func item(_ row:TreeRow) -> some View {
        HStack(spacing:14) {
            if row.ready {
                Toggle("",isOn:Binding(get:{trees.selected.contains(row.path)},set:{value in
                    if value {trees.selected.insert(row.path)} else {trees.selected.remove(row.path)}
                })).toggleStyle(.checkbox).labelsHidden().disabled(trees.busy || model.cleaning)
            } else {Image(systemName:"lock.fill").foregroundStyle(dim).frame(width:16)}
            VStack(alignment:.leading,spacing:5) {
                Text(row.label).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                Text(row.checkout.map{($0.branch ?? "游离 · "+$0.source)+"  ·  "+row.short} ?? row.short)
                    .lineLimit(1).truncationMode(.middle).font(.caption).foregroundStyle(dim)
            }.help(row.path)
            Spacer(minLength:6)
            if let proof=row.proof {
                if let url=proof.url {Link(proof.label,destination:url)}
                else {Text(proof.label).font(.callout).foregroundStyle(teal)}
            }
            Text(row.reason ?? "可清理").foregroundStyle(row.ready ? teal:dim).font(.callout)
                .lineLimit(2).frame(width:235,alignment:.trailing)
            Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath:row.path)]) } label:{
                Image(systemName:"folder")
            }.buttonStyle(.plain).help("在访达中显示")
        }
    }

    private func confirmation(auto:Bool) -> some View {
        VStack(alignment:.leading,spacing:15) {
            Text(auto ? "开启工作树自动清理？":"移除 \(trees.chosen.count) 个工作树？").font(.title2.bold())
            if auto {
                Text("开启后立即检查一次。此后余量在后台运行时，每隔 24 小时自动发现本地可写磁盘上的工作树，包括新仓库与已挂载的外接磁盘。")
            }
            ScrollView {
                VStack(alignment:.leading,spacing:12) {
                    if auto {
                        Text("仅处理当前账户拥有且经 Git 登记的链接工作树。已合入、无改动且空闲的工作树会直接移除。")
                    } else {
                        ForEach(trees.chosen) {row in
                            Text(row.path).textSelection(.enabled)
                            Text((row.proof?.label ?? "Git")+" · "+(row.checkout?.branch ?? "游离工作树")).foregroundStyle(dim)
                            Divider()
                        }
                    }
                }.frame(maxWidth:.infinity,alignment:.leading)
            }.frame(maxHeight:190)
            Text("余量会复核 MR、PR 或 Git 合并提交，以及当前文件状态。通过检查后，Git 会直接移除工作树、其中的依赖及构建缓存，并删除对应的本地分支。操作不经过废纸篓。")
                .fixedSize(horizontal:false,vertical:true)
            HStack {
                Spacer()
                Button("取消"){confirmAuto=false;confirmBatch=false}.keyboardShortcut(.cancelAction)
                Button(auto ? "开启并执行":"确认移除",role:.destructive) {
                    confirmAuto=false
                    confirmBatch=false
                    if auto {trees.setAutomatic(true,model:model)} else {trees.cleanSelected(model)}
                }.buttonStyle(.borderedProminent).tint(.red)
            }
        }.padding(24).frame(width:525)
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
