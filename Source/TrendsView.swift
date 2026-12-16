import SwiftUI
import Charts

private struct TrendPoint:Identifiable {
    let id:Int
    let sample:Pulse
    let segment:Int
}
struct TrendsView:View {
    @ObservedObject var monitor:SpaceMonitor
    @ObservedObject var model:Model
    let openEvents:Bool
    @State private var hours=1
    @State private var section=0
    @State private var cursor:Date?
    private var history:SpaceJournal {monitor.journal}
    private let blue=Color.blue
    private func clock(_ date:Date) -> String {
        date.formatted(date:hours==1 ? .omitted:.abbreviated,time:.shortened)
    }
    private func metric(_ label:String,_ value:String,_ color:Color) -> some View {
        HStack(spacing:6) {
            Circle().fill(color).frame(width:8,height:8)
            Text(label).foregroundStyle(dim)
            Text(value).fontWeight(.semibold).monospacedDigit()
        }
    }
    private func graph(_ points:[Pulse]) -> some View {
        var segment=0
        var data=[TrendPoint]()
        // Keep bucket extremes when showing a whole week.
        let stride=max(1,points.count/300)
        for start in Swift.stride(from:0,to:points.count,by:stride) {
            let group=points[start..<min(start+stride,points.count)]
            let indexes=Set([start,group.endIndex-1,group.indices.min{points[$0].free<points[$1].free}!,
                group.indices.max{(points[$0].vm ?? 0)<(points[$1].vm ?? 0)}!])
            for i in indexes.sorted() {
                if i>0,points[i].date.timeIntervalSince(points[i-1].date)>180 {segment+=1}
                data.append(TrendPoint(id:i,sample:points[i],segment:segment))
            }
        }
        let selected=cursor.flatMap { d in points.min{abs($0.date.timeIntervalSince(d))<abs($1.date.timeIntervalSince(d))} } ?? points.last
        return VStack(spacing:14) {
            if let p=selected {
                HStack(spacing:22) {
                    metric("可用",amount(p.free),teal)
                    metric("虚拟内存卷",p.vm.map{amount($0)} ?? "—",amber)
                    metric("已用交换空间",p.swap.map{amount($0)} ?? "—",blue)
                    Spacer()
                    Text(clock(p.date)).font(.callout).foregroundStyle(dim)
                }
                Chart(data) { point in
                    let s=point.sample
                    LineMark(x:.value("时间",s.date),y:.value("GB",Double(s.free)/1e9),series:.value("段","free\(point.segment)"))
                        .foregroundStyle(teal).symbol(.circle).symbolSize(s.legacy ? 14:3)
                    if let vm=s.vm {
                        LineMark(x:.value("时间",s.date),y:.value("GB",Double(vm)/1e9),series:.value("段","vm\(point.segment)"))
                            .foregroundStyle(amber).symbol(.circle).symbolSize(s.legacy ? 14:3)
                    }
                    if let swap=s.swap {
                        LineMark(x:.value("时间",s.date),y:.value("GB",Double(swap)/1e9),series:.value("段","swap\(point.segment)"))
                            .foregroundStyle(blue).symbol(.circle).symbolSize(4)
                    }
                    if cursor != nil && p.date==s.date { RuleMark(x:.value("时间",p.date)).foregroundStyle(dim) }
                }
                .frame(height:115)
                .chartYAxis {AxisMarks(position:.leading,values:.automatic(desiredCount:4))}
                .chartXSelection(value:$cursor)
                HStack {
                    Text("单位 GB · 断点表示采样间隔较长。交换空间计入虚拟内存卷。")
                    if cursor != nil {Button("回到最新"){cursor=nil}.buttonStyle(.link)}
                    Spacer()
                    Text("采样 "+String(points.count)+" 次")
                }.font(.caption).foregroundStyle(dim)
            } else {ProgressView("正在读取本机记录…").frame(maxWidth:.infinity)}
        }.padding(16).background(paper,in:RoundedRectangle(cornerRadius:12))
    }
    private func apps(_ label:String,_ rows:[AppLoad],_ note:String,_ color:Color) -> some View {
        VStack(alignment:.leading,spacing:10) {
            Text(label).fontWeight(.semibold)
            if rows.isEmpty {Text("此时点没有可用记录").foregroundStyle(dim)}
            ForEach(Array(rows.prefix(5)),id:\.name) { item in
                HStack {
                    Text(item.name).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text(amount(item.bytes)).monospacedDigit().foregroundStyle(color)
                }.font(.callout).help("\(item.processes) 个进程")
            }
            Text(note).foregroundStyle(dim).font(.caption).fixedSize(horizontal:false,vertical:true)
        }.frame(maxWidth:.infinity,alignment:.leading).padding(16).background(paper,in:RoundedRectangle(cornerRadius:12))
    }
    private func directory(_ row:Growth) -> some View {
        HStack(spacing:10) {
            VStack(alignment:.leading,spacing:4) {
                Text(row.root.name).lineLimit(1)
                Text(row.root.group+" · "+clock(row.date)).font(.caption).foregroundStyle(dim)
            }
            Spacer()
            Text(row.bytes.map{amount($0)} ?? "未读全").foregroundStyle(dim)
            Text(row.delta.map{amount($0,signed:true)} ?? "—")
                .foregroundStyle((row.delta ?? 0)>0 ? amber:teal).frame(width:94,alignment:.trailing)
        }.monospacedDigit().padding(.vertical,3)
        .help(row.root.display+" · "+(row.baseline.map{clock($0)+" 至 "} ?? "")+clock(row.date))
    }
    private func ranking(_ rows:[Growth]) -> some View {
        let measured=rows.filter{$0.delta != nil}
        let gains=measured.filter{($0.delta ?? 0)>0}
        return VStack(alignment:.leading,spacing:9) {
            HStack {
                Text("目录增长排行").fontWeight(.semibold)
                Spacer()
                Text("当前占用").font(.caption).foregroundStyle(dim)
                Text("净增长").font(.caption).foregroundStyle(dim).frame(width:94,alignment:.trailing)
            }
            if gains.isEmpty {
                Text(measured.isEmpty ? "正在建立基线，同一目录需至少两次采样。":"已对比的目录暂无净增长。").foregroundStyle(dim).padding(.vertical,8)
            }
            ForEach(gains.prefix(10),id:\.root.id) { row in
                Divider()
                directory(row)
            }
            DisclosureGroup("全部监控项 · 已对比 \(measured.count) / \(WatchRoot.all.count)") {
                ForEach(rows,id:\.root.id) {directory($0)}
            }.font(.callout)
            Text("按窗口内首末测量值比较。悬停查看路径与实际时段。较大目录采样频率更低。")
                .font(.caption).foregroundStyle(dim)
        }.frame(maxWidth:.infinity,alignment:.leading).padding(16).background(paper,in:RoundedRectangle(cornerRadius:12))
    }
    private func lark(_ rows:[Growth]) -> some View {
        VStack(alignment:.leading,spacing:11) {
            Label("飞书占用分析",systemImage:"info.circle").font(.headline).foregroundStyle(teal)
            Text("上方可选项已计入普通与脚本缓存。网页资源可能含离线数据，聊天记录和附件始终保留。").font(.callout).foregroundStyle(dim)
            ForEach(WatchRoot.lark,id:\.id) { root in
                Divider()
                HStack {
                    Image(systemName:root.id=="cache" ? "globe":"info.circle").frame(width:21).foregroundStyle(dim)
                    if let row=rows.first(where:{$0.root.id==root.id}) {directory(row)}
                    else {Text(root.name); Spacer(); Text("等待采样").foregroundStyle(dim)}
                }
            }
            Text("网页资源指 Service Worker 缓存。聊天相关数据库和附件按目录特征识别，未知结构计入其他资料。").font(.caption).foregroundStyle(dim)
        }.padding(18).background(paper,in:RoundedRectangle(cornerRadius:12))
    }
    private func events(_ start:Date) -> some View {
        let entries=history.alerts.reversed().filter{$0.date>=start}
        return VStack(alignment:.leading,spacing:12) {
            Label("异常写入和空间骤降",systemImage:"bell").font(.headline)
            Text("应用 5 分钟内写入 1 GB、目录 15 分钟内净增 1 GB，或可用空间 15 分钟内减少 5 GB 时提醒。同一来源 30 分钟内只提醒一次。").foregroundStyle(dim).font(.callout)
            if entries.isEmpty {Text("所选时段暂无预警").foregroundStyle(teal).padding(.vertical,16)}
            ForEach(Array(entries.enumerated()),id:\.offset) { _,item in
                Divider()
                HStack {Text(item.title).fontWeight(.semibold); Spacer(); Text(clock(item.date)).foregroundStyle(dim)}
                Text(item.evidence).textSelection(.enabled)
            }
        }.frame(maxWidth:.infinity,alignment:.leading).padding(18).background(paper,in:RoundedRectangle(cornerRadius:12))
    }

