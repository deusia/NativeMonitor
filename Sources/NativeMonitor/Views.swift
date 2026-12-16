import SwiftUI
import Charts
import PrivateBackdrop

private let darkMetricColor = Color(red: 0.35, green: 0.75, blue: 1)

private struct AppearanceSettingsKey: EnvironmentKey {
    static let defaultValue = AppearanceSettings()
}
extension EnvironmentValues {
    var monitorAppearance: AppearanceSettings {
        get { self[AppearanceSettingsKey.self] }
        set { self[AppearanceSettingsKey.self] = newValue }
    }
}

private struct AdjustableSurface: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let appearance: SurfaceAppearance
    var body: some View {
        PrivateRegionBackdrop(presented: true, reduceMotion: reduceMotion, diagnostics: nil,
                              appearance: appearance, fadesEdges: false)
            .allowsHitTesting(false)
    }
}

struct GlassButton: ViewModifier {
    @Environment(\.monitorAppearance) private var appearance
    @Environment(\.colorScheme) private var colorScheme
    let reduce: Bool
    var circular = false
    var card = false
    var translucent = false
    @Environment(\.accessibilityReduceTransparency) private var systemReduce
    @ViewBuilder func body(content: Content) -> some View {
        let surface = appearance[card || translucent ? .cards : .controls]
        if !reduce && !systemReduce && surface != SurfaceAppearance() {
            content.buttonStyle(.plain).background {
                AdjustableSurface(appearance: surface)
                    .clipShape(RoundedRectangle(cornerRadius: circular ? 100 : 22))
            }
        } else if #available(macOS 26.0, *), !reduce && !systemReduce {
            if card || translucent {
                content.buttonStyle(.plain).background {
                    RoundedRectangle(cornerRadius: 22).fill(.clear)
                        .glassEffect(Glass.clear.tint(colorScheme == .dark ? .black.opacity(0.18) : nil).interactive(), in: RoundedRectangle(cornerRadius: 22))
                        .opacity(translucent ? 0.65 : 1)
                        .allowsHitTesting(false)
                }
            } else {
                content.buttonStyle(.glass).buttonBorderShape(circular ? .circle : .capsule)
            }
        } else { content.buttonStyle(.bordered) }
    }
}

// 只动画格式化后的数字文本，不把采样动画传给图表、网格或整页布局。
struct NumericReadout: View {
    let text: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).monospacedDigit()
            .contentTransition(.numericText())
            .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: text)
    }
}

struct PrivateRegionBackdrop: NSViewRepresentable {
    let presented: Bool
    let reduceMotion: Bool
    let diagnostics: BackdropDiagnostics?
    var appearance = SurfaceAppearance()
    var fadesEdges = true
    final class Coordinator {
        let id = UUID()
        let diagnostics: BackdropDiagnostics?
        var active = true
        init(_ diagnostics: BackdropDiagnostics?) { self.diagnostics = diagnostics }
    }
    func makeCoordinator() -> Coordinator { Coordinator(diagnostics) }
    static func dismantleNSView(_ view: NMPrivateBackdropView, coordinator: Coordinator) {
        coordinator.active = false
        coordinator.diagnostics?.remove(coordinator.id)
    }
    func makeNSView(context: Context) -> NMPrivateBackdropView { NMPrivateBackdropView(frame: .zero) }
    func updateNSView(_ view: NMPrivateBackdropView, context: Context) {
        view.configure(withBlurRadius: appearance.blur, opacity: 1 - appearance.transparency,
                       dimming: 2 * (1 - appearance.clarity), fadesEdges: fadesEdges)
        view.setPresented(presented, animated: !reduceMotion)
        let coordinator = context.coordinator
        let id = coordinator.id
        DispatchQueue.main.async { [weak view] in
            guard coordinator.active, let view, diagnostics?.reports[id] != view.effectStatus else { return }
            diagnostics?.update(id, view.effectStatus)
        }
    }
}

