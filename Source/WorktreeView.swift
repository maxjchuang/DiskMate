import SwiftUI

struct WorktreeView:View {
    @ObservedObject var model:Model
    @ObservedObject var trees:Worktrees
    @State private var setup=false
    @State private var confirmAuto=false
    @State private var confirmBatch=false
    @State private var log=false

    var body:some View {
        VStack(spacing:0) {
            HStack(spacing:14) {
                Toggle("每天自动清理",isOn:Binding(get:{trees.enabled},set:{value in
                    if value {confirmAuto=true} else {trees.setAutomatic(false,model:model)}
                })).toggleStyle(.switch).tint(teal)
                    .disabled(trees.busy || model.cleaning || !trees.configured)
                Text(trees.enabled ? "下次检查 "+trees.nextRun.formatted(date:.abbreviated,time:.shortened) : "仅处理已合入、无改动且空闲的工作树")
                    .font(.callout).foregroundStyle(dim)
                Spacer()
                Button("扫描范围 · \(trees.roots.count)"){setup=true}.disabled(trees.busy || model.cleaning)
                Button("清理记录"){log=true}
                Button("重新检查"){trees.scan(model)}.disabled(trees.busy || model.cleaning)
            }.padding(.horizontal,22).padding(.vertical,14)
            Divider()
            if trees.rows.isEmpty {
                VStack(spacing:12) {
                    if trees.busy {ProgressView().controlSize(.small)}
                    else {Image(systemName:"arrow.triangle.branch").font(.title).foregroundStyle(teal)}
                    Text(trees.busy || !trees.configured || !trees.inspected ? trees.status:"当前范围内没有独立工作树")
                    if !trees.configured {Button("设置扫描范围"){setup=true}}
                }.frame(maxWidth:.infinity,maxHeight:.infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing:0) {
                        ForEach(trees.rows) { row in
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
                Button("全选可清理项"){trees.selected=Set(trees.candidates.map(\.path))}
                    .buttonStyle(.plain).foregroundStyle(teal).disabled(trees.busy || trees.candidates.isEmpty)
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
                Text(row.checkout.map{$0.branch ?? "游离 · "+$0.source} ?? row.short)
                    .lineLimit(1).truncationMode(.middle).font(.caption).foregroundStyle(dim)
            }.help(row.path)
            Spacer(minLength:6)
            if let mr=row.proof {Link("MR #"+String(mr.number),destination:mr.url)}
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
                Text("开启后立即检查一次。此后余量在后台运行时，每隔 24 小时检查以下目录，新出现的工作树也会纳入。")
            }
            ScrollView {
                VStack(alignment:.leading,spacing:12) {
                    if auto {
                        ForEach(trees.roots,id:\.self){path in Text(path).textSelection(.enabled)}
                    } else {
                        ForEach(trees.chosen) {row in
                            Text(row.path).textSelection(.enabled)
                            Text("MR #\(row.proof?.number ?? 0) · "+(row.checkout?.branch ?? "游离工作树")).foregroundStyle(dim)
                            Divider()
                        }
                    }
                }.frame(maxWidth:.infinity,alignment:.leading)
            }.frame(maxHeight:190)
            Text("余量会核对 Codebase 的合入记录、提交历史和本地状态。通过检查后，Git 会直接移除工作树、其中的依赖及构建缓存，并删除对应的本地分支。操作不经过废纸篓。")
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
    @State private var paths=[String]()
    @State private var host=""
    @State private var problem=""
    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            Text("工作树扫描范围").font(.title2.bold())
            Text("选择存放工作树的父目录。只检查当前用户主目录下两层以内的 Git 链接工作树。修改范围后需重新开启自动清理。").foregroundStyle(dim)
            List(paths,id:\.self) { path in
                HStack {
                    Text(path).textSelection(.enabled)
                    Spacer()
                    Button {paths.removeAll{$0==path}} label:{Image(systemName:"minus.circle")}.buttonStyle(.plain)
                }
            }.frame(height:138)
            Button("添加目录…") {
                let panel=NSOpenPanel()
                panel.canChooseDirectories=true
                panel.canChooseFiles=false
                if panel.runModal() == .OK,let url=panel.url {
                    let path=url.resolvingSymlinksInPath().path
                    guard path.hasPrefix(home+"/") else {problem="请选择个人主目录内的文件夹";return}
                    problem=""
                    if !paths.contains(path) { paths.append(path) }
                }
            }
            TextField("Codebase 主机名",text:$host)
            Text("使用已登录的 Codebase CLI 查询该主机对应仓库的 MR。").font(.callout).foregroundStyle(dim)
            if !problem.isEmpty {Text(problem).foregroundStyle(amber)}
            HStack {
                Spacer()
                Button("取消"){dismiss()}.keyboardShortcut(.cancelAction)
                Button("保存并检查"){
                    trees.configure(paths,host:host.lowercased())
                    dismiss()
                    trees.scan(model)
                }.disabled(!matches(host,#"^[A-Za-z0-9.-]+$"#) || model.cleaning || trees.busy).keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width:540)
        .onAppear{paths=trees.roots;host=trees.host}
    }
}
