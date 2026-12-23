import SwiftUI

/// Settings > Developer > Monitor: a task manager for the iPhone and the apps open in XLauncher.
struct MonitorView: View {
    @State private var monitor = Monitor()

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                device
                processor
                memory
                battery
                network
                apps
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .background(Backdrop())
        .navigationTitle("Monitor")
        .task {
            while !Task.isCancelled {
                if Switcher.shared.showsLauncher { monitor.read() } // an app can open over this screen
                try? await Task.sleep(for: .seconds(1))
            }
        }
        .task {
            while !Task.isCancelled {
                if Switcher.shared.showsLauncher { await monitor.readBattery() }
                try? await Task.sleep(for: .seconds(10))
            }
        }
    }

    private var device: some View {
        HStack(spacing: 14) {
            Image(systemName: "iphone").font(.system(size: 34, weight: .light)).foregroundStyle(.tint).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(Monitor.model).font(.headline)
                Text([Monitor.chip, "iOS \(UIDevice.current.systemVersion)"].compactMap { $0 }.joined(separator: " · ")).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(Duration.seconds(ProcessInfo.processInfo.systemUptime), format: .units(allowed: [.days, .hours, .minutes], width: .narrow, maximumUnitCount: 2)).font(.headline.monospacedDigit())
                Text("awake").font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .card()
    }

    private var processor: some View {
        VStack(alignment: .leading, spacing: 14) {
            CardTitle("CPU", symbol: "cpu", color: .blue, value: (monitor.processor.last ?? 0).formatted(.percent.precision(.fractionLength(0))))
            Graph(values: monitor.processor, top: 1, color: .blue).frame(height: 64)
            HStack(spacing: 8) {
                ForEach(monitor.cores.indices, id: \.self) { core in
                    VStack(spacing: 5) {
                        Bar(parts: [(monitor.cores[core], .blue)]).frame(height: 6)
                        Text("\(core + 1)").font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    .accessibilityElement()
                    .accessibilityLabel("Core \(core + 1)")
                    .accessibilityValue(monitor.cores[core].formatted(.percent.precision(.fractionLength(0))))
                }
            }
        }
        .card()
    }

    private var memory: some View {
        let use = monitor.memory, total = max(1, use.apps + use.system + use.compressed + use.free)
        return VStack(alignment: .leading, spacing: 14) {
            CardTitle("Memory", symbol: "memorychip", color: .green, value: Self.size(total - use.free), detail: "of \(Self.size(total))")
            Bar(parts: [(use.apps / total, .green), (use.system / total, .orange), (use.compressed / total, .purple)]).frame(height: 10)
            HStack {
                Legend("Apps", Self.size(use.apps), .green)
                Spacer()
                Legend("System", Self.size(use.system), .orange)
                Spacer()
                Legend("Compressed", Self.size(use.compressed), .purple)
            }
        }
        .card()
    }

    private var battery: some View {
        let heat: (String, Color) = switch monitor.heat {
        case .nominal: ("Normal", .green)
        case .fair: ("Warm", .yellow)
        case .serious: ("Hot", .orange)
        case .critical: ("Too hot", .red)
        @unknown default: ("Unknown", .secondary)
        }
        return VStack(alignment: .leading, spacing: 14) {
            CardTitle("Battery and heat", symbol: monitor.isCharging ? "battery.100percent.bolt" : "battery.75percent", color: .teal, value: "\(monitor.battery?.CurrentCapacity ?? monitor.level)%") // iOS rounds an app's number to 5%
            LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], alignment: .leading, spacing: 12) {
                Fact("Temperature", heat.0, heat.1)
                if let details = monitor.battery {
                    if let load = details.SystemLoad { Fact("Using now", (Double(load) / 1000).formatted(.number.precision(.fractionLength(1))) + " W") }
                    if let health = details.health { Fact("Battery health", "\(health)%") }
                    if let cycles = details.CycleCount { Fact("Charge cycles", "\(cycles)") }
                }
            }
            if let problem = monitor.batteryProblem { Text(problem).font(.footnote).foregroundStyle(.secondary) }
        }
        .card()
    }

    private var network: some View {
        let top = max(50_000, (monitor.down + monitor.up).max() ?? 0)
        return VStack(alignment: .leading, spacing: 14) {
            CardTitle("Network and storage", symbol: "network", color: .indigo)
            HStack(spacing: 16) {
                traffic("Download", "arrow.down", monitor.down, top, .cyan)
                traffic("Upload", "arrow.up", monitor.up, top, .pink)
            }
            if monitor.storage.total > 0 {
                Bar(parts: [(monitor.storage.used / monitor.storage.total, .indigo)]).frame(height: 10)
                Text("\(Self.disk(monitor.storage.used)) used of \(Self.disk(monitor.storage.total))").font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
        .card()
    }

    private func traffic(_ name: String, _ symbol: String, _ values: [Double], _ top: Double, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(Self.disk(values.last ?? 0) + "/s", systemImage: symbol).font(.subheadline.weight(.semibold).monospacedDigit()).foregroundStyle(color)
                .lineLimit(1).minimumScaleFactor(0.7).accessibilityLabel(name)
            Graph(values: values, top: top, color: color).frame(height: 40)
        }
    }

    private var apps: some View {
        VStack(alignment: .leading, spacing: 14) {
            CardTitle("Apps", symbol: "square.grid.2x2.fill", color: .orange)
            ForEach(monitor.rows) { row in
                HStack(spacing: 12) {
                    Image(uiImage: row.icon.flatMap { UIImage(contentsOfFile: $0.path) } ?? UIImage(systemName: "app.fill")!).resizable()
                        .frame(width: 32, height: 32).clipShape(.rect(cornerRadius: 8)).accessibilityHidden(true)
                    Text(row.name).lineLimit(1)
                    Spacer()
                    if let usage = row.usage {
                        Text("\((usage.processor / 100).formatted(.percent.precision(.fractionLength(0)))) CPU").foregroundStyle(.secondary)
                        Text("\(usage.memory) MB").frame(minWidth: 68, alignment: .trailing)
                    } else {
                        Text("No data").foregroundStyle(.secondary)
                    }
                }
                .font(.subheadline.monospacedDigit())
                .accessibilityElement(children: .combine)
            }
            Text("XLauncher and the apps open in it; iOS hides all others. CPU here is of one core.").font(.footnote).foregroundStyle(.secondary)
        }
        .card()
    }

    /// Memory in gigabytes of 1024, like the size Apple gives a phone.
    private static func size(_ bytes: Double) -> String { (bytes / 1_073_741_824).formatted(.number.precision(.fractionLength(1))) + " GB" }
    private static func disk(_ bytes: Double) -> String { Int64(bytes).formatted(.byteCount(style: .file, spellsOutZero: false)) }
}