struct ControlMaterial: ViewModifier {
    @Environment(\.monitorAppearance) private var appearance
    var region: AppearanceRegion = .controls
    @Environment(\.colorScheme) private var colorScheme
    var cornerRadius: CGFloat = 12
    var materialOpacity: Double = 1
    @Environment(\.accessibilityReduceTransparency) private var systemReduce
    let reduce: Bool
    func body(content: Content) -> some View {
        // 切换材质只重建背景，避免调节滑块时关闭内容中的设置弹出框。
        content.background {
            if reduce || systemReduce {
                RoundedRectangle(cornerRadius: cornerRadius).fill(Color(nsColor: .controlBackgroundColor))
            } else if appearance[region] != SurfaceAppearance() {
                AdjustableSurface(appearance: appearance[region])
                    .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
            } else if #available(macOS 26.0, *) {
                RoundedRectangle(cornerRadius: cornerRadius).fill(.clear)
                    .glassEffect(Glass.clear.tint(colorScheme == .dark ? .black.opacity(0.18) : nil), in: RoundedRectangle(cornerRadius: cornerRadius))
                    .opacity(materialOpacity)
            } else {
                RoundedRectangle(cornerRadius: cornerRadius).fill(.regularMaterial)
            }
        }
    }
}
private struct SettingsMenu<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let options: [(Value, String)]
    let reduce: Bool
    private var selectedLabel: String { options.first { $0.0 == selection }?.1 ?? "—" }

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            Menu {
                ForEach(options.indices, id: \.self) { index in
                    let option = options[index]
                    Button { selection = option.0 } label: {
                        if selection == option.0 { Label(option.1, systemImage: "checkmark") }
                        else { Text(option.1) }
                    }
                }
            } label: {
                HStack { Text(selectedLabel); Spacer(minLength: 8); Image(systemName: "chevron.down") }
                    .padding(.horizontal, 12).frame(width: 170, height: 30)
                    .contentShape(Rectangle())
                    .modifier(ControlMaterial(cornerRadius: 15, reduce: reduce))
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            .accessibilityLabel(title).accessibilityValue(selectedLabel)
        }
    }
}
struct MonitorSettings: View {
    @Environment(\.accessibilityReduceTransparency) private var systemReduce
    @ObservedObject var model: MonitorModel
    let close: () -> Void
    @State private var appearanceRegion: AppearanceRegion = .overview
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("设置").font(.headline)
                Spacer()
                Button("完成", action: close).modifier(GlassButton(reduce: model.reduceTransparency))
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    SettingsMenu(title: "外观", selection: $model.theme,
                                 options: Theme.allCases.map { ($0, $0.rawValue) }, reduce: model.reduceTransparency)
                        .accessibilityIdentifier("themePicker")
                    SettingsMenu(title: "历史范围", selection: $model.range,
                                 options: HistoryRange.allCases.map { ($0, $0.label) }, reduce: model.reduceTransparency)
                    SettingsMenu(title: "采样间隔", selection: $model.interval,
                                 options: [1, 2, 5].map { ($0, "\($0) 秒") }, reduce: model.reduceTransparency)
                    SettingsMenu(title: "CPU 口径", selection: $model.cpuScale,
                                 options: CPUScale.allCases.map { ($0, $0.rawValue) }, reduce: model.reduceTransparency)
                    SettingsMenu(title: "主读数小数位", selection: $model.precision,
                                 options: [0, 1, 2].map { ($0, "最多 \($0) 位") }, reduce: model.reduceTransparency)
                    Text("速率自动选择 B/s、KB/s、MB/s 或 GB/s。设置会自动保存。")
                        .font(.caption).foregroundStyle(.secondary)
                    Toggle("固定窗口", isOn: $model.pinWindows).toggleStyle(.switch)
                        .accessibilityIdentifier("pinWindows")
                    Text("关闭时，切换到其他应用会收起窗口；开启后保持显示。")
                        .font(.caption).foregroundStyle(.secondary)
                    Toggle("减少透明度", isOn: $model.reduceTransparency).toggleStyle(.switch)
                    Divider()
                    Text("背景效果").font(.headline)
                    SettingsMenu(title: "调整区域", selection: $appearanceRegion,
                                 options: AppearanceRegion.allCases.map { ($0, $0.rawValue) }, reduce: model.reduceTransparency)
                    VStack(spacing: 12) {
                        appearanceSlider("通透度", value: $model.appearance[appearanceRegion].clarity, range: 0...1)
                        appearanceSlider("透明度", value: $model.appearance[appearanceRegion].transparency, range: 0...1)
                        appearanceSlider("模糊度", value: $model.appearance[appearanceRegion].blur, range: 0...30)
                    }.disabled(model.reduceTransparency || systemReduce)
                    Text("通透度调整底色浓淡，透明度调整背景可见程度，模糊度调整背景模糊半径。文字和图表保持清晰。")
                        .font(.caption).foregroundStyle(.secondary)
                    if model.reduceTransparency || systemReduce {
                        Text("减少透明度已开启，背景效果暂不生效。关闭后恢复自定义效果。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    HStack {
                        Button("恢复本区域") { model.appearance[appearanceRegion] = SurfaceAppearance() }
                        Spacer()
                        Button("恢复全部背景") { model.appearance = AppearanceSettings() }
                    }
                    if !model.reduceTransparency && !systemReduce {
                        BackdropStatus(diagnostics: model.backdropDiagnostics)
                    }
                    Text("设置只影响本应用。").font(.caption).foregroundStyle(.secondary)
                }
            }.frame(maxHeight: 560)
        }.font(.system(size: 12)).padding(18).frame(width: 350)
            .environment(\.monitorAppearance, model.appearance)
    }
    private func appearanceSlider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                NumericReadout(title == "模糊度" ? "\(Int(value.wrappedValue)) pt" : "\(Int(value.wrappedValue * 100))%")
                    .monospacedDigit().foregroundStyle(.secondary)
            }
            Slider(value: value, in: range, step: title == "模糊度" ? 1 : 0.01) { Text("\(appearanceRegion.rawValue)\(title)") }
                .labelsHidden()
                .accessibilityIdentifier("appearance-\(appearanceRegion)-\(title)")
        }
    }
}
// 网络图坐标正负表示方向，刻度仍展示实际速率的绝对值。
func chartAxisReading(_ value: Double, snapshot: Snapshot) -> String {
    let direction = snapshot.metric == .network ? (value < 0 ? "↓ " : value > 0 ? "↑ " : "") : ""
    return direction + ValueFormat.reading(snapshot.metric == .network ? abs(value) : value,
                                         metric: snapshot.metric, precision: snapshot.precision)
}

// 单样本段没有可连接的线，仍用小圆点标记真实采样。
private func singlePointSegments<Point, Segment: Hashable>(_ points: [Point], by segment: KeyPath<Point, Segment>) -> Set<Segment> {
    let counts = points.reduce(into: [Segment: Int]()) { $0[$1[keyPath: segment], default: 0] += 1 }
    return Set(counts.compactMap { $0.value == 1 ? $0.key : nil })
}

