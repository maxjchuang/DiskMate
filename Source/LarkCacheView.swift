import SwiftUI

struct LarkCacheView:View {
    @ObservedObject var model:Model
    @ObservedObject var monitor:SpaceMonitor
    @State private var options=[AgentItem]()
    @State private var selected=Set<String>()
    @State private var checking=false
    @State private var confirm=false
    @State private var failure:String?
    private var chosen:[AgentItem] {options.filter{selected.contains($0.id) && $0.eligible}}
    private var nominal:Int64 {chosen.reduce(0){$0+$1.bytes}}
    private var busy:Bool {checking || model.cleaning}

    private var summary:String {
        let names=chosen.compactMap{$0.detail["name"] as? String}.joined(separator:"、")
        return names+" · "+amount(nominal)
    }
    private func option(_ item:AgentItem) -> some View {
        HStack(spacing:12) {
            if item.eligible {
                Toggle("",isOn:Binding(get:{selected.contains(item.id)},set:{value in
                    if value {selected.insert(item.id)} else {selected.remove(item.id)}
                })).toggleStyle(.checkbox).labelsHidden().disabled(busy)
                    .accessibilityLabel(item.detail["name"] as? String ?? "选择缓存")
            } else {Image(systemName:"lock.fill").foregroundStyle(dim).frame(width:15)}
            VStack(alignment:.leading,spacing:3) {
                HStack(spacing:8) {
                    Text(item.detail["name"] as? String ?? "").fontWeight(.medium)
                    if let count=item.detail["folderCount"] as? Int,count>0 {
                        Text("\(count) 个缓存目录").font(.caption).foregroundStyle(dim)
                    }
                }
                Text(item.detail["impact"] as? String ?? "").font(.caption).foregroundStyle(dim)
            }
            Spacer()
            Text(item.detail["partial"] as? Bool==true ? "未核实":amount(item.bytes))
                .monospacedDigit().fontWeight(.medium)
        }.help("仅限 ~/Library/Caches/LarkShell 下的 "+((item.detail["directories"] as? [String]) ?? []).joined(separator:"、"))
    }

    var body:some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Label("清理可重建缓存",systemImage:"sparkles").font(.headline)
                Spacer()
                if busy {ProgressView().controlSize(.small)}
                Button("重新检查"){refresh()}.disabled(busy)
                Button("复核清理…"){confirm=true}
                    .buttonStyle(.borderedProminent).tint(teal).disabled(busy || chosen.isEmpty)
            }
            Text("仅处理所有本机飞书账号中通过检查的缓存，不包含下方锁定的网页离线存储。")
                .foregroundStyle(dim).font(.callout)
            ForEach(options,id:\.id) { item in
                Divider()
                option(item)
            }
            if let failure {Text(failure).foregroundStyle(amber).font(.callout)}
            else {
                let reasons=Set(options.compactMap{$0.detail["lock"] as? String})
                ForEach(reasons.sorted(),id:\.self) { reason in
                    Label(reason,systemImage:"lock.shield").font(.callout).foregroundStyle(amber)
                }
            }
            if !chosen.isEmpty {Text("已选 "+amount(nominal)+" · 直接清除，不经过废纸篓").font(.callout).foregroundStyle(teal)}
        }.padding(18).background(paper,in:RoundedRectangle(cornerRadius:12))
        .onAppear {refresh()}
        .alert("清除所选飞书缓存？",isPresented:$confirm) {
            Button("取消",role:.cancel){}
            Button("确认清除",role:.destructive){clean()}
        } message:{
            Text(summary +
                 "\n将永久清除所有本机飞书账号下符合条件的所选缓存，首次打开可能需要联网。保留网页离线存储、聊天数据库、附件和登录数据。")
        }
    }
    private func refresh() {
        guard !busy else {return}
        checking=true; selected=[]; failure=nil
        DispatchQueue.global(qos:.userInitiated).async {
            let rows=LarkCache.review()
            DispatchQueue.main.async {options=rows; checking=false}
        }
    }
    private func clean() {
        guard !busy,!chosen.isEmpty else {return}
        let batch=chosen
        model.cleaning=true
        failure=nil
        DispatchQueue.global(qos:.userInitiated).async {
            do {
                let plan=try AgentPlans.make(["ids":batch.map(\.id)],matching:batch)
                guard let id=plan["plan"] as? String else {throw Problem("没有通过复核的缓存")}
                let outcome=try AgentPlans.executePlan(["plan":id,"confirm":true])
                guard let before=outcome["beforeFreeBytes"] as? Int64 else {throw Problem("请重新核对可用空间")}
                let notes=(outcome["results"] as? [JSONObject] ?? []).compactMap{$0["message"] as? String}
                let report=Report(before:before,after:outcome["afterFreeBytes"] as? Int64,
                    nominal:batch.reduce(0){$0+$1.bytes},notes:notes+[outcome["ok"] as? Bool==true ?
                        "已保留网页离线存储、聊天记录和附件。":"清理未全部完成，请重新检查。"])
                DispatchQueue.main.async {
                    model.cleaning=false
                    model.report=report
                    model.tick()
                    monitor.refreshLark()
                    refresh()
                }
            } catch {
                DispatchQueue.main.async {
                    model.cleaning=false
                    failure=error.localizedDescription
                    selected=[];options=[]
                }
            }
        }
    }
}
