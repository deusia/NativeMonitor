import Combine
import XCTest
@testable import NativeMonitor

final class SystemReaderTests: XCTestCase {
    @MainActor func testCallbacksAfterSleepExpireAllRequestsOnceBeforeNextTimerTick() async throws {
        let suite = "NativeMonitorTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var instant = ContinuousClock.now
        let model = MonitorModel(defaults: defaults, clock: { instant })
        model.interval = 5
        let date = Date().addingTimeInterval(-1)
        let previous = MetricReading(date: date, value: 42, status: "", facts: [], rows: [])
        model.record([.disk: previous, .gpu: previous], at: date)
        var publications = 0
        let subscription = model.$readings.dropFirst().sink { _ in publications += 1 }
        defer { model.stop(); subscription.cancel() }
        model.start()
        // 让请求发出后、主线程处理首次回调前越过超时线，模拟休眠后的回调先于定时器到达。
        instant = instant.advanced(by: .seconds(16))
        for _ in 0..<100 where publications == 0 {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(publications, 1)
        for metric in [Metric.cpu, .memory, .network, .disk, .gpu] {
            XCTAssertEqual(model.readings[metric]?.status, "采样超时，等待恢复")
            XCTAssertNil(model.readings[metric]?.value)
        }
        XCTAssertEqual(model.histories[.disk]?.map(\.value), [42])
        XCTAssertEqual(model.histories[.gpu]?.map(\.value), [42])
        XCTAssertEqual(model.sensorStatus, "传感器采样超时，等待恢复")
        XCTAssertTrue(model.sensors.isEmpty)
    }

    func testLongGapAndDiscardedRequestRebuildRateBaselines() throws {
        let collector = MonitorCollector()
        let start = ContinuousClock.now
        let hasNetwork = try !XCTUnwrap(SystemReader.network()).isEmpty
        func check(_ seconds: Int, waiting: Bool, reset: Bool = false) {
            // 仅推进用于判断断档的连续时钟。实际速率仍使用真实计数器和单调读取时间。
            if !waiting { Thread.sleep(forTimeInterval: 0.15) }
            let readings = collector.read(startedAt: start.advanced(by: .seconds(seconds)),
                                          timeout: 15, resetBaseline: reset)
            XCTAssertNotNil(readings[.memory]?.value)
            for metric in hasNetwork ? [Metric.cpu, .disk, .network] : [.cpu, .disk] {
                XCTAssertEqual(readings[metric]?.value == nil, waiting, "\(metric) at \(seconds)")
                XCTAssertEqual(readings[metric]?.series.isEmpty, waiting)
            }
        }
        check(0, waiting: true)
        check(15, waiting: false)
        check(31, waiting: true)
        check(36, waiting: false)
        check(41, waiting: true, reset: true)
        check(46, waiting: false)
    }

    @MainActor func testHistoryBreaksAfterMissingSamplesAndLongGapsWithoutLosingExtrema() throws {
        let suite = "NativeMonitorTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = MonitorModel(defaults: defaults)
        model.interval = 2
        let start = Date(timeIntervalSince1970: 1_000)
        func record(_ seconds: Int, _ value: Double?) {
            let date = start.addingTimeInterval(Double(seconds))
            let reading = MetricReading(date: date, value: value, status: value == nil ? "等待恢复" : "读取",
                                        facts: [], rows: [], series: value.map { ["读取": $0] } ?? [:])
            model.record([.disk: reading], at: date)
        }
        for second in 0...9 { record(second, second == 5 ? 500 : Double(second)) }
        record(10, nil)
        record(11, nil)
        let missing = model.snapshot(.disk)
        XCTAssertEqual(missing.missingReason, "等待恢复")
        XCTAssertEqual(missing.history.count, 10)
        XCTAssertTrue(missing.samples(.short).isEmpty)
        XCTAssertTrue(missing.seriesSamples(.short).isEmpty)
        record(12, 12)
        XCTAssertTrue(model.snapshot(.disk).startsNewSegment)
        record(18, 18)
        XCTAssertFalse(model.snapshot(.disk).startsNewSegment)
        record(25, 25)
        XCTAssertTrue(model.snapshot(.disk).startsNewSegment)
        model.interval = 5
        for second in 26...35 { record(second, second == 30 ? 600 : Double(second)) }
        let snapshot = model.snapshot(.disk)
        XCTAssertFalse(snapshot.startsNewSegment)
        XCTAssertEqual(snapshot.history.count, 23)
        let samples = snapshot.samples(.short, limit: 4)
        XCTAssertEqual(samples.map(\.segment), [0, 0, 0, 0, 1, 1, 2, 2, 2, 2])
        XCTAssertEqual(samples.map(\.value), [0, 1, 500, 9, 12, 18, 25, 26, 600, 35])
        let series = snapshot.seriesSamples(.short, limit: 4)
        XCTAssertEqual(series.map(\.value), samples.map(\.value))
        XCTAssertEqual(Set(series.map(\.segment)).count, 3)
        record(50, 50)
        XCTAssertFalse(model.snapshot(.disk).startsNewSegment)
        record(66, 66)
        XCTAssertTrue(model.snapshot(.disk).startsNewSegment)
    }

    @MainActor func testCPUHistorySurvivesUnavailableCoreListUntilCoreCountChanges() {
        let model = MonitorModel()
        let start = Date(timeIntervalSince1970: 1_000)
        func record(_ seconds: Int, cores: [Double?]) {
            let date = start.addingTimeInterval(Double(seconds))
            let reading = MetricReading(date: date, value: cores.isEmpty ? nil : 10,
                                        status: "", facts: [], rows: [], cores: cores)
            model.record([.cpu: reading], at: date)
        }
        record(0, cores: [5, 5])
        record(1, cores: [])
        record(2, cores: [5, 5])
        XCTAssertEqual(model.snapshot(.cpu).samples(.short).map(\.segment), [0, 1])
        record(3, cores: [])
        record(4, cores: [10])
        XCTAssertEqual(model.snapshot(.cpu).history.map(\.date), [start.addingTimeInterval(4)])
    }

    func testCounterRatesRejectResetAndInvalidIntervals() throws {
        let old = Counters(first: 100, second: 200)
        let current = Counters(first: 300, second: 500)
        let rates = try XCTUnwrap(current.rates(since: old, seconds: 2))
        XCTAssertEqual(rates.0, 100)
        XCTAssertEqual(rates.1, 150)
        XCTAssertNil(old.rates(since: current, seconds: 2))
        XCTAssertNil(current.rates(since: old, seconds: 0))
    }
    func testDiskRatesMatchDriverIDsRegardlessOfEnumerationOrder() throws {
        let old = try XCTUnwrap(DiskCounters(devices: [
            1: Counters(first: 100, second: 200), 2: Counters(first: 400, second: 600)
        ]))
        let current = try XCTUnwrap(DiskCounters(devices: [
            2: Counters(first: 600, second: 900), 1: Counters(first: 120, second: 250)
        ]))
        XCTAssertEqual(current.first, 720)
        XCTAssertEqual(current.second, 1150)
        let rates = try XCTUnwrap(current.rates(since: old, seconds: 0.5))
        XCTAssertEqual(rates.0, 440)
        XCTAssertEqual(rates.1, 700)
        XCTAssertNil(current.rates(since: old, seconds: 0))
    }
    func testDiskChangesRequireNewBaselineEvenWhenTotalsIncrease() throws {
        let counter = Counters(first: 100, second: 100)
        let increased = Counters(first: 1000, second: 1000)
        let old = try XCTUnwrap(DiskCounters(devices: [1: counter, 2: counter]))
        let added = try XCTUnwrap(DiskCounters(devices: [1: counter, 2: counter, 3: increased]))
        let removed = try XCTUnwrap(DiskCounters(devices: [1: increased]))
        let replaced = try XCTUnwrap(DiskCounters(devices: [1: counter, 3: increased]))
        let reset = try XCTUnwrap(DiskCounters(devices: [1: increased, 2: Counters(first: 0, second: 200)]))
        for current in [added, removed, replaced, reset] {
            XCTAssertNil(current.rates(since: old, seconds: 1))
            let stable = try XCTUnwrap(current.rates(since: current, seconds: 1))
            XCTAssertEqual(stable.0, 0)
            XCTAssertEqual(stable.1, 0)
        }
        XCTAssertNil(DiskCounters(devices: [:]))
        XCTAssertNil(DiskCounters(devices: [1: counter, 2: Counters(first: UInt64.max, second: 0)]))
    }
    func testOnlyExplicitVirtualDiskInterfacesAreExcluded() {
        XCTAssertTrue(SystemReader.isVirtualDisk(protocolCharacteristics: ["Physical Interconnect": "Virtual Interface"]))
        XCTAssertFalse(SystemReader.isVirtualDisk(protocolCharacteristics: ["Physical Interconnect": "Apple Fabric"]))
        XCTAssertFalse(SystemReader.isVirtualDisk(protocolCharacteristics: ["Physical Interconnect": "USB"]))
        XCTAssertFalse(SystemReader.isVirtualDisk(protocolCharacteristics: ["Physical Interconnect Location": "Virtual Interface"]))
        XCTAssertFalse(SystemReader.isVirtualDisk(protocolCharacteristics: nil))
    }
    func testCPUPercentages() throws {
        let old = CPUCounters(user: 10, system: 20, idle: 30, nice: 10)
        let current = CPUCounters(user: 20, system: 30, idle: 100, nice: 20)
        let values = try XCTUnwrap(current.percentages(since: old))
        XCTAssertEqual(values.0, 20, accuracy: 0.001)
        XCTAssertEqual(values.1, 10, accuracy: 0.001)
        XCTAssertEqual(values.2, 70, accuracy: 0.001)
        XCTAssertNil(old.percentages(since: current))
        XCTAssertNil(old.percentages(since: old))
    }
    func testLocalSystemSources() throws {
        XCTAssertFalse(try XCTUnwrap(SystemReader.cpuCores()).isEmpty)
        let memory = try XCTUnwrap(SystemReader.memory())
        XCTAssertGreaterThan(memory.total, 0)
        XCTAssertLessThanOrEqual(memory.used, memory.total)
        let volume = try XCTUnwrap(SystemReader.volume())
        XCTAssertGreaterThan(volume.total, 0)
        XCTAssertLessThanOrEqual(volume.available, volume.total)
        XCTAssertNotNil(SystemReader.network())
        XCTAssertNotNil(SystemReader.disk())
    }
    func testCollectorProducesRealValuesAfterBaseline() throws {
        let collector = MonitorCollector()
        let first = collector.read()
        XCTAssertNil(first[.cpu]?.value)
        XCTAssertNil(first[.disk]?.value)
        XCTAssertNil(first[.network]?.value)
        Thread.sleep(forTimeInterval: 0.15)
        let second = collector.read()
        let cpu = try XCTUnwrap(second[.cpu]?.value)
        let cores = try XCTUnwrap(second[.cpu]?.cores)
        XCTAssertFalse(cores.isEmpty)
        XCTAssertTrue(cores.allSatisfy { $0.map { (0...100).contains($0) } ?? false })
        XCTAssertEqual(cpu, cores.compactMap { $0 }.reduce(0, +), accuracy: 0.001)
        XCTAssertLessThanOrEqual(cpu, Double(cores.count) * 100)
        let memory = try XCTUnwrap(second[.memory])
        XCTAssertGreaterThan(try XCTUnwrap(memory.value), 0)
        XCTAssertEqual(ValueFormat.memoryGigabytes(38_654_705_664), 36)
        let physicalMemory = try XCTUnwrap(memory.facts.first { $0.label == "物理内存" })
        let expectedMemory = ValueFormat.memoryGigabytes(ProcessInfo.processInfo.physicalMemory)
        XCTAssertEqual(physicalMemory.value, "\(expectedMemory.formatted(.number.precision(.fractionLength(0...2)))) GB")
        XCTAssertEqual(Set(memory.series.keys), Set(["活跃", "非活跃", "不可换出", "压缩", "空闲"]))
        XCTAssertTrue(memory.series.values.allSatisfy { $0.isFinite && $0 >= 0 })
        XCTAssertEqual(try XCTUnwrap(memory.value), try XCTUnwrap(memory.series["活跃"]) + XCTUnwrap(memory.series["不可换出"]) + XCTUnwrap(memory.series["压缩"]), accuracy: 0.000001)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(second[.disk]?.value), 0)
        if let interfaces = SystemReader.network(), !interfaces.isEmpty {
            XCTAssertGreaterThanOrEqual(try XCTUnwrap(second[.network]?.value), 0)
        }
        XCTAssertFalse(collector.readGPU().status.isEmpty)
    }
    func testNetworkRatesRejectInterfaceReplacementAndRecover() throws {
        func sample(_ name: String, _ index: UInt32, _ bytes: UInt64) -> InterfaceCounters {
            InterfaceCounters(name: name, index: index, counters: Counters(first: bytes, second: bytes * 2))
        }
        let initial = [sample("en0", 4, 100), sample("en1", 7, 300)]
        let replaced = [sample("en0", 5, 9000), sample("en1", 7, 600)]
        let renamed = [sample("en0", 4, 200), sample("en2", 7, 600)]
        for changed in [replaced, renamed, [initial[0]], []] {
            XCTAssertNil(InterfaceCounters.rates(changed, since: initial, seconds: 2))
        }
        let next = [sample("en0", 5, 9200), sample("en1", 7, 700)]
        let rates = try XCTUnwrap(InterfaceCounters.rates(next, since: replaced, seconds: 2))
        XCTAssertEqual(rates.0, 150)
        XCTAssertEqual(rates.1, 300)
        XCTAssertNil(InterfaceCounters.rates(next, since: replaced, seconds: 0))
        XCTAssertNil(InterfaceCounters.rates([sample("en0", 5, 50000), initial[1]], since: replaced, seconds: 2))
    }