struct Trend: View, Equatable {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.range == rhs.range && lhs.mini == rhs.mini && lhs.snapshot.hasSameChart(as: rhs.snapshot)
    }
    @Environment(\.colorScheme) private var colorScheme
    private var chartColor: Color { colorScheme == .dark ? darkMetricColor : .blue }
    let snapshot: Snapshot
    let range: HistoryRange
    var mini = false
    var body: some View {
        let samples = snapshot.metric == .network ? [] : snapshot.samples(range, limit: mini ? 160 : 480)
        let networkPoints = snapshot.metric == .network ? snapshot.seriesSamples(range, limit: mini ? 160 : 480) : []
        let singleSegments = singlePointSegments(samples, by: \.segment)
        let singleNetworkSegments = singlePointSegments(networkPoints, by: \.segment)
        let latest = samples.last
        let latestByName = networkPoints.reduce(into: [String: LinePoint]()) { $0[$1.name] = $1 }
        let plotStart = snapshot.plotStart(range)
        let maximum = snapshot.maximum(range)
        Group {
            if let reason = snapshot.missingReason {
                Text(reason).font(.system(size: mini ? 11 : 13)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 8) {
                Chart {
                    if snapshot.metric == .network {
                        RuleMark(y: .value("零线", 0)).foregroundStyle(.secondary.opacity(0.6))
                        RuleMark(x: .value("起点", plotStart)).foregroundStyle(.secondary.opacity(0.6))
                    }
                // 网络使用独立的接收／发送序列，沿用分段标识以保留缺失断点。
                ForEach(networkPoints) { point in
                    LineMark(x: .value("分钟", point.minute), y: .value("MB/s", point.plotValue(for: .network)), series: .value("连续区间", point.segment))
                        .interpolationMethod(.monotone)
                        .foregroundStyle(DetailSeriesChart.colors[point.name] ?? .gray)
                        .lineStyle(StrokeStyle(lineWidth: mini ? 1.5 : 2))
                    if singleNetworkSegments.contains(point.segment), point.id != latestByName[point.name]?.id {
                        PointMark(x: .value("分钟", point.minute), y: .value("MB/s", point.plotValue(for: .network)))
                            .foregroundStyle(DetailSeriesChart.colors[point.name] ?? .gray).symbolSize(mini ? 7 : 13)
                    }
                }
                if snapshot.metric == .network {
                    ForEach(["接收", "发送"], id: \.self) { name in
                        if let latest = latestByName[name] {
                            PointMark(x: .value("分钟", latest.minute), y: .value("MB/s", latest.plotValue(for: .network)))
                                .foregroundStyle(DetailSeriesChart.colors[name] ?? .gray).symbolSize(mini ? 9 : 24)
                        }
                    }
                }
                ForEach(samples) { sample in
                    AreaMark(x: .value("分钟", sample.minute), y: .value(snapshot.metric.unit, sample.value),
                             series: .value("连续区间", sample.segment), stacking: .unstacked)
                        .interpolationMethod(.monotone)
                        .foregroundStyle(LinearGradient(colors: [chartColor.opacity(colorScheme == .dark ? 0.24 : 0.16), chartColor.opacity(0.025)], startPoint: .top, endPoint: .bottom))
                    LineMark(x: .value("分钟", sample.minute), y: .value(snapshot.metric.unit, sample.value),
                             series: .value("连续区间", sample.segment))
                        .interpolationMethod(.monotone)
                        .foregroundStyle(chartColor).lineStyle(StrokeStyle(lineWidth: mini ? 1.5 : 2))
                    if singleSegments.contains(sample.segment), sample.id != latest?.id {
                        PointMark(x: .value("分钟", sample.minute), y: .value(snapshot.metric.unit, sample.value))
                            .foregroundStyle(chartColor).symbolSize(mini ? 7 : 13)
                    }
                }
                if let latest {
                    PointMark(x: .value("分钟", latest.minute), y: .value(snapshot.metric.unit, latest.value))
                        .foregroundStyle(chartColor.opacity(colorScheme == .dark ? 0.24 : 0.16)).symbolSize(mini ? 45 : 110)
                    PointMark(x: .value("分钟", latest.minute), y: .value(snapshot.metric.unit, latest.value))
                        .foregroundStyle(chartColor).symbolSize(mini ? 9 : 24)
                }
                }
                // 恢复采样时直接绘制新段的首点，避免末端标记滑过缺口。
                .animation(reduceMotion || snapshot.startsNewSegment ? nil : .easeInOut(duration: 0.35),
                           value: snapshot.current?.date)
                .animation(nil, value: range)
                .chartXScale(domain: plotStart...0)
                .chartYScale(domain: (snapshot.metric == .network ? -maximum : 0)...maximum)
                .chartXAxis(.hidden)
                .chartYAxis {
                    if !mini {
                        AxisMarks(position: .leading, values: snapshot.metric == .network ? [-maximum, -maximum / 2, 0, maximum / 2, maximum] : [0, maximum / 2, maximum]) { value in
                            AxisGridLine().foregroundStyle(colorScheme == .dark ? Color.white.opacity(0.22) : Color.secondary.opacity(0.15))
                            AxisValueLabel {
                                if let number = value.as(Double.self) {
                                    NumericReadout(chartAxisReading(number, snapshot: snapshot)).foregroundStyle(.primary)
                                }
                            }
                        }
                    }
                }
                .padding(.vertical, mini ? 0 : 8)
                if snapshot.metric == .network {
                    HStack(spacing: 12) {
                        Label("下载", systemImage: "arrow.down").foregroundStyle(.blue)
                        Label("上传", systemImage: "arrow.up").foregroundStyle(.red)
                    }.font(.system(size: mini ? 9 : 11))
                }
                if !mini {
                    HStack {
                        NumericReadout(plotStart <= -1 ? "−\((-plotStart).formatted(.number.precision(.fractionLength(0...1)))) 分钟" : "−\(Int(-plotStart * 60)) 秒")
                        Spacer()
                        Text("现在")
                    }.font(.system(size: 10)).foregroundStyle(colorScheme == .dark ? .primary : .secondary)
                }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(snapshot.metric.rawValue)，最近 \(range.label)，\(snapshot.missingReason ?? snapshot.reading)\(snapshot.metric == .network ? "，零线上方红线上传，零线下方蓝线下载" : "")")
    }
}
struct DetailSeriesChart: View, Equatable {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.range == rhs.range && lhs.snapshot.hasSameChart(as: rhs.snapshot)
    }
    let snapshot: Snapshot
    let range: HistoryRange
    static let colors: [String: Color] = ["用户": .blue, "系统": .orange, "设备": .blue,
        "渲染器": .purple, "分块器": .orange, "活跃": .blue, "不可换出": .orange,
        "压缩": .purple, "非活跃": .teal, "空闲": .green, "读取": .blue, "写入": .orange, "接收": .blue, "发送": .red]
    var body: some View {
        let points = snapshot.seriesSamples(range, limit: 480)
        let singleSegments = singlePointSegments(points, by: \.segment)
        let latestByName = points.reduce(into: [String: LinePoint]()) { $0[$1.name] = $1 }
        let plotStart = snapshot.plotStart(range)
        let maximum = snapshot.maximum(range)
        let names = latestByName.keys.sorted()
        VStack(alignment: .leading, spacing: 12) {
            Label("分项趋势", systemImage: "chart.xyaxis.line").font(.headline)
            if snapshot.missingReason != nil || points.isEmpty {
                Text(snapshot.missingReason ?? "等待分项样本").foregroundStyle(.secondary).frame(height: 80)
            } else {
                Chart {
                    if snapshot.metric == .network {
                        RuleMark(y: .value("零线", 0)).foregroundStyle(.secondary.opacity(0.6))
                        RuleMark(x: .value("起点", plotStart)).foregroundStyle(.secondary.opacity(0.6))
                    }
                    ForEach(points) { point in
                        let color = Self.colors[point.name] ?? .gray
                        AreaMark(x: .value("时间", point.minute), y: .value(snapshot.metric.unit, point.plotValue(for: snapshot.metric)), series: .value("连续区间", point.segment), stacking: .unstacked)
                            .interpolationMethod(.monotone)
                            .foregroundStyle(LinearGradient(colors: [color.opacity(snapshot.metric == .memory ? 0.10 : 0.18), color.opacity(0.01)], startPoint: .top, endPoint: .bottom))
                        LineMark(x: .value("时间", point.minute), y: .value(snapshot.metric.unit, point.plotValue(for: snapshot.metric)), series: .value("连续区间", point.segment))
                            .interpolationMethod(.monotone)
                            .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                            .foregroundStyle(color)
                        if singleSegments.contains(point.segment), point.id != latestByName[point.name]?.id {
                            PointMark(x: .value("时间", point.minute), y: .value(snapshot.metric.unit, point.plotValue(for: snapshot.metric)))
                                .symbolSize(12).foregroundStyle(color)
                        }
                    }
                    ForEach(names, id: \.self) { name in
                        if let latest = latestByName[name] {
                            PointMark(x: .value("时间", latest.minute), y: .value(snapshot.metric.unit, latest.plotValue(for: snapshot.metric)))
                                .symbolSize(22).foregroundStyle(Self.colors[name] ?? .gray)
                        }
                    }
                }
                .animation(reduceMotion || snapshot.startsNewSegment ? nil : .easeInOut(duration: 0.35),
                           value: snapshot.current?.date)
                .animation(nil, value: range)
                .chartXScale(domain: plotStart...0)
                .chartYScale(domain: (snapshot.metric == .network ? -maximum : 0)...maximum)
                .chartXAxis(.hidden)
                .chartYAxis {
                    AxisMarks(position: .leading, values: snapshot.metric == .network ? [-maximum, -maximum / 2, 0, maximum / 2, maximum] : [0, maximum / 2, maximum]) { value in
                        AxisGridLine()
                        AxisValueLabel {
                            if let number = value.as(Double.self) { NumericReadout(chartAxisReading(number, snapshot: snapshot)) }
                        }
                    }
                }
                .frame(height: 180)
                .accessibilityLabel("\(snapshot.metric.rawValue)分项趋势，包含\(names.joined(separator: "、"))")
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 90), alignment: .leading)], alignment: .leading, spacing: 8) {
                    ForEach(names, id: \.self) { name in
                        Label(name == "接收" ? "下载（接收）" : name == "发送" ? "上传（发送）" : name, systemImage: "circle.fill")
                            .labelStyle(.titleAndIcon)
                            .foregroundStyle(Self.colors[name] ?? .gray)
                    }
                }.font(.caption)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
struct MemorySeriesCharts: View, Equatable {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.range == rhs.range && lhs.reduce == rhs.reduce && lhs.snapshot.hasSameChart(as: rhs.snapshot)
    }
    let snapshot: Snapshot
    let range: HistoryRange
    let reduce: Bool
    private let names = ["活跃", "非活跃", "不可换出", "压缩", "空闲"]
    var body: some View {
        let points = snapshot.seriesSamples(range, limit: 480)
        let singleSegments = singlePointSegments(points, by: \.segment)
        let plotStart = snapshot.plotStart(range)
        VStack(alignment: .leading, spacing: 12) {
            Label("内存分项趋势", systemImage: "chart.xyaxis.line").font(.headline)
            Text("各图纵轴独立缩放，刻度单位为 GB；高度不能直接比较。")
                .font(.caption).foregroundStyle(.secondary)
            if snapshot.missingReason != nil || points.isEmpty {
                Text(snapshot.missingReason ?? "等待分项样本").foregroundStyle(.secondary)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 10)], alignment: .leading, spacing: 10) {
                    ForEach(names, id: \.self) { name in
                        let samples = points.filter { $0.name == name }
                        let latest = samples.last
                        let scale = MemoryTrendScale.domain(samples.map(\.value))
                        let color = DetailSeriesChart.colors[name] ?? .gray
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Label(name, systemImage: "circle.fill").foregroundStyle(color)
                                Spacer()
                                NumericReadout(snapshot.current?.series[name].map { ValueFormat.reading($0, metric: .memory, precision: 2) } ?? "—")
                                    .monospacedDigit()
                            }.font(.caption.weight(.medium))
                            if samples.isEmpty {
                                Text("暂无样本").font(.caption).foregroundStyle(.secondary).frame(height: 90)
                            } else {
                                Chart {
                                    ForEach(samples) { point in
                                        AreaMark(x: .value("时间", point.minute), yStart: .value("下限", scale.lowerBound), yEnd: .value("GB", point.value), series: .value("连续区间", point.segment))
                                            .interpolationMethod(.monotone)
                                            .foregroundStyle(LinearGradient(colors: [color.opacity(0.24), color.opacity(0.01)], startPoint: .top, endPoint: .bottom))
                                        LineMark(x: .value("时间", point.minute), y: .value("GB", point.value), series: .value("连续区间", point.segment))
                                            .interpolationMethod(.monotone)
                                            .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round)).foregroundStyle(color)
                                        if singleSegments.contains(point.segment), point.id != latest?.id {
                                            PointMark(x: .value("时间", point.minute), y: .value("GB", point.value))
                                                .symbolSize(10).foregroundStyle(color)
                                        }
                                    }
                                    if let latest {
                                        PointMark(x: .value("时间", latest.minute), y: .value("GB", latest.value)).symbolSize(20).foregroundStyle(color)
                                    }
                                }
                                .animation(reduceMotion || snapshot.startsNewSegment ? nil : .easeInOut(duration: 0.35),
                                           value: snapshot.current?.date)
                                .animation(nil, value: range)
                                .chartXScale(domain: plotStart...0)
                                .chartYScale(domain: scale)
                                .chartXAxis(.hidden)
                                .chartYAxis {
                                    AxisMarks(position: .leading, values: [scale.lowerBound, scale.upperBound]) { value in
                                        AxisGridLine()
                                        AxisValueLabel {
                                            if let number = value.as(Double.self) {
                                                NumericReadout(number.formatted(.number.precision(.fractionLength(2))))
                                            }
                                        }
                                    }
                                }
                                .frame(height: 90)
                                .accessibilityLabel("\(name)内存趋势，当前\(snapshot.current?.series[name].map { ValueFormat.reading($0, metric: .memory, precision: 2) } ?? "暂无数据")，刻度\(scale.lowerBound.formatted(.number.precision(.fractionLength(2))))至\(scale.upperBound.formatted(.number.precision(.fractionLength(2)))) GB")
                            }
                        }.padding(12).modifier(ControlMaterial(region: .cards, cornerRadius: 16, reduce: reduce))
                    }
                }
            }
        }
    }
}
struct RangePicker: View {
    @Environment(\.monitorAppearance) private var appearance
    @ObservedObject var model: MonitorModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var systemReduce
    private let quickRanges: [HistoryRange] = [.short, .long]
    var body: some View {
        HStack(spacing: 8) {
            if !quickRanges.contains(model.range) {
                Text(model.range.label).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: true, vertical: false)
                    .accessibilityLabel("当前历史范围：\(model.range.label)")
            }
            Group {
                if #available(macOS 26.0, *), !model.reduceTransparency && !systemReduce {
                    ZStack(alignment: .leading) {
                        if let index = quickRanges.firstIndex(of: model.range) {
                            Group {
                                if appearance[.controls] == SurfaceAppearance() {
                                    RoundedRectangle(cornerRadius: 12).fill(.clear)
                                        .glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: 12))
                                } else {
                                    AdjustableSurface(appearance: appearance[.controls])
                                        .clipShape(RoundedRectangle(cornerRadius: 12))
                                }
                            }
                                .frame(width: 84, height: 28)
                                .offset(x: CGFloat(index) * 84)
                                .allowsHitTesting(false)
                        }
                        HStack(spacing: 0) {
                            ForEach(quickRanges) { range in
                                Button {
                                    withAnimation(reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.8)) {
                                        model.range = range
                                    }
                                } label: {
                                    Text(range.label).frame(maxWidth: .infinity).frame(height: 28)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityAddTraits(model.range == range ? .isSelected : [])
                            }
                        }
                    }
                } else {
                    Picker("历史范围", selection: Binding<HistoryRange?>(
                        get: { quickRanges.contains(model.range) ? model.range : nil },
                        set: { if let range = $0 { model.range = range } }
                    )) {
                        ForEach(quickRanges) { Text($0.label).tag(Optional.some($0)) }
                    }.pickerStyle(.segmented).labelsHidden()
                }
            }.frame(width: 168)
        }.accessibilityIdentifier("rangePicker")
    }
}

