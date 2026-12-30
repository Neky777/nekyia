import AppKit

MainActor.assumeIsolated {
    if CommandLine.arguments.count == 2 && CommandLine.arguments[1] == "--check-history" {
        exit(HistoryStore.verifySavedHistory() ? 0 : 1)
    }
#if ICHOR && NEKYIA_TERMINAL_BENCH
    if CommandLine.arguments.dropFirst().first == "--bench-producer" {
        TerminalBench.produce(busy: CommandLine.arguments.last == "busy")
    }
#endif
    let app = NSApplication.shared
    app.appearance = NSAppearance(named: .darkAqua)
#if ICHOR
#if NEKYIA_TERMINAL_BENCH
    if CommandLine.arguments.dropFirst().first == "--bench-terminal" {
        let bench = TerminalBench()
        app.setActivationPolicy(.accessory)
        app.delegate = bench
        withExtendedLifetime(bench) { app.run() }
        exit(1)
    }
#endif
    if let mode = CommandLine.arguments.dropFirst().first, mode == "--ichor-lab" || mode == "--check-ichor" {
        let checking = mode == "--check-ichor"
        app.setActivationPolicy(checking ? .prohibited : .regular)
        let lab = IchorLab(checking: checking)
        app.delegate = lab
        withExtendedLifetime(lab) { app.run() }
        exit(0)
    }
#endif
    app.setActivationPolicy(.regular)
    // Resolve the chosen language before creating menus, views or sessions.
    let delegate: any NSApplicationDelegate
    if let welcome = PrismWelcome.atLaunch() { delegate = welcome }
    else if CommandLine.arguments.contains("--preview-welcome") { exit(1) }
    else { delegate = Host() }
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
}