    func testNetworkCountersMatchNetstatWithoutTruncation() throws {
        let before = try XCTUnwrap(SystemReader.network())
        guard let candidate = before.first(where: { $0.counters.first > 0 || $0.counters.second > 0 }) else {
            throw XCTSkip("没有可用于对照的活动网络接口")
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/netstat")
        process.arguments = ["-ibn"]
        process.environment = ["LC_ALL": "C"]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        let line = try XCTUnwrap(String(data: output, encoding: .utf8)?.split(separator: "\n").first {
            let fields = $0.split(whereSeparator: \.isWhitespace)
            return fields.count >= 10 && fields[0] == Substring(candidate.name) && fields[2] == "<Link#\(candidate.index)>"
        })
        let fields = line.split(whereSeparator: \.isWhitespace)
        let received = try XCTUnwrap(UInt64(fields[fields.count - 5]))
        let sent = try XCTUnwrap(UInt64(fields[fields.count - 2]))
        let after = try XCTUnwrap(SystemReader.network()?.first(where: { $0.name == candidate.name }))
        XCTAssertGreaterThanOrEqual(received, candidate.counters.first)
        XCTAssertLessThanOrEqual(received, after.counters.first)
        XCTAssertGreaterThanOrEqual(sent, candidate.counters.second)
        XCTAssertLessThanOrEqual(sent, after.counters.second)
    }
    func testCoreTopologyOnlyMapsUnambiguousGroups() {
        let types = [0: "M", 1: "M", 2: "P"]
        let labels = CoreTopology.match(types: types, levels: [("Super", 1), ("Performance", 2)], count: 3)
        XCTAssertEqual(labels, ["性能核", "性能核", "超能核"])
        XCTAssertNil(CoreTopology.match(types: [0: "M", 1: "P"], levels: [("Super", 1), ("Performance", 1)], count: 2))
        XCTAssertNil(CoreTopology.match(types: [1: "M"], levels: [("Super", 1)], count: 1))
        XCTAssertNil(CoreTopology.match(types: [0: "M", 1: "M", 2: "P", 3: "P"], levels: [("Super", 2), ("Performance", 3)], count: 4))
    }
    func testClusterGroupingAndMissingCoreSamples() throws {
        let groups = try XCTUnwrap(CoreTopology.clusters(ids: [0: 2, 1: 1, 2: 1, 3: 2], count: 4))
        XCTAssertEqual(groups, [CPUCluster(id: 1, indices: [1, 2]), CPUCluster(id: 2, indices: [0, 3])])
        XCTAssertEqual(groups[0].total([1, 20, 30, 4]), 50)
        XCTAssertNil(groups[0].total([1, nil, 30, 4]))
        XCTAssertNil(groups[0].total([1]))
        XCTAssertNil(CoreTopology.clusters(ids: [0: 0], count: 2))
        XCTAssertNil(CoreTopology.clusters(ids: [0: -1], count: 1))
        let local = try XCTUnwrap(SystemReader.cpuCores())
        if let clusters = SystemReader.coreTopology(count: local.count).clusters {
            XCTAssertEqual(clusters.flatMap(\.indices).sorted(), Array(local.indices))
        }
    }
    func testGPUCoreCountMatchesSystemProfiler() throws {
        let capabilities = GPUCapabilities.detect()
        guard let count = capabilities.coreCount, let name = capabilities.name else {
            throw XCTSkip("驱动未提供可验证的 GPU 核心掩码")
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
        process.arguments = ["SPDisplaysDataType", "-json"]
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        let document = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let devices = try XCTUnwrap(document["SPDisplaysDataType"] as? [[String: Any]])
        guard let device = devices.first(where: { $0["sppci_model"] as? String == name }),
              let reported = device["sppci_cores"] as? String, let officialCount = Int(reported) else {
            throw XCTSkip("系统报告未提供可匹配的 GPU 核心数")
        }
        XCTAssertEqual(count, officialCount)
    }
}