private struct GlassReveal: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let presented: Bool
    let delay: Double
    func body(content: Content) -> some View {
        content
            .opacity(presented ? 1 : 0)
            .scaleEffect(reduceMotion || presented ? 1 : 0.96)
            .offset(y: reduceMotion || presented ? 0 : 8)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.26).delay(delay), value: presented)
            .allowsHitTesting(presented)
    }
}
struct Overview: View {
    @Environment(\.accessibilityReduceTransparency) private var systemReduce
    @ObservedObject var model: MonitorModel
    @State private var showSettings = false
    let open: (Metric) -> Void
    let close: () -> Void
    let quit: () -> Void
    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text("性能概览").font(.headline)
                Spacer()
                Button { showSettings.toggle() } label: { Image(systemName: "slider.horizontal.3") }
                    .modifier(GlassButton(reduce: model.reduceTransparency, circular: true))
                    .accessibilityLabel("概览设置")
                    .popover(isPresented: $showSettings) {
                        MonitorSettings(model: model, close: { showSettings = false })
                    }
                Button(action: close) { Image(systemName: "xmark") }
                    .modifier(GlassButton(reduce: model.reduceTransparency, circular: true))
                    .accessibilityLabel("关闭概览")
            }.padding(10).modifier(ControlMaterial(cornerRadius: 22, reduce: model.reduceTransparency))
                .modifier(GlassReveal(presented: model.overviewPresented, delay: 0))
            HStack { Text("资源状态").font(.caption); Spacer(); RangePicker(model: model) }
                .padding(8).modifier(ControlMaterial(cornerRadius: 22, reduce: model.reduceTransparency))
                .modifier(GlassReveal(presented: model.overviewPresented, delay: 0.025))
            Grid(horizontalSpacing: 12, verticalSpacing: 12) {
                GridRow { metricCard(.cpu); metricCard(.gpu) }
                GridRow { metricCard(.memory); metricCard(.disk) }
                metricCard(.network).gridCellColumns(2)
            }
            HStack {
                Button("退出", action: quit).buttonStyle(.link)
                Spacer()
                Button("打开详情窗口") { open(model.metric) }
                    .modifier(GlassButton(reduce: model.reduceTransparency)).keyboardShortcut("1", modifiers: .command)
            }.modifier(GlassReveal(presented: model.overviewPresented, delay: 0.14))
        }.padding([.horizontal, .bottom], 16).padding(.top, 4).frame(width: 440)
            .modifier(WindowGlass(reduce: model.reduceTransparency || systemReduce, presented: model.overviewPresented, topPadding: 16, diagnostics: model.backdropDiagnostics, appearance: model.appearance[.overview]))
            .environment(\.monitorAppearance, model.appearance)
            .onExitCommand(perform: close)
    }
    private func metricCard(_ metric: Metric) -> some View {
        let snapshot = model.snapshot(metric)
        return Button { open(metric) } label: {
            VStack(alignment: .leading, spacing: 6) {
                Label(metric.rawValue, systemImage: metric.symbol).font(.system(size: 12, weight: .medium))
                HStack(alignment: .firstTextBaseline) {
                    NumericReadout(snapshot.number).font(.system(size: 25, weight: .medium, design: .rounded)).monospacedDigit()
                    if snapshot.value != nil { Text(snapshot.unit).font(.caption) }
                    Spacer(minLength: 0)
                }
                Text(snapshot.status).font(.system(size: 11)).lineLimit(2)
                Trend(snapshot: snapshot, range: model.range, mini: true).equatable().frame(height: metric == .network ? 65 : 25)
            }.padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(RoundedRectangle(cornerRadius: 22))
        }.modifier(GlassButton(reduce: model.reduceTransparency, card: true))
            .modifier(GlassReveal(presented: model.overviewPresented, delay: 0.04 + Double(Metric.allCases.firstIndex(of: metric) ?? 0) * 0.02))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("查看\(metric.rawValue)详情，\(snapshot.reading)")
            .accessibilityIdentifier("overview-\(metric.id)")
            .accessibilityAddTraits(.isButton)
    }
}
struct WindowGlass: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let reduce: Bool
    var presented = true
    var topPadding: CGFloat = 32
    var diagnostics: BackdropDiagnostics? = nil
    var appearance = SurfaceAppearance()
    func body(content: Content) -> some View {
        // 整窗只做背景模糊，避免大块玻璃透镜产生矩形明暗边界。
        content.padding([.horizontal, .bottom], 32).padding(.top, topPadding)
            .background {
                if reduce {
                    Color(nsColor: .windowBackgroundColor)
                } else {
                    PrivateRegionBackdrop(presented: presented, reduceMotion: reduceMotion, diagnostics: diagnostics, appearance: appearance).allowsHitTesting(false)
                }
            }
    }
}
// 一次只保留一页前景；快速切换由 .task(id:) 取消旧任务，背景不参与过渡。
@MainActor final class MetricPageTransition: ObservableObject {
    @Published private(set) var metric: Metric
    @Published private(set) var visible = true
    init(metric: Metric) { self.metric = metric }
    func show(_ target: Metric, animated: Bool) async {
        guard !Task.isCancelled else { return }
        guard animated, metric != target else {
            metric = target
            withAnimation(animated ? .easeOut(duration: 0.16) : nil) { visible = true }
            return
        }
        withAnimation(.easeOut(duration: 0.09)) { visible = false }
        do { try await Task.sleep(for: .milliseconds(90)) }
        catch { return }
        guard !Task.isCancelled else { return }
        metric = target
        withAnimation(.easeOut(duration: 0.16)) { visible = true }
    }
}

