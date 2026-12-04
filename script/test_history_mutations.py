"""Compile selectable faults in a disposable copy. Run one fresh XCTest process per fault."""
from pathlib import Path
import os
import re
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
HISTORY = "Models/ResourceHistorySample.swift"
POLICY = "Utilities/MonitoringPolicy.swift"
NETWORK = "Services/NetTopProcessMonitor.swift"
TOTALS = "Services/NetworkTotalsMonitor.swift"

# Original expression and its single-fault replacement. Require exactly one site.
FAULTS = [
    (HISTORY, "key(self[index]) == coordinate", "false"),
    (HISTORY, "insert(element, at: index)", "append(element)"),
    (HISTORY, "$0.time >= cutoff", "$0.time > cutoff"),
    (HISTORY, "next > cutoff", "false"),
    (HISTORY, "time >= cutoff", "true", " else { return }"),
    (HISTORY, "$0.isFinite && $0 >= 0", "$0.isFinite"),
    (HISTORY, "valid ? reading : .unavailable", "valid ? reading : .measured(0)"),
    (HISTORY, "openedAt == nil", "true", ", time"),
    (HISTORY, "time == start", "time >= start"),
    (HISTORY, "$0.id == id", "$0.id == activeSessionID"),
    (HISTORY, "interval.start >= sessions[index].start", "true"),
    (HISTORY, "interval.end <= (sessions[index].end ?? .distantFuture)", "true"),
    (HISTORY, "time >= cutoff", "true", " else { return nil }"),
    (HISTORY, "$0.start > time", "$0.start >= time"),
    (HISTORY, "time >= end", "time > end", " { return nil }"),
    (HISTORY, "$0.interval.start > time", "$0.interval.start >= time"),
    (HISTORY, "readings[..<limit].last { time <= $0.interval.end }",
              "readings[..<limit].first { time <= $0.interval.end }"),
    (HISTORY, "points.lowerBound { $0.time > time }", "points.lowerBound { $0.time >= time }"),
    (HISTORY, "time.timeIntervalSince(point.time) <= point.cadence * 1.5",
              "time.timeIntervalSince(point.time) < point.cadence * 1.5"),
    (HISTORY, "limit > 0 else { return .unavailable }", "limit > 0 else { return .measured(0) }"),
    (HISTORY, "group.availableMetrics.contains(flag)", "true"),
    (HISTORY, "point.time >= start && point.time <= end", "point.time > start && point.time <= end"),
    (HISTORY, "distance <= max(1, closest.cadence * width / ResourceHistory.duration / 2)", "true"),
    ("Services/SystemMetricsMonitor.swift", "previous.registryID == registryID", "true"),
    (NETWORK, "token == processToken", "true"),
    ("ViewModels/AppSnapshotFilterState.swift", "measuredNetwork ? snapshot.downloadBytesPerSecond : 0", "snapshot.downloadBytesPerSecond"),
    (HISTORY, "flag == .network && group.hasPartialNetwork", "false"),
    (POLICY, "elapsed <= maximumAge", "true"),
    (POLICY, "age >= 0 && age <= max(regularInterval * 1.5, 8)", "age <= max(regularInterval * 1.5, 8)"),
    (POLICY, "name == primaryInterface", "true"),
    ("Models/AppResourceSnapshot.swift", "start == startTimeMicroseconds", "start != nil"),
    ("Services/CPUProcessMonitor.swift", "previous.startTime == taskInfo.startTime", "true"),
    ("Services/DiskProcessMonitor.swift", "previous.startTime == usage.startTime", "true"),
    (NETWORK, "previousCounters.identity == identity", "true"),
    (NETWORK, "samples.append(RawRateSample(", "if download == 0 && upload == 0 { continue }"),
    (TOTALS, "!current.interfaces.isEmpty", "true"),
    (TOTALS, "old.index == counters.index", "true"),
    ("ViewModels/AppSnapshotFilterState.swift", "current.availableMetrics.intersection(snapshot.availableMetrics)",
                                               "current.availableMetrics.union(snapshot.availableMetrics)"),
]


