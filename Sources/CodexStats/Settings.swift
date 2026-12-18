import SwiftUI
import StatsCore

struct SettingsPage: View {
    @Bindable var app: AppState
    @State private var showAll = false
    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:16) {
                SourceSettings(app:app)
                Panel {
                    VStack(alignment:.leading,spacing:15) {
                        HStack {
                            SectionHeading(title:"本地索引")
                            Spacer()
                            Button {
                                Task { await app.refresh(force:true) }
                            } label: { Label("重新建立索引",systemImage:"arrow.triangle.2.circlepath") }
                                .buttonStyle(ControlStyle(compact:true)).disabled(app.busy)
                        }
                        if let r = app.report {
                            HStack(spacing:20) {
                                item("已读会话","\(app.sessions.count)")
                                item("日志文件","\(r.files) 份")
                                item("压缩文件","\(r.compressed) 份")
                                item("数据规模",ByteCountFormatter.string(fromByteCount:r.bytes,countStyle:.file))
                                item("导入失败","\(r.failures) 份")
                            }
                            Hairline()
                            notes("读取情况","上次刷新复用 \(r.cached) 份索引，增量读取 \(r.resumed) 份文件。共 \(r.detailedRecords) 条请求记录。")
                            let turns = app.sessions.flatMap(\.turns)
                            let missingTime = turns.filter { $0.duration == nil }.count
                            let missingUsage = turns.filter { $0.buckets.isEmpty }.count
                            let approximate = turns.filter(\.estimated).count
                            let mismatch = turns.filter { $0.metrics.tokens.discrepancy != 0 }.count
                            notes("数据完整性","\(turns.count) 轮任务中，\(missingTime) 轮缺少完整耗时，\(approximate) 轮按起止时间推算，\(missingUsage) 轮缺少独立用量。已排除 \(r.inherited) 轮子任务继承的历史。另有 \(r.orphanEnds) 条孤立结束事件，\(r.skipped) 条记录未解析。")
                            if mismatch > 0 {
                                notes("分项差异","有 \(mismatch) 轮的日志总数与输入、输出分项之和不一致。总 Token 沿用原始总数，构成和费用按分项计算。")
                            }
                            if let problem = r.firstError { notes("读取提示",app.privacy ? "部分文件读取失败。请检查日志目录和访问权限。" : problem) }
                        }
                        HStack(spacing:12) {
                            notes("更新方式","前台每 5 秒检查日志变化，有变化时增量刷新。切到后台会停止检查。暂停后仍可用 ⌘R 手动刷新。")
                            RefreshControl(app:app)
                        }
                        notes("本地存储","索引只存统计字段、标识符和路径。置顶仅保存来源与会话标识的哈希值。标题在启动时读取，提问摘要只在打开详情时按需读取。不会上传会话或修改 Codex 日志。")
                        HStack {
                            Button("在访达中显示索引") {
                                NSWorkspace.shared.activateFileViewerSelecting([app.indexer.cache])
                            }.buttonStyle(ControlStyle(compact:true)).disabled(app.report == nil)
                            Spacer()
                            Toggle("隐藏标题、项目和提问摘要",isOn:$app.privacy).toggleStyle(.switch).controlSize(.small).font(.system(size:13))
                        }
                    }
                }
                Panel {
                    VStack(alignment:.leading,spacing:14) {
                        SectionHeading(title:"统计规则")
                        notes("统计范围","主会话包含用户直接发起和独立委派的会话。子任务与后台审查单独统计，选择全部类型会并入它们的用量。没有任务记录的空会话不会出现在列表。")
                        notes("日期与对比","按本地时区将整轮任务归入开始日。上期为紧邻的前一个等长日期范围。跨日会话在所选范围内去重。")
                        notes("执行耗时","按每轮的实际执行时间相加，包含轮内等待，不含两轮之间的空闲。并行任务分别累计，总计可能超过自然时长。「去重用时」将所选轮次的重叠区间合并，跨日轮次保留完整时长。缺少结束记录的任务不计时。")
                        notes("Token","优先使用独立请求的用量。旧版无请求日志时采用累计快照差值。普通输入已扣除缓存读取与写入。1 亿及以上用「亿」显示，悬停或导出 CSV 可查原值。推理 Token 作为输出明细展示，不会再次累加。")
                        notes("缺失数据","表格中的「—」表示没有可用记录，合计只包含有记录的部分。带 * 的费用只包含已有价格的 Token。")
                    }
                }
                Panel {
                    VStack(alignment:.leading,spacing:14) {
                        HStack {
                            SectionHeading(title:"API 等价费用")
                            Pill(text:"美元 / 百万 Token",tint:.teal)
                            Spacer()
                            Link(destination:URL(string:Pricing.source)!) {
                                Label("OpenAI 官方价格",systemImage:"arrow.up.right.square").foregroundStyle(Color.accent)
                            }.font(.system(size:13))
                        }
                        notes("价格基准","按 \(Pricing.effective) 的公开模型费率估算所有历史请求。此值不代表订阅扣费、剩余额度或实际账单，不含工具、图片、语音等额外费用。")
                        notes("档位与缓存","逐请求识别模型与档位，缺少档位时按 Standard。适用模型的输入超过 272,000 Token 时，输入单价为 2 倍，输出为 1.5 倍。缓存写入按 30 分钟档估算。")
                        let names = Set(app.sessions.flatMap(\.turns).flatMap(\.models))
                        let keys = showAll ? Set(Pricing.rates.keys).union(names).sorted().reversed() : names.sorted().reversed()
                        VStack(spacing:0) {
                            ratesRow(["模型（标准档）","普通输入","缓存读取","缓存写入","模型输出"],heading:true)
                            ForEach(Array(keys),id:\.self) { key in
                                if let p = Pricing.rates[Pricing.canonical(key)] {
                                    ratesRow([key,"$"+Fmt.decimal(p.input,digits:4),"$"+Fmt.decimal(p.cached,digits:4),"$"+Fmt.decimal(p.write,digits:4),"$"+Fmt.decimal(p.output,digits:4)])
                                } else { ratesRow([key,"未计价","—","—","—"]) }
                            }
                        }
                        Button(showAll ? "只看已使用的模型" : "显示全部内置价格") { showAll.toggle() }.foregroundStyle(Color.accent)
                    }
                }
                Text("Codex Stats \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.2.0")  ·  本地独立工具").smallText().frame(maxWidth:.infinity)
            }.padding(.horizontal,26).padding(.bottom,25)
        }
    }
    func ratesRow(_ fields: [String], heading: Bool = false) -> some View {
        HStack {
            Text(fields[0]).lineLimit(1).frame(maxWidth:.infinity,alignment:.leading)
            ForEach(1..<fields.count,id:\.self) { i in Text(fields[i]).frame(width:106,alignment:.trailing) }
        }.font(.system(size:13,weight:heading ? .medium : .regular).monospacedDigit())
            .foregroundStyle(heading ? Color.muted : .ink)
            .padding(.horizontal,12).frame(height:32).background(heading ? Color.subtle : .clear)
            .overlay(alignment:.bottom) { Hairline() }
    }
    func item(_ name: String, _ value: String) -> some View {
        VStack(alignment:.leading,spacing:6) {
            Text(name).smallText()
            Text(value).numeric(18,weight:.semibold)
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
    func notes(_ name: String, _ message: String) -> some View {
        HStack(alignment:.firstTextBaseline,spacing:15) {
            Text(name).font(.system(size:13,weight:.medium)).frame(width:85,alignment:.leading)
            Text(message).font(.system(size:13)).lineSpacing(4).foregroundStyle(Color.muted).fixedSize(horizontal:false,vertical:true)
                .textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading)
        }
    }
}

