import Foundation

// Real ANSI input for the three optional starter folders. No commands are sent.
extension Specimen {
    func art(columns: Int, rows: Int, accent: Int) -> String {
        let tint = (Double(accent >> 16), Double((accent >> 8) & 255), Double(accent & 255))
        let w = min(112, max(12, columns - 4))
        let h = min(25, min(max(6, rows - 4), Int(Double(w) * 0.38)))
        let ramp = Array("  .:;i≠+xo●▓▓█")
        var out = ""
        for j in 0..<h {
            out += "  "
            var last = -1
            for i in 0..<w {
                let u = Double(i) / Double(w-1)
                let v = Double(j) / Double(h-1)
                let x = (u - 0.5) * Double(w) / Double(h) * 0.51
                let y = v - 0.5
                let noise = abs(sin(Double(i*17+j*233)) * 15423.72).truncatingRemainder(dividingBy: 1)
                var a = 0.0
                var color = tint
                var symbol: Character?
                switch self {
                case .terrain:
                    let sun = hypot(x-0.15, y+0.20)
                    if sun < 0.142 { a = 1 - 1.5 * (y+0.34); color = (242,246,194) }
                    else if noise > 0.977 { a = noise - 0.61 }
                    for ridge in 0..<4 {
                        let t = Double(ridge)
                        let hill = 0.36 + t*0.16 + 0.095*sin(9*x+1.5*t)
                            + 0.065*cos(16*x+3*t) + 0.02*sin(36*x+t) - 0.13*abs(x)
                        if v > hill {
                            a = (0.95 + 0.12*sin(x*34+t) - t*0.05) * exp(-4*(v-hill)) + noise*0.14
                            color = (tint.0 - 13*t, tint.1 - 15*t, tint.2 - 6*t)
                        }
                    }
                case .orbit:
                    let r = hypot(x,y)
                    color = (255,179,106)
                    if r < 0.355 {
                        let z = sqrt(0.355*0.355-r*r)
                        let light = max(0, (-x*0.68-y*0.85+z*0.27)/0.355)
                        a = 0.08+light*0.77+0.12*cos((y-x*0.25)*65)*light+noise*0.10
                    } else if noise > 0.977 { a = noise - 0.53 }
                    let b = y+0.33*x
                    let ring = hypot(x-0.33*y, 5.4*b)
                    if ring > 0.47 && ring < 0.85 && (r >= 0.355 || b > 0) {
                        a = 0.72 + cos(ring*80)*0.26
                        color = (255,217,165)
                    }
                case .signal:
                    let t = 6.3*u
                    let wave = 0.21*sin(t*1.45-0.4) + 0.09*cos(t*2.4)
                    let width = 0.24 * (0.65 + 0.35*sin(t+0.3))
                    let dist = (y-wave)/width
                    a = abs(dist) < 1 ? 0.24 + 0.32*(1 + sin(dist*10+u*21)) + noise*0.13 : 0
                    color = (162+80*u,142,252)
                case .palette:
                    let line = Int(v*7)
                    if line < 7 && j % max(1,h/7) != max(1,h/7)-1 && u > 0.05 && u < 0.95 {
                        let f = Double(line)/6
                        color = (tint.0 + (246-tint.0)*f,tint.1 + (217-tint.1)*f,tint.2 + (184-tint.2)*f)
                        a = 0.18 + floor(u*11)/13
                        symbol = "█"
                    }
                }
                let shade = min(20, max(0, Int(a*20)))
                if shade < 3 { out += " "; continue }
                let gain = Double(shade)/20
                let r = max(0, Int(color.0*gain)), g = max(0, Int(color.1*gain)), b = max(0, Int(color.2*gain))
                let id = r << 16 | g << 8 | b
                if last != id { out += "\u{1b}[38;2;\(r);\(g);\(b)m"; last = id }
                out.append(symbol ?? ramp[Int(gain * Double(ramp.count-1))])
            }
            out += "\u{1b}[0m\r\n"
        }
        return out
    }
}
