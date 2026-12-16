import SwiftUI
import AppKit

private struct OpenCodexThread:View {
    let id:String
    @State private var unavailable=false
    var body:some View {
        Button("在 Codex 打开") {
            guard UUID(uuidString:id) != nil,let url=URL(string:"codex://threads/"+id),
                  NSWorkspace.shared.open(url) else {unavailable=true;return}
        }.buttonStyle(.link)
        .alert("无法打开 Codex",isPresented:$unavailable) {
            Button("复制 ID") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(id,forType:.string)
            }
            Button("取消",role:.cancel){}
        }
    }
}

struct SessionEffects:View {
    let item:SessionItem
    let graph:SessionGraph
    var blocked:String?
    private var scratch:Bool {item.part == .scratch}

    var body:some View {
        VStack(alignment:.leading,spacing:9) {
            if let blocked {
                Label(blocked,systemImage:"info.circle").foregroundStyle(amber).fontWeight(.medium)
            }
            if scratch {
                if !item.repositories.isEmpty {
                    Label(item.caution ?? "含 Git 仓库",systemImage:"exclamationmark.triangle").foregroundStyle(amber)
                    ForEach(item.repositories,id:\.relative) { repo in
                        Text(repo.relative).fontWeight(.semibold).textSelection(.enabled)
                        Text(repo.summary).font(.callout).fixedSize(horizontal:false,vertical:true)
                    }
                    Text("整目录处理会同时移走仓库、本地分支和未提交内容。仅按本地 Git 记录判断，未联网同步。按文件选择会跳过仓库。").font(.callout).foregroundStyle(amber)
                } else if let warning=item.caution {
                    Label(warning,systemImage:"exclamationmark.triangle").foregroundStyle(amber)
                    Text("会话已归档，目标仍未完成。请确认不再需要这些中间文件，或仅选择部分文件。").font(.callout)
                }
                let count=graph.sharedIDs(item).count
                let folder=graph.folder(item)
                let files=folder.map{String($0.work.files)+" 个文件 · "} ?? ""
                effect(blocked == nil ? "移入废纸篓":"处理范围","整个 work 目录 · "+files+amount(item.bytes),amber)
                effect("保留","\(count) 条关联会话和同级 outputs 成品"+outputInfo(folder),teal)
                Text("继续这些会话时，依赖的脚本、中间数据或预览文件可能需要重建。清空废纸篓后才可能释放空间。")
                    .font(.callout).foregroundStyle(dim)
            } else {
                let family=graph.related(item).filter{$0.role != "父会话"}
                if !family.isEmpty || item.children>0 {
                    effect("禁止删除","该操作可能连带删除 \(max(item.children,family.count)) 条下级会话。请先逐条查看。",amber)
                } else {
                    effect(blocked == nil ? "永久删除":"处理范围","本条会话和历史 · 日志 "+amount(item.bytes)+"，删除后无法从废纸篓找回。",.red)
                }
                effect("保留","工作目录、项目文件和成品。其他同目录会话需单独选择。",teal)
                if let folder=graph.folder(item) {
                    Text("关联 work 目录 "+amount(folder.work.bytes)+"，不计入会话删除量。").font(.callout).foregroundStyle(dim)
                }
                let resources=graph.linkedResources(item.id)
                if !resources.isEmpty {
                    Text("关联项  "+resources+"。删除对话后，历史中的入口可能丢失。").font(.callout).foregroundStyle(dim)
                }
            }
        }.fixedSize(horizontal:false,vertical:true)
    }
    private func outputInfo(_ folder:FolderImpact?) -> String {
        guard let folder else {return ""}
        if folder.output.incomplete {return "（大小未读全）"}
        if folder.output.files==0 {return "（未发现成品文件）"}
        return "（\(folder.output.files) 个文件，\(amount(folder.output.bytes))）"
    }
    private func effect(_ title:String,_ text:String,_ color:Color) -> some View {
        HStack(alignment:.top,spacing:7) {
            Text(title).font(.callout.bold()).foregroundStyle(color).fixedSize()
            Text(text).font(.callout)
        }
    }
}