struct Details: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var systemReduce
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var model: MonitorModel
    private var metricColor: Color { colorScheme == .dark ? darkMetricColor : .accentColor }
    @StateObject private var pageTransition: MetricPageTransition
    @State private var sidebarVisible = true
    @State private var showSettings = false
    @State private var expandedClusters: Set<Int> = []
    let showOverview: () -> Void
    let close: () -> Void

    init(model: MonitorModel, showOverview: @escaping () -> Void, close: @escaping () -> Void) {
        self.model = model
        self.showOverview = showOverview
        self.close = close
        _pageTransition = StateObject(wrappedValue: MetricPageTransition(metric: model.metric))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            // 系统窗口按钮已隐藏，操作区直接与内容对齐，不沿用原生工具栏的窗口按钮留白。
            HStack(spacing: 8) {
                sidebarToggle
                toolbarActions
                Color.clear
                    .frame(height: 36).frame(maxWidth: .infinity)
                    .overlay { WindowDragArea() }
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 10)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("窗口工具栏")
            HStack(alignment: .top, spacing: 12) {
            if sidebarVisible {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("本机资源").font(.caption.weight(.medium)).foregroundStyle(.primary)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .modifier(ControlMaterial(reduce: model.reduceTransparency))
                        .modifier(GlassReveal(presented: model.detailsPresented, delay: 0))
                    ForEach(Array(Metric.allCases.enumerated()), id: \.element.id) { index, metric in
                        Button { selectMetric(metric) } label: {
                            HStack {
                                Label(metric.rawValue, systemImage: metric.symbol)
                                Spacer(minLength: 4)
                                Image(systemName: "checkmark").opacity(model.metric == metric ? 1 : 0)
                            }
                                .font(.system(size: 14, weight: model.metric == metric ? .semibold : .regular))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 12).padding(.vertical, 10)
                                .contentShape(Rectangle())
                                .foregroundStyle(model.metric == metric ? metricColor : Color.primary)
                        }.modifier(GlassButton(reduce: model.reduceTransparency, translucent: true))
                            .modifier(GlassReveal(presented: model.detailsPresented, delay: 0.025 + Double(index) * 0.02))
                            .overlay {
                                if !reduceMotion {
                                    Capsule().strokeBorder(metricColor.opacity(0.7), lineWidth: 1.5)
                                        .shadow(color: metricColor.opacity(0.45), radius: 5)
                                        .phaseAnimator([0.0, 1.0, 0.0], trigger: model.metric) { glow, phase in
                                            glow.opacity(model.metric == metric && model.detailsPresented ? phase : 0)
                                                .scaleEffect(1 + phase * 0.025)
                                        } animation: { phase in
                                            .easeOut(duration: phase == 1 ? 0.12 : 0.28)
                                        }
                                        .allowsHitTesting(false).accessibilityHidden(true)
                                }
                            }
                            .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: model.metric)
                            .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: [.command, .option])
                            .help("切换到\(metric.rawValue) · ⌥⌘\(index + 1)")
                            .accessibilityLabel("切换到\(metric.rawValue)")
                            .accessibilityAddTraits(model.metric == metric ? .isSelected : [])
                    }
                    Spacer()
                }.padding(.horizontal, 10).padding(.top, 14)
            }
            .frame(width: 190).frame(maxHeight: .infinity)
            }
            ScrollView {
                // 屏幕外的图表不提前布局，避免它们与滚动同时争抢主线程。
                LazyVStack(alignment: .leading, spacing: 24) {
                    if pageTransition.metric == .sensors {
                        sensorPage
                    } else {
                    hero
                    Trend(snapshot: model.snapshot(pageTransition.metric), range: model.range).equatable()
                        .frame(height: 180)
                    facts
                    if pageTransition.metric == .cpu { cpuCores }
                    if pageTransition.metric == .gpu { gpuAcceleration }
                    if pageTransition.metric == .memory {
                        MemorySeriesCharts(snapshot: model.snapshot(.memory), range: model.range, reduce: model.reduceTransparency).equatable()
                    } else if pageTransition.metric != .network {
                        // 网络主图已展示完整上下行，避免再绘制内容相同的分项图。
                        DetailSeriesChart(snapshot: model.snapshot(pageTransition.metric), range: model.range).equatable()
                    }
                    Divider()
                    comparison
                    Divider()
                    breakdown
                    DisclosureGroup("口径说明") {
                        Text(model.snapshot(pageTransition.metric).note)
                            .font(.callout).foregroundStyle(.primary)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
                        Text("图表显示本次运行的数据，最多保留 24 小时。")
                            .font(.caption).foregroundStyle(.primary)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 5)
                    }.font(.caption).foregroundStyle(.primary)
                    }
                }.padding(28).frame(maxWidth: 1000, alignment: .leading).frame(maxWidth: .infinity)
            }
            // 切换指标时重置滚动位置；采样、范围和主题更新保留当前页面状态。
            .id(pageTransition.metric)
            .opacity(pageTransition.visible ? 1 : 0)
            .offset(y: reduceMotion || pageTransition.visible ? 0 : 6)
            .allowsHitTesting(pageTransition.visible)
            .modifier(ControlMaterial(region: .cards, cornerRadius: 24, materialOpacity: 0.65, reduce: model.reduceTransparency))
            .modifier(GlassReveal(presented: model.detailsPresented, delay: 0.04))
            }
        }

        .padding(10)
        .frame(minWidth: 640, minHeight: 520)
        .modifier(WindowGlass(reduce: model.reduceTransparency || systemReduce, presented: model.detailsPresented, topPadding: 12, diagnostics: model.backdropDiagnostics, appearance: model.appearance[.details]))
        .ignoresSafeArea(.container, edges: .top)
        .environment(\.monitorAppearance, model.appearance)
        .task(id: model.metric) {
            await pageTransition.show(model.metric, animated: !reduceMotion && model.detailsPresented)
        }
        .onExitCommand(perform: close)
    }

    private var sidebarToggle: some View {
        Button {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
                sidebarVisible.toggle()
            }
        } label: {
            Image(systemName: "sidebar.left").font(.system(size: 16)).frame(width: 28, height: 28)
        }
        .modifier(GlassButton(reduce: model.reduceTransparency, circular: true))
        .help(sidebarVisible ? "收起侧栏" : "展开侧栏")
        .accessibilityLabel(sidebarVisible ? "收起侧栏" : "展开侧栏")
        .accessibilityIdentifier("sidebarToggle")
        .keyboardShortcut("s", modifiers: [.command, .control])
    }

    private var toolbarActions: some View {
        Group {
            Button(action: showOverview) {
                Image(systemName: "menubar.rectangle").font(.system(size: 16)).frame(width: 28, height: 28)
            }
            .modifier(GlassButton(reduce: model.reduceTransparency, circular: true))
            .help("显示紧凑概览").accessibilityLabel("显示概览")
            Button { showSettings.toggle() } label: {
                Image(systemName: "slider.horizontal.3").font(.system(size: 16)).frame(width: 28, height: 28)
            }
            .modifier(GlassButton(reduce: model.reduceTransparency, circular: true))
            .help("监控设置").accessibilityLabel("设置")
            .popover(isPresented: $showSettings) {
                MonitorSettings(model: model, close: { showSettings = false })
            }
            Button(action: close) {
                Image(systemName: "xmark").font(.system(size: 16)).frame(width: 28, height: 28)
            }
            .modifier(GlassButton(reduce: model.reduceTransparency, circular: true))
            .help("关闭详情").accessibilityLabel("关闭详情")
        }
    }

    private func selectMetric(_ metric: Metric) {
        guard model.metric != metric else { return }
        model.metric = metric
    }

    private var sensorPage: some View {
        let fans = model.sensors.filter { $0.unit == "rpm" }
        let groups = SensorReading.temperatureGroups(model.sensors)
        let temperatureCount = groups.reduce(0) { $0 + $1.readings.count }
        let cpuAverage = SensorReading.temperatureAverage(model.sensors, chip: SensorReading.chipName, gpu: false)
        let gpuAverage = SensorReading.temperatureAverage(model.sensors, chip: SensorReading.chipName, gpu: true)
        return VStack(alignment: .leading, spacing: 20) {
            Label("传感器", systemImage: "thermometer.medium").font(.system(size: 22, weight: .semibold))
            if !model.sensorStatus.isEmpty { Text(model.sensorStatus).font(.callout).foregroundStyle(.secondary) }
            if !model.sensors.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Label("风扇转速", systemImage: "fanblades").font(.headline)
                    if fans.isEmpty {
                        Text("未发现可读取的风扇转速").font(.callout).foregroundStyle(.secondary)
                    } else {
                        ForEach(fans) { sensor in sensorRow(sensor) }
                    }
                }
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    Label("局部平均温度", systemImage: "thermometer.medium").font(.headline)
                    ForEach([false, true], id: \.self) { gpu in
                        if let average = gpu ? gpuAverage : cpuAverage {
                            HStack {
                                NumericReadout("\(gpu ? "GPU" : "CPU") · \(average.count) 个测点")
                                Spacer()
                                NumericReadout("\(ValueFormat.number(average.value, precision: model.precision)) °C").monospacedDigit()
                            }.font(.callout)
                        }
                    }
                    if cpuAverage == nil && gpuAverage == nil {
                        Text("当前机型没有可用的已识别测点").font(.callout).foregroundStyle(.secondary)
                    }
                    Text("参考 Stats 的 M5 系列测点映射，按可用读数等权平均；不是整机或最高温度。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Divider()
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("按系统键名前缀分组；测点名称为第三方参考，并非 Apple 官方定义。核心簇测点不一定对应单个核心；附近测点不一定是部件内部温度。")
                            .font(.caption).foregroundStyle(.secondary)
                        if groups.isEmpty { Text("未发现可读取的温度传感器").font(.callout).foregroundStyle(.secondary) }
                        ForEach(groups, id: \.key) { group in
                            DisclosureGroup {
                                LazyVStack(alignment: .leading, spacing: 10) {
                                    ForEach(group.readings) { sensor in sensorRow(sensor) }
                                }.padding(.top, 10)
                            } label: {
                                NumericReadout("\(group.key) 系列 · \(group.readings.count) 项")
                            }
                        }
                    }.padding(.top, 12)
                } label: {
                    NumericReadout("温度传感器 · \(temperatureCount) 项")
                }.font(.headline)
            }
            Text("数据来自 AppleSMC 私有接口，键名和可用项目因设备及系统版本而异；无风扇设备可能没有转速读数。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
    private func sensorRow(_ sensor: SensorReading) -> some View {
        HStack {
            Text(sensor.displayName)
            Spacer()
            NumericReadout("\(ValueFormat.number(sensor.value, precision: model.precision)) \(sensor.unit)").monospacedDigit()
        }.font(.callout)
    }
    private var hero: some View {
        let snapshot = model.snapshot(pageTransition.metric)
        return VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .center) {
                Label(pageTransition.metric.rawValue, systemImage: pageTransition.metric.symbol).font(.system(size: 22, weight: .semibold))
                Spacer(minLength: 12)
                RangePicker(model: model)
            }
            HStack(alignment: .bottom) {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    NumericReadout(snapshot.number).font(.system(size: 48, weight: .light, design: .rounded)).monospacedDigit()
                    if snapshot.value != nil { Text(snapshot.unit).font(.title3).foregroundStyle(.primary) }
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 5) {
                    Text(snapshot.status).font(.callout)
                    Text("最多 \(model.range.label)").font(.caption2).foregroundStyle(.primary)
                }.padding(.bottom, 5)
            }
        }
    }
    private var facts: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 10)], alignment: .leading, spacing: 10) {
            ForEach(model.snapshot(pageTransition.metric).facts) { fact in
                VStack(alignment: .leading, spacing: 7) {
                    Text(fact.label).font(.caption).foregroundStyle(.primary)
                    NumericReadout(fact.value).font(.system(size: 17, weight: .medium)).monospacedDigit()
                }.padding(12).frame(maxWidth: .infinity, minHeight: 72, alignment: .leading)
                    .modifier(ControlMaterial(region: .cards, cornerRadius: 16, reduce: model.reduceTransparency))
            }
        }
    }
    private var cpuCores: some View {
        let cores = model.snapshot(.cpu).current?.cores ?? []
        return VStack(alignment: .leading, spacing: 12) {
            Label("CPU 核心簇", systemImage: "square.grid.3x3.fill").font(.headline)
            if cores.isEmpty { Text("等待核心采样").foregroundStyle(.secondary) }
            if let clusters = model.coreClusters, !cores.isEmpty {
                ForEach(clusters) { cluster in
                    let kind = cluster.indices.first.flatMap { index in model.coreLabels.flatMap { index < $0.count ? $0[index] : nil } }
                    let sameKind = kind != nil && cluster.indices.allSatisfy { model.coreLabels?[$0] == kind }
                    let total = cluster.total(cores)
                    DisclosureGroup(isExpanded: Binding(get: { expandedClusters.contains(cluster.id) }, set: { expanded in
                        if expanded { expandedClusters.insert(cluster.id) } else { expandedClusters.remove(cluster.id) }
                    })) {
                        coreGrid(cluster.indices, cores: cores).padding(.top, 12)
                    } label: {
                        HStack {
                            Text("\(sameKind ? kind! + " · " : "")簇 \(cluster.id)")
                                .font(.subheadline.weight(.medium))
                            Spacer(minLength: 8)
                            NumericReadout("\(cluster.indices.count) 核 · 总量 \(total.map { ValueFormat.number($0, precision: 1) + "%" } ?? "—") / \(cluster.indices.count * 100)% · 平均 \(total.map { ValueFormat.number($0 / Double(cluster.indices.count), precision: 1) + "%" } ?? "—")")
                                .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                                .lineLimit(1).minimumScaleFactor(0.8)
                        }.padding(.vertical, 4)
                    }
                    if cluster.id != clusters.last?.id { Divider() }
                }
            } else if !cores.isEmpty {
                Text("无法读取核心簇拓扑，显示全部逻辑核心。")
                    .font(.caption).foregroundStyle(.secondary)
                coreGrid(Array(cores.indices), cores: cores)
            }
        }
    }
    private func coreGrid(_ indices: [Int], cores: [Double?]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 10)], spacing: 10) {
            ForEach(indices, id: \.self) { index in
                let value = cores[index]
                let kind = model.coreLabels.flatMap { index < $0.count ? $0[index] : nil }
                let color: Color = kind == "超能核" ? Color(red: 0.78, green: 0.47, blue: 0.98) : kind == "性能核" ? Color(red: 0.48, green: 0.32, blue: 0.9) : kind == "能效核" ? .teal : metricColor
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("\(kind ?? "核心") \(index + 1)").lineLimit(1).minimumScaleFactor(0.8)
                        Spacer(minLength: 4)
                        NumericReadout(value.map { "\($0.formatted(.number.precision(.fractionLength(1))))%" } ?? "—").monospacedDigit().fixedSize()
                    }
                    ProgressView(value: value ?? 0, total: 100).tint(color)
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.35), value: value)
                }.font(.caption).padding(10).frame(maxWidth: .infinity, minHeight: 64).modifier(ControlMaterial(region: .cards, reduce: model.reduceTransparency))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(kind ?? "核心") \(index + 1)，\(value.map { "\($0.formatted(.number.precision(.fractionLength(1))))%" } ?? "暂无数据")")
            }
        }
    }
    private var gpuAcceleration: some View {
        let capabilities = GPUReader.capabilities
        return VStack(alignment: .leading, spacing: 12) {
            Label("AI 与图形能力", systemImage: "brain.head.profile").font(.headline)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 180), spacing: 10)], alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 6) {
                    Label("GPU Neural Accelerator", systemImage: "cpu")
                    Text(capabilities.supportsNeuralAccelerator == true ? "支持 · 每个 GPU 核心内置" : "未确认硬件支持")
                    Text("独立利用率：暂不可读取").foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, minHeight: 72, alignment: .leading).padding(12)
                    .modifier(ControlMaterial(region: .cards, cornerRadius: 16, reduce: model.reduceTransparency))
                VStack(alignment: .leading, spacing: 6) {
                    Label("Apple Neural Engine", systemImage: "brain")
                    Text("独立神经网络引擎")
                    NumericReadout(model.snapshot(.gpu).current?.anePower.map { "平均功耗：\(ValueFormat.number($0, precision: 2)) W" } ?? "平均功耗：暂不可用")
                    Text("利用率：暂不可读取").foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, minHeight: 72, alignment: .leading).padding(12)
                    .modifier(ControlMaterial(region: .cards, cornerRadius: 16, reduce: model.reduceTransparency))
            }.font(.caption)
            HStack {
                Text("GPU 核心数")
                Spacer()
                NumericReadout(capabilities.coreCount.map { "\($0)" } ?? "—").monospacedDigit()
                Text("· 光线追踪")
                Text(capabilities.supportsRayTracing.map { $0 ? "支持" : "不支持" } ?? "未知")
            }.font(.caption).foregroundStyle(.secondary)
        }
    }
    private var comparison: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack { Text("趋势对照").font(.system(size: 13, weight: .medium)); Spacer(); Text("不同单位").font(.caption).foregroundStyle(.primary) }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 108), spacing: 8)], spacing: 8) {
                ForEach(Metric.allCases.filter { $0 != .sensors }) { metric in
                    let snapshot = model.snapshot(metric)
                    Button { selectMetric(metric) } label: {
                        VStack(alignment: .leading, spacing: 9) {
                            Text(metric.rawValue).font(.caption).foregroundStyle(.primary)
                            NumericReadout(snapshot.reading).font(.system(size: 14, weight: .medium)).monospacedDigit()
                            Trend(snapshot: snapshot, range: model.range, mini: true).equatable().frame(height: metric == .network ? 65 : 25)
                        }.padding(11).frame(maxWidth: .infinity, alignment: .leading)
                            .background(model.metric == metric ? metricColor.opacity(0.09) : .clear, in: RoundedRectangle(cornerRadius: 12))
                    }.buttonStyle(.plain).accessibilityLabel("对照\(metric.rawValue)，\(snapshot.reading)")
                        .accessibilityAddTraits(model.metric == metric ? .isSelected : [])
                }
            }
        }
    }
    private var breakdown: some View {
        let snapshot = model.snapshot(pageTransition.metric)
        let rows = snapshot.rows
        return VStack(alignment: .leading, spacing: 12) {
            Text("细分信息")
                .font(.system(size: 13, weight: .medium))
            if rows.isEmpty {
                Text(snapshot.missingReason ?? "暂无数据").font(.callout).foregroundStyle(.primary)
            } else {
                ForEach(rows) { row in
                    HStack { Text(row.label).foregroundStyle(.primary); Spacer(); NumericReadout(row.value).monospacedDigit() }.font(.callout)
                }
            }
        }
    }
}