    private func earlierDrop(_ points:[Pulse]) -> String? {
        guard let (start,end)=history.largestDrop(points),let last=points.last,
              last.free-end.free>=100_000_000 else {return nil}
        let rows=history.growth(from:start.date,until:end.date)
        let message=history.explain(start,end,changes:rows)
        return "最大回落 · \(clock(start.date)) 至 \(clock(end.date))　\(message)"
    }
    private func diagnosis(_ points:[Pulse],_ now:Date) -> some View {
        HStack(alignment:.top,spacing:10) {
            Image(systemName:"waveform.path.ecg").foregroundStyle(teal)
            VStack(alignment:.leading,spacing:5) {
                Text(history.summary(hours:hours,at:now)).fixedSize(horizontal:false,vertical:true)
                if let text=earlierDrop(points) {
                    Text(text).font(.callout).foregroundStyle(dim).fixedSize(horizontal:false,vertical:true)
                }
            }.textSelection(.enabled)
        }.padding(.horizontal,4)
    }
    var body:some View {
        let now=Date()
        let points=history.window(hours,at:now)
        let rows=history.changes(hours,at:now)
        let last=cursor.flatMap { d in points.min{abs($0.date.timeIntervalSince(d))<abs($1.date.timeIntervalSince(d))} } ?? points.last
        VStack(spacing:0) {
            HStack {
                Picker("监控内容",selection:$section) {
                    Text("空间趋势").tag(0)
                    Text("飞书分析").tag(1)
                    Text("预警记录").tag(2)
                }.labelsHidden().pickerStyle(.segmented).frame(width:300).disabled(model.cleaning)
                Spacer()
                Picker("时间范围",selection:$hours) {
                    Text("1 小时").tag(1)
                    Text("24 小时").tag(24)
                    Text("7 天").tag(168)
                }.labelsHidden().pickerStyle(.segmented).frame(width:236)
                Button {cursor=nil;monitor.sample(force:true)} label:{
                    Label(monitor.sampling ? "采样中":"立即采样",systemImage:"arrow.clockwise")
                }.disabled(monitor.sampling || model.cleaning).help("刷新当前进程和高频目录，慢速目录继续按计划采样")
            }.padding(.horizontal,20).padding(.vertical,14)
            ScrollView {
                VStack(alignment:.leading,spacing:14) {
                    if let failure=monitor.failure {Text(failure).foregroundStyle(amber)}
                    if section==0 {
                        graph(points)
                        diagnosis(points,now)
                        HStack(alignment:.top,spacing:14) {
                            ranking(rows)
                            VStack(spacing:12) {
                                apps("内存占用 · "+(last.map{clock($0.date)} ?? "—"),last?.memory ?? [],
                                     "同一应用的进程内存足迹合计。只作排查线索，不能据此分摊交换文件。",teal)
                                apps("采样前 5 分钟写入",last.map{history.writers(since:$0.date.addingTimeInterval(-300),at:$0.date)} ?? [],
                                     "仅计可观测进程的写入，含覆盖与临时文件。短命进程可能漏记。",amber)
                            }.frame(width:305)
                        }
                    } else if section==1 {
                        LarkCacheView(model:model,monitor:monitor)
                        lark(rows)
                    }
                    else {events(now.addingTimeInterval(-Double(hours)*3600))}
                }.padding(.horizontal,18).padding(.bottom,18)
            }
        }.onAppear {if openEvents {section=2}}
        .onChange(of:hours){_,_ in cursor=nil}
        .onReceive(NotificationCenter.default.publisher(for:.showTrends)) { note in
            if note.object as? String=="alerts" {section=2}
        }
    }
}