private struct SourceSettings: View {
    @Bindable var app: AppState
    var body: some View {
        Panel {
            VStack(alignment:.leading,spacing:12) {
                HStack(spacing:10) {
                    SectionHeading(title:"日志来源")
                    Pill(text:app.indexer.imported ? "备份目录" : "本机 Codex",tint:.teal)
                    Spacer()
                    if app.indexer.imported {
                        Button("切回本机") { Task { await app.useLocal() } }
                            .buttonStyle(ControlStyle(compact:true)).disabled(app.busy)
                    }
                    Button { app.chooseFolder() } label: { Label("选择日志目录",systemImage:"folder") }
                        .buttonStyle(ControlStyle(selected:true,compact:true)).disabled(app.busy)
                }
                if !app.privacy {
                    Text((app.indexer.root.path as NSString).abbreviatingWithTildeInPath)
                        .font(.system(size:13,design:.monospaced)).foregroundStyle(Color.ink)
                        .textSelection(.enabled).lineLimit(2).truncationMode(.middle)
                }
                Text("查看 Windows 数据时，在 Mac 上选择包含 sessions 或 archived_sessions 的备份目录。可一并放入 session_index.jsonl 补全标题，无需复制账号配置。每个来源独立统计，日期以这台 Mac 的时区显示。")
                    .font(.system(size:13)).lineSpacing(4).foregroundStyle(Color.muted)
                    .fixedSize(horizontal:false,vertical:true)
                if app.switching {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text(app.count > 0 ? "正在读取 \(app.scanned) / \(app.count) 份日志" : "正在检查日志目录…").smallText()
                    }
                } else if let problem = app.selectionError {
                    Label("未切换来源。\(problem)",systemImage:"exclamationmark.circle").smallText(.amber)
                }
            }
        }
    }
}
