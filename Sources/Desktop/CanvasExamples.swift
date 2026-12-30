import Foundation

// Only loaded by the separately signed Canvas bundle. Every launch gets new
// session identifiers and a temporary project root, even on a Mac running Prism.
enum CanvasExamples {
    static func extend(_ workspace: inout Workspace, in folder: URL) {
        workspace.sidebar = false
        for (name, slots) in [("Eclipse",[4]), ("Signal",[5,6]), ("Atlas",[7])] {
            _ = workspace.include(Project(folder.appendingPathComponent(name),color:0,
                                         sessions:slots.map { Session("zsh \($0)") }))
        }
    }

    static func greeting(_ title: String, mark: String) -> String {
        let muted = "\u{1b}[38;5;245m", reset = "\u{1b}[0m", bright = "\u{1b}[1m"
        let body: String
        switch title {
        case "zsh 1":
            body = mark + """

              \(bright)N E K Y I A\(reset)   \(muted)/   Canvas\(reset)

              Печатай прямо на холсте.
              \(muted)Тяни за название, меняй размер за край.\(reset)
            """
        case "zsh 2":
            body = """
            \(muted)//  Camera.swift\(reset)

            func project(_ p: CGPoint) -> CGPoint {
                let x = (p.x - center.x) * scale
                let y = (p.y - center.y) * scale
                return CGPoint(x: x, y: y)
            }
            """
        case "zsh 3":
            body = """
            \(bright)На холсте\(reset)

            ⌘ G               \(muted)Сгруппировать выделенное\(reset)
            ⇧ ⌘ G             \(muted)Разгруппировать\(reset)
            ⇧ + мышь          \(muted)Вынести терминал из группы\(reset)
            ⌘ 0               \(muted)Вместить всё на экране\(reset)

            \(muted)Выход из приложения завершит тестовые сеансы.\(reset)
            """
        case "zsh 4", "zsh 5", "zsh 7":
            let name = title == "zsh 4" ? "E C L I P S E" : title == "zsh 5" ? "S I G N A L" : "A T L A S"
            body = printArt(title) + "\n\n   \(bright)\(name)\(reset)   \(muted)/   Canvas\(reset)\n\n   ⌘ 0        \(muted)Показать мой стол\(reset)"
        case "zsh 6":
            body = """
            \(muted)//  Signal.swift\(reset)

            let samples = (0..<256).map { index in
                let x = Double(index) / 256
                let phase = 2 * Double.pi * x
                return sin(phase) * cos(phase * 4)
            }

            \(muted)Попробуй набрать команду и вернуться сюда.
            Черновик останется в этом терминале.\(reset)
            """
        default: return ""
        }
        return ("\n" + body + "\n\n").replacingOccurrences(of:"\n",with:"\r\n")
    }

    // Monochrome braille plots in the actual zsh viewport. No image overlay.
    private static func printArt(_ name:String) -> String {
        let cols = name == "zsh 5" ? 52 : 96
        let rows = 23
        var dots = [UInt8](repeating:0, count:cols*rows)
        let bits: [UInt8] = [1,2,4,64,8,16,32,128]
        func dot(_ x:Double,_ y:Double) {
            let i = Int(x.rounded()), j = Int(y.rounded())
            if (0..<cols*2).contains(i), (0..<rows*4).contains(j) {
                dots[(j/4)*cols+i/2] |= bits[(i%2)*4+j%4]
            }
        }
        if name == "zsh 4" {
            for ring in 0..<26 {
                for step in 0..<640 {
                    let angle = Double(step) * .pi/320
                    let t = Double(ring) / 25
                    let r = 32.0 + t*t*10
                    let x = r*cos(angle), y = r*sin(angle)
                    if hypot(x-6, y+4) > 33.0 + 14*t && (ring < 5 || step % (ring/3+1) == 0) {
                        dot(70+x,45+y)
                    }
                    if ring == 0 { dot(70+x,45+y) }
                    if ring < 4 {
                        let u = 68*cos(angle), v = (7+Double(ring))*sin(angle)
                        if v > 0 || hypot(u,v) > 33 { dot(70+u,45+v-0.37*u) }
                    }
                }
            }
        } else {
            for line in 0..<25 {
                let t = Double(line)/24
                for i in 0..<(cols*2) {
                    let x = Double(i)/Double(cols*2)
                    if name == "zsh 5" {
                        let envelope = pow(sin(x * .pi),2)
                        let f = sin(13*x + 2.8*t) * cos(4*x - t)
                        dot(Double(i),45 + 34*envelope*f + (t-0.5)*16)
                    } else {
                        let u = 8*x - 4
                        let ridge = exp(-pow(u + t - 0.1,2)) * (0.9 + 0.1*cos(9*u+6*t))
                        let slope = exp(-pow(1.3*u - 2.8*t,2)) * 0.62
                        let y = 49 + t*38 - 39*(ridge + slope + 0.05*sin(8*u + 5*t))
                        dot(Double(i),y)
                    }
                }
            }
        }
        return (0..<rows).map { j in
            let line = dots[j*cols..<(j+1)*cols]
            return "   " + String(line.map { $0 == 0 ? " " : Character(UnicodeScalar(0x2800 + Int($0))!) })
        }.joined(separator:"\n")
    }
}
