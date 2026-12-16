import SwiftUI

struct SessionFileView:View {
    let item:SessionItem
    @ObservedObject var sessions:Sessions
    @ObservedObject var model:Model
    @Binding var result:Report?
    @Environment(\.dismiss) private var dismiss
    @State private var inventory=WorkFileInventory()
    @State private var selected=Set<String>()
    @State private var minimum:Int64=100_000_000
    @State private var query=""
    @State private var fileType=""
    @State private var loading=true
    @State private var stage=0
    @State private var error:String?
    @State private var progress=""
    private var policy:WorkFilePolicy {WorkFilePolicy(item:item,index:sessions.index)}
    private var chosen:[WorkFile] {inventory.files.filter{selected.contains($0.id)}}
    private var matches:[WorkFile] {
        if stage>0 {return chosen}
        return inventory.files.filter{$0.bytes>=minimum && (fileType.isEmpty || fileType==$0.type) &&
            (query.isEmpty || $0.relative.localizedCaseInsensitiveContains(query))}
    }
    private var kinds:[String] {
        let counts=Dictionary(grouping:inventory.files.filter{$0.bytes>=minimum && !$0.type.isEmpty},by:\.type)
        return counts.keys.sorted{a,b in
            let left=counts[a]?.count ?? 0, right=counts[b]?.count ?? 0
            return left==right ? a<b:left>right
        }
    }
    private var blocked:String? {
        if inventory.incomplete {return "部分路径无法读取，请刷新后再试"}
        return sessions.reason(item)
    }
    var body:some View {
        let rows=matches
        VStack(spacing:0) {
            VStack(alignment:.leading,spacing:10) {
                HStack {
                    Text(stage==0 ? "按文件选择" : "复核所选文件").font(.title2.bold())
                    Spacer()
                    Button("在访达中显示"){NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath:item.path)])}
                    Button {dismiss()} label:{Image(systemName:"xmark.circle.fill").font(.title2).foregroundStyle(dim)}
                        .buttonStyle(.plain).keyboardShortcut(.cancelAction).disabled(model.cleaning)
                }
                Text(sessions.inventory.graph.title(for:item)).fontWeight(.medium).lineLimit(1)
                Text(item.short).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                if stage==0 {
                    HStack(spacing:10) {
                        Picker("大小",selection:$minimum) {
                            Text("全部文件").tag(Int64(0))
                            Text("≥ 1 MB").tag(Int64(1_000_000))
                            Text("≥ 10 MB").tag(Int64(10_000_000))
                            Text("≥ 100 MB").tag(Int64(100_000_000))
                            Text("≥ 1 GB").tag(GB)
                        }.labelsHidden().frame(width:120)
                        Picker("类型",selection:$fileType) {
                            Text("全部类型").tag("")
                            ForEach(kinds,id:\.self){kind in Text(kind.uppercased()).tag(kind)}
                        }.labelsHidden().frame(width:115)
                        TextField("搜索文件名或相对路径",text:$query).textFieldStyle(.roundedBorder)
                        Button("仅看已选"){stage=1}.disabled(chosen.isEmpty)
                    }.disabled(loading)
                }
                HStack {
                    Label("保留 \(item.ids.count) 条关联会话、outputs 和未选文件",systemImage:"checkmark.shield").foregroundStyle(teal)
                    Spacer()
                    Text("\(rows.count) 个文件 · "+amount(rows.reduce(0){$0+$1.bytes})).monospacedDigit()
                }.font(.callout)
                if let warning=item.caution {Text(warning).foregroundStyle(amber).font(.callout)}
                if let reason=blocked {Label(reason,systemImage:"info.circle").foregroundStyle(amber)}
                else if stage>0 {
                    Text("所选文件可能被多个会话引用。仅移动下列文件，可在废纸篓放回。清空前仍占用空间。")
                        .foregroundStyle(amber).font(.callout)
                }
            }.padding(18)
            Divider()
            if loading || rows.isEmpty {
                VStack(spacing:12) {
                    if loading {ProgressView().controlSize(.small)}
                    Text(loading ? "正在递归统计工作文件…" : "没有符合筛选条件的文件").foregroundStyle(dim)
                    if !loading {
                        Button("显示全部文件"){minimum=0;query="";fileType=""}
                    }
                }.frame(maxWidth:.infinity,maxHeight:.infinity)
            } else {
                HStack(spacing:12) {
                    if stage==0 {
                        let selectable=rows.filter{$0.lock==nil}
                        Toggle("全选",sources:selectable.map(selection),isOn:\.self)
                            .toggleStyle(.checkbox).font(.body)
                            .accessibilityLabel("全选当前筛选结果")
                            .help("选择或取消当前筛选中的可选文件，保留其他选择")
                            .disabled(selectable.isEmpty || blocked != nil || model.cleaning)
                    }
                    Text("文件名与相对路径")
                    Spacer()
                    Text("修改日期").frame(width:96,alignment:.trailing)
                    Text("目录占用 ↓").frame(width:103,alignment:.trailing)
                }.font(.caption).foregroundStyle(dim).padding(.leading,stage==0 ? 18:49).padding(.trailing,55).padding(.vertical,7)
                ScrollView {
                    LazyVStack(spacing:0) {
                        ForEach(rows) {file in
                            fileRow(file).padding(.horizontal,18).padding(.vertical,8)
                                .background(selected.contains(file.id) ? teal.opacity(0.08):Color.clear)
                            Divider().padding(.leading,49)
                        }
                    }
                }.background(paper).id(String(stage)+String(minimum)+fileType+query)
            }
            Divider()
            HStack {
                if !progress.isEmpty {ProgressView().controlSize(.small);Text(progress)}
                else {
                    Text("已选 \(chosen.count) 个 · "+amount(chosen.reduce(0){$0+$1.bytes})).fontWeight(.medium)
                    if stage==0 && !chosen.isEmpty {Button("清空选择"){selected=[]}.buttonStyle(.plain).foregroundStyle(dim)}
                }
                Spacer()
                if stage>0 {Button("返回选择"){stage=0}.disabled(model.cleaning)}
                Button(stage==0 ? "复核所选文件…" : "确认移入废纸篓") {
                    if stage==0 {stage=1} else {process()}
                }.buttonStyle(.borderedProminent).controlSize(.large).tint(stage==1 ? .red:teal)
                    .disabled(loading || model.cleaning || chosen.isEmpty || blocked != nil)
            }.padding(16)
        }
        .frame(width:775,height:565)
        .interactiveDismissDisabled(model.cleaning)
        .onChange(of:minimum){_,_ in fileType=""}
        .onAppear {load()}
        .alert("无法处理",isPresented:Binding(get:{error != nil},set:{if !$0 {error=nil}})){
            Button("知道了"){error=nil}
        } message:{Text(error ?? "")}
    }
    private func selection(_ file:WorkFile) -> Binding<Bool> {
        Binding(get:{selected.contains(file.id)},set:{value in
            guard !model.cleaning,stage==0,file.lock==nil,blocked==nil else {return}
            if value {selected.insert(file.id)} else {selected.remove(file.id)}
            if selected.isEmpty {stage=0}
        })
    }
    private func fileRow(_ file:WorkFile) -> some View {
        HStack(spacing:12) {
            if let reason=file.lock ?? blocked {
                Image(systemName:"info.circle").frame(width:18).foregroundStyle(dim).help(reason)
            } else {
                Toggle("",isOn:selection(file)).toggleStyle(.checkbox).labelsHidden().accessibilityLabel("选择 "+file.name)
                    .help(file.relative).disabled(model.cleaning || stage==1)
            }
            VStack(alignment:.leading,spacing:4) {
                Text(file.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                Text(file.lock ?? (file.folder.isEmpty ? "work":file.folder)).font(.caption)
                    .lineLimit(stage==0 ? 1:nil).truncationMode(.middle).foregroundStyle(dim)
            }.frame(maxWidth:.infinity,alignment:.leading).help(file.relative).textSelection(.enabled)
            Text(file.date.formatted(.dateTime.year().month().day())).font(.caption).foregroundStyle(dim)
                .frame(width:96,alignment:.trailing)
            VStack(alignment:.trailing,spacing:3) {
                Text(amount(file.bytes)).monospacedDigit().fontWeight(.medium)
                if let bytes=file.exclusive,bytes != file.bytes {
                    Text("独占 "+amount(bytes)).font(.caption).foregroundStyle(teal)
                }
            }.frame(width:103,alignment:.trailing)
            Button {NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath:item.path+"/"+file.relative)])} label:{
                Image(systemName:"folder")
            }.buttonStyle(.plain).help("在访达中显示")
        }
    }
    private func load() {
        let rule=policy
        DispatchQueue.global(qos:.userInitiated).async {
            let response=Result{try rule.read()}
            DispatchQueue.main.async {
                loading=false
                switch response {
                case .failure(let e):error=e.localizedDescription
                case .success(let data):
                    inventory=data
                    if !data.files.contains(where:{$0.bytes>=minimum}) {minimum=0}
                }
            }
        }
    }
    private func process() {
        let batch=chosen,rule=policy
        guard stage==1,!model.cleaning,blocked==nil,!batch.isEmpty else {return}
        model.cleaning=true
        progress="复核关联会话和文件占用…"
        DispatchQueue.global(qos:.userInitiated).async {
            do {
                let (report,paths)=try rule.trash(batch) {index in
                    DispatchQueue.main.async {progress="正在处理 \(index) / \(batch.count)"}
                }
                DispatchQueue.main.async {
                    model.cleaning=false
                    sessions.removed=paths
                    result=report
                    dismiss()
                }
            } catch let failure {
                DispatchQueue.main.async {
                    model.cleaning=false
                    progress=""
                    stage=0
                    selected=[]
                    error=failure.localizedDescription
                }
            }
        }
    }
}