private struct CardTitle: View {
    let name: String, symbol: String, color: Color, value: String?, detail: String?

    init(_ name: String, symbol: String, color: Color, value: String? = nil, detail: String? = nil) {
        (self.name, self.symbol, self.color, self.value, self.detail) = (name, symbol, color, value, detail)
    }

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            SymbolTile(symbol: symbol, color: color)
            Text(name).font(.headline)
            Spacer()
            if let value { Text(value).font(.title2.bold().monospacedDigit()).contentTransition(.numericText()) }
            if let detail { Text(detail).font(.subheadline).foregroundStyle(.secondary) }
        }
        .accessibilityElement(children: .combine)
    }
}

/// The last minute, newest at the right.
private struct Graph: View {
    let values: [Double]
    let top: Double
    let color: Color

    var body: some View {
        GeometryReader { area in
            let points = values.enumerated().map { index, value in
                CGPoint(x: area.size.width * (1 - CGFloat(values.count - 1 - index) / CGFloat(Monitor.seconds - 1)),
                        y: area.size.height * (1 - min(1, max(0, value / top))))
            }
            if let first = points.first, let last = points.last, points.count > 1 {
                let line = Path { $0.addLines(points) }
                Path { path in
                    path.addPath(line)
                    path.addLine(to: CGPoint(x: last.x, y: area.size.height))
                    path.addLine(to: CGPoint(x: first.x, y: area.size.height))
                }
                .fill(LinearGradient(colors: [color.opacity(0.4), color.opacity(0.02)], startPoint: .top, endPoint: .bottom))
                line.stroke(color, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            }
        }
        .background(alignment: .bottom) { Rectangle().fill(.quaternary).frame(height: 1) }
        .accessibilityHidden(true)
    }
}

/// Shares of a whole, side by side.
private struct Bar: View {
    let parts: [(share: Double, color: Color)]

    var body: some View {
        GeometryReader { area in
            HStack(spacing: 0) {
                ForEach(parts.indices, id: \.self) { part in
                    Rectangle().fill(parts[part].color).frame(width: area.size.width * min(1, max(0, parts[part].share)))
                }
            }
        }
        .background(.quaternary)
        .clipShape(.capsule)
        .accessibilityHidden(true)
    }
}

private struct Legend: View {
    let name: String, value: String, color: Color
    init(_ name: String, _ value: String, _ color: Color) { (self.name, self.value, self.color) = (name, value, color) }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                Circle().fill(color).frame(width: 7, height: 7)
                Text(name).font(.caption).foregroundStyle(.secondary)
            }
            Text(value).font(.subheadline.weight(.semibold).monospacedDigit())
        }
        .accessibilityElement(children: .combine)
    }
}

private struct Fact: View {
    let name: String, value: String, color: Color
    init(_ name: String, _ value: String, _ color: Color = .primary) { (self.name, self.value, self.color) = (name, value, color) }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.weight(.semibold).monospacedDigit()).foregroundStyle(color)
        }
        .accessibilityElement(children: .combine)
    }
}