struct SessionInspector:View {
    let root:SessionItem
    @ObservedObject var sessions:Sessions
    let onFiles:(SessionItem)->Void
    @State private var trail=[String]()
    @State private var copied:String?
    @State private var relatedQuery=""
    @State private var peersOpen=false
    @State private var filesOpen=false
    @State private var showRelations=false
    private var graph:SessionGraph {sessions.inventory.graph}
    private var current:SessionItem {trail.last.flatMap{graph.logs[$0] ?? graph.workItems[$0]} ?? root}
    private func copy(_ id:String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(id,forType:.string)
        copied=id
    }
    private func navigate(_ next:String?) {
        relatedQuery=""
        peersOpen=false
        filesOpen=false
        showRelations=false
        copied=nil
        if let next {
            if next==root.id {trail=[]}
            else if let i=trail.firstIndex(of:next) {trail=Array(trail.prefix(i+1))}
            else {trail.append(next)}
        } else if !trail.isEmpty {trail.removeLast()}
    }
    var body:some View {
        let item=current
        let main=graph.related(item)
        let peers=graph.peers(item)
        VStack(alignment:.leading,spacing:0) {
            HStack {
                if !trail.isEmpty {
                    Button {navigate(nil)} label:{Label("返回",systemImage:"chevron.left")}
                }
                Picker("详情",selection:$showRelations) {
                    Text("清理影响").tag(false)
                    Text("关联会话 "+String(main.count+peers.count)).tag(true)
                }.labelsHidden().pickerStyle(.segmented).frame(maxWidth:248)
                Spacer()
                if item.part == .scratch {
                    Button("按文件选择"){onFiles(item)}.buttonStyle(.borderedProminent).tint(teal)
                        .fixedSize().help("浏览 work 中的文件，只移动所选文件")
                }
                Button {NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath:item.path)])} label:{
                    Image(systemName:"folder")
                }.help("在访达中显示")
            }.padding(.horizontal,16).padding(.vertical,11)
            Divider()
            ScrollView {
                VStack(alignment:.leading,spacing:13) {
                    Text(graph.title(for:item)).font(.headline).lineLimit(3).help(graph.title(for:item)).textSelection(.enabled)
                    if showRelations && item.part == .scratch {
                        Text("移入废纸篓的范围为 work（"+amount(item.bytes)+"）。对话和 outputs 成品保留。")
                            .font(.callout).foregroundStyle(dim).fixedSize(horizontal:false,vertical:true)
                    }
                    if !showRelations {
                    Text("最近活动  "+item.date.formatted(date:.abbreviated,time:.shortened))
                        .font(.caption).foregroundStyle(dim)
                    SessionEffects(item:item,graph:graph,blocked:sessions.reason(item))
                        .padding(12).frame(maxWidth:.infinity,alignment:.leading)
                        .background(Color(nsColor:.windowBackgroundColor),in:RoundedRectangle(cornerRadius:10))
                    if item.part == .scratch {
                        DisclosureGroup("查看移除与保留的文件",isExpanded:$filesOpen) {
                            if filesOpen {SessionFileList(directory:item.cwd)}
                        }.font(.callout)
                    }
                    if item.part == .conversation {
                        HStack {
                            Text(item.archived ? "已归档":"未归档")
                            Spacer()
                            OpenCodexThread(id:item.id)
                            Button(copied==item.id ? "已复制":"复制会话 ID"){copy(item.id)}
                        }
                        Text(item.id).font(.caption.monospaced()).textSelection(.enabled)
                        Text(item.cwd).font(.caption).foregroundStyle(dim).textSelection(.enabled)
                        if let work=graph.workItem(item) {
                            Button("查看关联的工作文件 · "+amount(work.bytes)){navigate(work.id)}.buttonStyle(.link)
                        }
                    }
                    }
                    if !main.isEmpty || !peers.isEmpty {
                        Divider()
                        Text(item.part == .scratch ? "关联会话（\(main.count)）":"父子会话（\(main.count)）").font(.headline)
                        if item.part == .scratch {
                            Text("按工作目录关联，包含筛选范围外的会话。点击标题查看详情。").font(.caption).foregroundStyle(dim)
                        }
                        if main.count+peers.count>5 {
                            TextField("在关联会话中搜索标题或 ID",text:$relatedQuery).textFieldStyle(.roundedBorder)
                        }
                        links(main)
                        if !peers.isEmpty {
                            DisclosureGroup("仅共用目录（\(peers.count)）",isExpanded:$peersOpen) {
                                Text("目录相同，未查到直接父子关系。").font(.caption).foregroundStyle(dim)
                                links(peers)
                            }
                        }
                    } else {
                        Text("没有查到其他关联会话").foregroundStyle(dim)
                    }
                    Divider()
                    Text(item.part == .scratch ? "工作文件路径":"会话日志路径").font(.callout.bold())
                    Text(item.short).font(.caption.monospaced()).textSelection(.enabled)
                    if item.part == .scratch,let folder=graph.folder(item),folder.output.files>0 {
                        Button("在访达中查看保留的 outputs") {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath:item.cwd+"/outputs")])
                        }
                    }
                }.frame(maxWidth:.infinity,alignment:.leading).padding(16)
            }.id(item.id+String(showRelations))
            if trail.isEmpty && sessions.reason(root)==nil {
                Divider()
                HStack {
                    let checked=sessions.selected.contains(root.id)
                    Button(checked ? "取消选择":(root.part == .scratch ? "选择整个 work 目录":"选择此会话")) {
                        sessions.toggle(root)
                    }.buttonStyle(.borderedProminent).tint(checked ? dim:teal)
                    Spacer()
                }.padding(13).disabled(sessions.busy)
            }
        }.background(paper)
        .onAppear {
            if root.part == .scratch && graph.sharedIDs(root).count>1 {showRelations=true}
        }
        .onChange(of:showRelations) { _,value in
            peersOpen=value && main.isEmpty
            relatedQuery=""
        }
        .onChange(of:relatedQuery) { _,value in
            if !value.isEmpty && !peers.isEmpty {peersOpen=true}
        }
    }

    private func links(_ items:[SessionLink]) -> some View {
        let hits=items.filter{relatedQuery.isEmpty || graph.title($0.id).localizedCaseInsensitiveContains(relatedQuery) || $0.id.localizedCaseInsensitiveContains(relatedQuery)}
        return LazyVStack(alignment:.leading,spacing:0) {
            ForEach(hits) {link in
                let record=graph.logs[link.id]
                VStack(alignment:.leading,spacing:6) {
                    Button {navigate(link.id)} label:{
                        HStack(alignment:.top) {
                            Text(graph.title(link.id)).fontWeight(.medium).multilineTextAlignment(.leading)
                                .lineLimit(3).frame(maxWidth:.infinity,alignment:.leading)
                            if record != nil {Image(systemName:"chevron.right").font(.caption).foregroundStyle(dim)}
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain).disabled(record==nil).help(graph.title(link.id))
                    Text(link.role+" · "+graph.status(link.id)).font(.caption).foregroundStyle(dim)
                    HStack {
                        Text(record.map{amount($0.bytes)} ?? "日志未匹配").font(.caption).foregroundStyle(dim)
                        Spacer()
                        if record != nil {OpenCodexThread(id:link.id).font(.caption)}
                        Button(copied==link.id ? "已复制":String(link.id.suffix(8))+"  复制 ID"){copy(link.id)}
                            .buttonStyle(.plain).foregroundStyle(teal).font(.caption.monospaced()).help(link.id)
                    }
                }.padding(.vertical,9)
                Divider()
            }
            if hits.isEmpty && !items.isEmpty {Text("没有匹配的关联会话").font(.callout).foregroundStyle(dim)}
        }
    }
}

