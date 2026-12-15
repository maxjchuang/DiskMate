import SwiftUI

struct LargeView:View {
    @ObservedObject var model:Model
    @ObservedObject var browser:LargeBrowser
    @State private var query=""
    @State private var folder:String?
    @State private var kind=0
    @State private var threshold:Int64=GB
    @State private var onlyAvailable=false
    @State private var confirm=false

    private var filtered:[LargeItem] {
        browser.items.filter { row in
            row.bytes>=threshold && (kind==0 || row.directory==(kind==2)) &&
            (!onlyAvailable || row.selectable) &&
            (query.isEmpty || row.short.localizedCaseInsensitiveContains(query)) &&
            (folder.map{row.path.hasPrefix($0+"/")} ?? true)
        }
    }
    var body:some View {
        let results=filtered
        VStack(spacing:0) {
            HStack(spacing:12) {
                Picker("类型",selection:$kind) {
                    Text("全部").tag(0)
                    Text("文件").tag(1)
                    Text("文件夹").tag(2)
                }.pickerStyle(.segmented).labelsHidden().frame(width:192)
                Picker("大小",selection:$threshold) {
                    Text("≥ 100 MB").tag(Int64(100_000_000))
                    Text("≥ 500 MB").tag(Int64(500_000_000))
                    Text("≥ 1 GB").tag(GB)
                    Text("≥ 5 GB").tag(GB*5)
                }.labelsHidden().frame(width:116)
                Toggle("仅可选",isOn:$onlyAvailable)
                Spacer()
                TextField("搜索名称或路径",text:$query).textFieldStyle(.roundedBorder).frame(maxWidth:240)
                if browser.running {
                    Button("停止扫描"){browser.stop()}
                } else {
                    Button("重新扫描"){folder=nil;browser.start()}.disabled(model.cleaning)
                }
            }.padding(.horizontal,22).padding(.vertical,13)
            HStack(spacing:8) {
                if let folder {
                    Button { self.folder=nil } label:{Label("全部位置",systemImage:"chevron.left")}
                    Text(folder).lineLimit(1).truncationMode(.middle)
                } else {
                    Text("启动磁盘 · \(results.count) 项")
                    Text("文件夹包含子项，大小不可直接相加").foregroundStyle(dim)
                }
                Spacer()
                Text("占用从大到小 ↓").foregroundStyle(dim)
            }.font(.callout).padding(.horizontal,24).padding(.bottom,10)
            Divider()
            if results.isEmpty {
                VStack(spacing:12) {
                    if browser.running {ProgressView().controlSize(.small)}
                    else {Image(systemName:"folder.badge.questionmark").font(.largeTitle)}
                    Text(browser.running ? "正在查找符合条件的项目…" : "没有符合条件的项目")
                    Button("查看 100 MB 以上的全部项目") {
                        threshold=100_000_000; onlyAvailable=false; query=""; folder=nil; kind=0
                    }
                }.foregroundStyle(dim).frame(maxWidth:.infinity,maxHeight:.infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing:0) {
                        ForEach(results) { row in
                            line(row).padding(.horizontal,24)
                                .background(browser.selected.contains(row.path) ? teal.opacity(0.075):Color.clear)
                            Divider().padding(.leading,54)
                        }
                    }
                }.background(paper)
            }
            Divider()
            HStack(spacing:12) {
                if browser.running || model.cleaning {ProgressView().controlSize(.small)}
                Text(browser.status).foregroundStyle(dim).font(.callout).lineLimit(1)
                Spacer()
                if !browser.selected.isEmpty {
                    Button("清空选择"){browser.selected=[]}.buttonStyle(.plain).disabled(model.cleaning)
                }
                Text("已选 \(browser.selected.count) 项 · "+amount(browser.nominal)).monospacedDigit()
                Button("复核清理…"){confirm=true}.buttonStyle(.borderedProminent).tint(teal).controlSize(.large)
                    .disabled(model.cleaning || browser.selected.isEmpty)
            }.padding(.horizontal,20).padding(.vertical,13).background(paper)
        }
        .overlay(alignment:.trailing) {
            if let row=browser.details {
                Color.black.opacity(0.13).onTapGesture{browser.details=nil}
                details(row).frame(width:355).background(.regularMaterial).shadow(color:.black.opacity(0.15),radius:12)
            }
        }
        .sheet(isPresented:$confirm) {
            VStack(alignment:.leading,spacing:14) {
                Text("复核 \(browser.chosen.count) 项 · "+amount(browser.nominal)).font(.title2.bold())
                Text("手选文件和文件夹会整体移入废纸篓。专用清理命令可能永久移除缓存或设备数据。执行前将逐项复查。")
                    .foregroundStyle(dim).fixedSize(horizontal:false,vertical:true)
                ScrollView {
                    VStack(alignment:.leading,spacing:10) {
                        ForEach(browser.chosen) { row in
                            HStack {
                                Text(row.target?.action.label ?? "").fontWeight(.semibold)
                                Spacer()
                                Text(amount(row.bytes)).monospacedDigit()
                                Button("移除"){browser.toggle(row)}
                            }
                            Text(row.short).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                            if row.target?.action != .manual {Text(row.target?.impact ?? "").font(.caption).foregroundStyle(dim)}
                            Divider()
                        }
                    }
                }.frame(maxHeight:310)
                HStack {
                    Spacer()
                    Button("取消"){confirm=false}.keyboardShortcut(.cancelAction)
                    Button("确认处理",role:.destructive){confirm=false;browser.clean(using:model)}
                        .buttonStyle(.borderedProminent).tint(.red).disabled(browser.selected.isEmpty)
                }
            }.frame(width:530).padding(24)
        }
    }

    private func line(_ row:LargeItem) -> some View {
        let on=browser.selected.contains(row.path)
        return HStack(spacing:12) {
            if row.selectable {
                Button {browser.toggle(row)} label:{
                    Image(systemName:on ? "checkmark.square.fill":"square")
                        .font(.system(size:17)).foregroundStyle(on ? teal:dim).frame(width:19)
                }.buttonStyle(.plain).disabled(model.cleaning).accessibilityLabel("选择 "+row.name)
            } else {
                Image(systemName:"lock.fill").foregroundStyle(dim).frame(width:19).help(row.lock ?? "仅查看")
            }
            Button {browser.details=row} label:{
                HStack(spacing:12) {
                    Image(systemName:row.directory ? "folder.fill":"doc.fill")
                        .font(.system(size:20)).foregroundStyle(row.directory ? Color.accentColor:teal).frame(width:26)
                    VStack(alignment:.leading,spacing:4) {
                        Text(row.name).lineLimit(1).fontWeight(.medium).truncationMode(.middle)
                        Text(row.short).lineLimit(1).truncationMode(.middle).font(.caption).foregroundStyle(dim)
                    }
                    Spacer(minLength:4)
                    Text(row.lock ?? (row.target?.action.trash == true ? "移到废纸篓":"专用清理"))
                        .foregroundStyle(row.selectable ? teal:dim).font(.callout).lineLimit(1).frame(width:145,alignment:.trailing)
                    VStack(alignment:.trailing,spacing:2) {
                        Text((row.incomplete ? "≥ ":"")+amount(row.bytes)).fontWeight(.semibold).monospacedDigit()
                        if let old=browser.previous[row.path],!row.incomplete,old != row.bytes {
                            Text(amount(row.bytes-old,signed:true)).font(.caption).foregroundStyle(old<row.bytes ? amber:teal)
                        }
                    }.frame(width:114,alignment:.trailing)
                    Image(systemName:"chevron.right").foregroundStyle(.tertiary)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).help(row.path)
        }.padding(.vertical,8)
    }
    private func details(_ row:LargeItem) -> some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Text(row.directory ? "文件夹":"文件").foregroundStyle(dim)
                Spacer()
                Button {browser.details=nil} label:{Image(systemName:"xmark.circle.fill").font(.title2)}
                    .buttonStyle(.plain).keyboardShortcut(.cancelAction)
            }
            ScrollView {
                VStack(alignment:.leading,spacing:13) {
                    Text(row.name).font(.title3.bold()).textSelection(.enabled)
                    Text((row.incomplete ? "至少 ":"")+amount(row.bytes)).font(.title.bold())
                    if let date=row.modified {Text("修改于 "+date.formatted(date:.abbreviated,time:.shortened)).foregroundStyle(dim)}
                    Divider()
                    if let reason=row.lock {Label(reason,systemImage:"lock.fill").foregroundStyle(amber)}
                    if let target=row.target {
                        Text(target.action.label).bold()
                        Text(target.impact).foregroundStyle(dim).lineSpacing(3)
                    }
                    Text(row.path).textSelection(.enabled).font(.system(.callout,design:.monospaced))
                    Button("在访达中显示"){NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath:row.path)])}
                    if row.directory {
                        Button("查看此目录下的大项") {
                            folder=row.path; query=""; kind=0; threshold=100_000_000
                            onlyAvailable=false; browser.details=nil
                        }
                    }
                }.frame(maxWidth:.infinity,alignment:.leading)
            }
            if row.selectable {
                Button(browser.selected.contains(row.path) ? "取消选择":"选择此项") {
                    browser.toggle(row);browser.details=nil
                }.buttonStyle(.borderedProminent).tint(teal).disabled(model.cleaning)
            }
        }.padding(21).frame(maxHeight:.infinity)
    }
}
