import SwiftUI

final class LayerReader:ObservableObject {
    @Published var report:FolderReport?
    @Published var loading=false
    @Published var note:String?
    private var probe:FolderProbe?
    deinit {probe?.stop()}
    func clear() {
        probe?.stop()
        probe=nil;report=nil;loading=false;note=nil
    }
    func cancel() {
        clear()
        note="已停止实测，保留快照数据。"
    }
    func inspect(_ path:String,browser:LargeBrowser,model:Model) {
        clear()
        let task=FolderProbe()
        probe=task;loading=true
        let previous=browser.previous
        DispatchQueue.global(qos:.userInitiated).async { [weak self] in
            let outcome=Result{try task.read(path,previous:previous,titles:true)}
            DispatchQueue.main.async { [weak self] in
                guard let self,self.probe===task else {return}
                self.loading=false;self.probe=nil
                guard !model.cleaning else {return}
                switch outcome {
                case .success(let result):
                    browser.reconcile(result)
                    self.report=result
                case .failure(let error):
                    self.note=error.localizedDescription
                }
            }
        }
    }
}

struct FolderDecision:View {
    let report:FolderReport
    let visit:(LargeItem)->Void
    private var facts:ItemFacts {report.parent}
    private var row:LargeItem {facts.row}
    private var advice:FileAdvice {facts.advice}
    private func fact(_ title:String,_ value:String) -> some View {
        HStack(alignment:.firstTextBaseline) {
            Text(title).foregroundStyle(dim)
            Spacer()
            Text(value).multilineTextAlignment(.trailing).textSelection(.enabled)
        }.font(.callout)
    }
    var body:some View {
        VStack(alignment:.leading,spacing:10) {
            Label(facts.decision,systemImage:"lightbulb").font(.headline).foregroundStyle(row.level == .ordinary ? teal:amber)
            Text(advice.role).fontWeight(.medium)
            Text(advice.impact).fixedSize(horizontal:false,vertical:true)
            Text(advice.next).foregroundStyle(dim).fixedSize(horizontal:false,vertical:true)
            Divider()
            fact("实测时间",report.measured.formatted(date:.omitted,time:.standard))
            fact("占用检查",facts.busy==nil ? "无法核实":facts.busy==true ? "使用中":"未发现占用")
            if !facts.processes.isEmpty {fact("相关进程",facts.processes.prefix(4).joined(separator:"、"))}
            if let latest=facts.latest {
                fact(row.directory ? "最近写入（含子项）":"修改时间",latest.formatted(date:.abbreviated,time:.shortened))
            }
            if let old=facts.snapshot,!row.incomplete {
                fact("上次扫描",amount(old)+"  ·  "+amount(row.bytes-old,signed:true))
            }
            if let bytes=facts.exclusive {fact("独占空间",amount(bytes))}
            if row.directory {
                fact("文件数（含子项）",(row.incomplete ? "至少 ":"")+String(facts.files))
                if report.skipped>0 {fact("跳过的链接或受限项",String(report.skipped))}
                if !report.types.isEmpty {fact("本层文件类型",report.types.joined(separator:"\n"))}
                if !report.children.isEmpty {
                    Divider()
                    Text("本层占用最大").fontWeight(.medium)
                    ForEach(report.children.prefix(5),id:\.row.path) { child in
                        Button {visit(child.row)} label:{
                            HStack {
                                Image(systemName:child.row.directory ? "folder":"doc")
                                Text(child.row.name).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Text((child.row.incomplete ? "≥ ":"")+amount(child.row.bytes)).monospacedDigit()
                                Image(systemName:"chevron.right")
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain).font(.callout)
                    }
                }
            }
            Text("修改时间不能证明长期未用。共享块、废纸篓和其他进程会影响实际释放量。")
                .font(.caption).foregroundStyle(dim).fixedSize(horizontal:false,vertical:true)
        }
    }
}

struct SessionEvidence:View {
    let path:String
    let sessions:[FolderSession]?
    let lastWrite:Date?
    @State private var expanded=false
    @State private var copied:String?
    private func link(_ session:FolderSession)->some View {
        VStack(alignment:.leading,spacing:4) {
            Text(session.display).fontWeight(.medium).lineLimit(2).textSelection(.enabled)
            Text("最后活跃 "+session.time).font(.callout).monospacedDigit()
            HStack(spacing:5) {
                Text(session.flags).lineLimit(1)
                Spacer()
                Button(copied==session.id ? "已复制 ID":"ID · "+session.id.suffix(8)) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(session.id,forType:.string)
                    copied=session.id
                }.buttonStyle(.plain).foregroundStyle(teal).help(session.id)
            }.font(.caption).foregroundStyle(dim)
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
    var body:some View {
        let risk=SessionRisk(sessions,lastWrite:lastWrite)
        return VStack(alignment:.leading,spacing:8) {
            HStack {
                Label("关联会话",systemImage:"bubble.left.and.bubble.right").fontWeight(.semibold)
                Spacer()
                if let sessions {Text("\(sessions.count) 个").foregroundStyle(dim)}
            }
            if let all=sessions,let latest=all.first {
                link(latest)
                Text("闲置 \(latest.idle) 天 · "+risk.level).fontWeight(.medium).foregroundStyle(amber)
                Text(risk.reason).fixedSize(horizontal:false,vertical:true).font(.callout)
                if all.count>1 {
                    DisclosureGroup("其余 \(all.count-1) 个会话",isExpanded:$expanded) {
                        LazyVStack(alignment:.leading,spacing:8) {
                            ForEach(all.dropFirst()) { session in Divider();link(session) }
                        }.padding(.top,5)
                    }.font(.callout)
                }
                Text(FolderLinks.basis(path)+"。").font(.caption).foregroundStyle(dim).fixedSize(horizontal:false,vertical:true)
            } else {
                Text(risk.reason).foregroundStyle(dim).font(.callout)
            }
        }.padding(11).background(teal.opacity(0.065),in:RoundedRectangle(cornerRadius:9))
    }
}