def instrument(directory):
    source = directory / "NetworkMenuMonitor"
    (source / "Fault.swift").write_text(
        'import Foundation\nlet historyFault = Int(ProcessInfo.processInfo.environment["HISTORY_FAULT"] ?? "0")!\n'
    )
    for number, (filename, original, mutant, *context) in enumerate(FAULTS, 1):
        path = source / filename
        text = path.read_text()
        suffix = "".join(context)
        site = original + suffix
        if text.count(site) != 1:
            raise SystemExit(f"Ambiguous or missing mutation site: {filename} {site}")
        enabled = f"historyFault == {number}"
        if original.startswith("samples.append"):
            replacement = f"if {enabled} {{ {mutant} }}\n            {original}"
        elif original.startswith("limit > 0 else"):
            replacement = f"limit > 0 else {{ return {enabled} ? .measured(0) : .unavailable }}"
        else:
            replacement = f"({enabled} ? {mutant} : {original})"
        path.write_text(text.replace(site, replacement + suffix))



def main():
    work = ROOT / "work"
    work.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="history-mutants-", dir=work) as temporary:
        directory = Path(temporary)
        shutil.copy2(ROOT / "Package.swift", directory)
        for name in ["NetworkMenuMonitor", "Tests"]:
            shutil.copytree(ROOT / name, directory / name)
        instrument(directory)
        subprocess.run(["swift", "build", "--build-tests", "-j", "2"], cwd=directory, check=True)
        bundle, = (directory / ".build/debug").glob("*.xctest")
        # Only deterministic synthetic tests belong in the mutation score.
        selectors = ["HistoryInvariantTests", "MonitoringPolicyTests",
                     "ResourceHistoryTests/testRepeatedOpenPreservesStartAndInFlightMeasurement",
                     "ResourceHistoryTests/testHistoryUsesTheRecordedCadenceAndNeverFillsMissingSamplesWithZero",
                     "ProcessSamplingTests/testCPUUsesOneCoreScaleAndDiscardsReusedPID",
                     "ProcessSamplingTests/testCPUPermissionLossExitAndLongGapRequireNewBaseline",
                     "ProcessSamplingTests/testDiskDistinguishesIdleResetAndPIDReuse",
                     "NetworkSamplingTests/testNetworkRatesCross4GiBAndDetectResetsBeforeSumming",
                     "NetworkSamplingTests/testNettopRatesRejectSameNamePIDReuseAndCounterReset",
                     "ApplicationStateTests/testPartialTrafficKeepsMeasuredBytesAndNeverInventsAnIdleLeader",
                     "ApplicationStateTests/testUnavailableGroupMetricDoesNotBecomeAReportedZero",
                     "ApplicationStateTests/testHistoricalLeadersUseGroupedMeasurementsAcrossAllApps"]
        selected = ",".join("MacResourceBarCoreTests." + name for name in selectors)
        survived = []
        for number in range(len(FAULTS) + 1):
            result = subprocess.run(["xcrun", "xctest", "-XCTest", selected, bundle], cwd=directory,
                                    env=dict(os.environ, HISTORY_FAULT=str(number)), text=True,
                                    stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=90)
            counts = re.findall(r"Executed (\d+) tests, with (\d+) failure", result.stdout)
            if not counts or int(counts[-1][0]) == 0:
                raise SystemExit(result.stdout[-3000:])
            count, failures = map(int, counts[-1])
            if number == 0:
                if result.returncode or failures:
                    raise SystemExit(result.stdout[-3000:])
                expected = count
                print("Clean control passed", count, flush=True)
                continue
            if count != expected:
                raise SystemExit(f"Incomplete test run {count}/{expected}\n{result.stdout[-2000:]}")
            filename, original = FAULTS[number - 1][:2]
            assertions = re.findall(r"error: -\[([^\]]+)\] : XCTAssert", result.stdout)
            if result.returncode and failures and assertions:
                print("KILLED", number, filename, original, "by", assertions[0], flush=True)
            elif result.returncode == 0 and failures == 0:
                survived.append(number)
                print("SURVIVED", number, filename, original, flush=True)
            else:
                raise SystemExit(result.stdout[-3000:])
        if survived:
            raise SystemExit(f"Survivors: {survived}")
        print(f"Killed {len(FAULTS)}/{len(FAULTS)}")

        # Check the independent replay and its reducer against disabled eviction.
        fault = FAULTS.index((HISTORY, "next > cutoff", "false")) + 1
        replay = subprocess.run(
            ["xcrun", "xctest", "-XCTest", "MacResourceBarCoreTests.HistoryModelTests/testSeededReplay", bundle],
            cwd=directory, env=dict(os.environ, HISTORY_FAULT=str(fault)), text=True,
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=90,
        )
        trace = re.search(r"ordered series, seed \d+, deletion-minimal trace \[[^\]]+\]", replay.stdout)
        if not replay.returncode or not trace:
            raise SystemExit(f"Missing replay counterexample\n{replay.stdout[-2000:]}")
        print(trace.group())


if __name__ == "__main__":
    main()
