import AppKit
import Foundation
import Darwin

func reportFailure(_ message: String) -> Never {
    let line = "nekyia-render: \(message)\n"
    FileHandle.standardError.write(Data(line.utf8))
    exit(1)
}

func readStandardInput() -> Data {
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)
    while true {
        let count = buffer.withUnsafeMutableBytes { raw in
            read(STDIN_FILENO, raw.baseAddress, raw.count)
        }
        if count > 0 {
            if data.count > ArtRenderLimits.maxInputBytes - count {
                reportFailure("input too large")
            }
            data.append(contentsOf: buffer[0..<count])
        } else if count == 0 {
            break
        } else if errno == EINTR {
            continue
        } else {
            reportFailure("cannot read input")
        }
    }
    guard !data.isEmpty else {
        reportFailure("empty input")
    }
    return data
}

func loadPlan() -> RenderPlan {
    let rawInput = readStandardInput()
    let request: RenderInput
    do {
        request = try JSONDecoder().decode(RenderInput.self, from: rawInput)
    } catch {
        reportFailure("invalid input")
    }
    do {
        return try PlanBuilder.makePlan(from: request)
    } catch let error as InputError {
        reportFailure(error.message)
    } catch {
        reportFailure("invalid input")
    }
}

let plan = loadPlan()

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)

DispatchQueue.main.asyncAfter(deadline: .now() + ArtRenderLimits.overallTimeout) {
    reportFailure("render timed out")
}

Task { @MainActor in
    do {
        let renderer = ArtRenderer(plan: plan)
        let png = try await renderer.render()
        do {
            try FileHandle.standardOutput.write(contentsOf: png)
        } catch {
            reportFailure("cannot write output")
        }
        exit(0)
    } catch let error as RenderFailure {
        reportFailure(error.message)
    } catch {
        reportFailure("render failed")
    }
}

app.run()