// Kept outside the filtered list so a recent or protected related session
// cannot disappear from the final decision.
struct SessionReviewItem:View {
    let item:SessionItem
    let graph:SessionGraph
    @State private var expanded=false
    var body:some View {
        let links=graph.related(item)
        VStack(alignment:.leading,spacing:9) {
            Text(graph.title(for:item)).fontWeight(.semibold).textSelection(.enabled)
            Text(item.short).font(.caption.monospaced()).textSelection(.enabled)
            SessionEffects(item:item,graph:graph,blocked:nil)
            if !links.isEmpty {
                DisclosureGroup("查看关联会话（\(links.count)）",isExpanded:$expanded) {
                    ForEach(links) {link in
                        VStack(alignment:.leading,spacing:3) {
                            Text(link.role+"  "+graph.title(link.id)).textSelection(.enabled)
                            Text(graph.status(link.id)+" · "+String(link.id.suffix(8))).font(.caption).foregroundStyle(dim)
                        }.frame(maxWidth:.infinity,alignment:.leading).padding(.vertical,4)
                    }
                }
            }
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
}

private struct SessionFileList:View {
    let directory:String
    @State private var names=[String:[String]]()
    var body:some View {
        VStack(alignment:.leading,spacing:9) {
            ForEach(["work","outputs"],id:\.self) { key in
                HStack {
                    Text(key=="work" ? "移入废纸篓 · work":"保留 · outputs").foregroundStyle(key=="work" ? amber:teal)
                    Spacer()
                    Button("在访达中显示") {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath:directory+"/"+key)])
                    }.buttonStyle(.link).disabled(names[key]==nil)
                }
                if let list=names[key] {
                    if list.isEmpty {Text("空目录").font(.caption).foregroundStyle(dim)}
                    ForEach(list.prefix(6),id:\.self){ name in
                        Text(name).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    }
                    if list.count>6 {Text("另有 "+String(list.count-6)+" 个一级项目").font(.caption).foregroundStyle(dim)}
                } else {Text("目录不存在或无法读取").font(.caption).foregroundStyle(dim)}
            }
        }.padding(.top,8).task(id:directory) {
            let base=directory
            let results=await Task.detached(priority:.utility) {
                var found=[String:[String]]()
                for key in ["work","outputs"] {
                    let path=base+"/"+key
                    guard let st=metadata(path),st.st_mode & S_IFMT==S_IFDIR,
                          URL(fileURLWithPath:path).resolvingSymlinksInPath().path==path else {continue}
                    found[key]=try? fm.contentsOfDirectory(atPath:path).sorted()
                }
                return found
            }.value
            if !Task.isCancelled {names=results}
        }
    }
}
