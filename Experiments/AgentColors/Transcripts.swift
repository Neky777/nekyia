import Foundation

/// Handwritten fixtures. No process is launched, no session is attached.
/// Only these strings enter SwiftTerm and only once per view.
enum Transcripts {
    static func sgr(_ s:String) -> String { "\u{1b}[" + s + "m" }
    static func paint(_ s:String, _ code:String)->String { sgr(code)+s+sgr("0") }
    static func rgb(_ n:Int,_ background:Bool=false)->String {
        "\(background ? 48 : 38);2;\(n >> 16);\((n >> 8) & 255);\(n & 255)"
    }
    static func text(_ s:String,_ c:Int)->String { paint(s,rgb(c)) }
    static func pad(_ s:String,_ width:Int=51)->String {s+String(repeating:" ",count:max(0,width-s.count))}
    static func log(_ lines:[String])->String {"\u{1b}[?25l"+lines.joined(separator:"\r\n")}
    static let codex:String = {
        let bullet = paint("•","1")
        func dim(_ s:String)->String {paint(s,"2")}
        return log([
            dim("› ")+"Сделай так, чтобы при переключении темы",
            "  сохранялась позиция в истории терминала.",
            "",
            bullet+" Проверю, где меняется положение прокрутки.",
            "",
            bullet+" "+paint("Ran","1")+" rg -n 'scrollToEnd' Sources/Desktop",
            dim("  └ Sources/Desktop/Pane.swift:87: scrollToEnd()"),
            "",
            bullet+" "+paint("Ran","1")+" sed -n '85,88p' Sources/Desktop/Pane.swift",
            dim("  └ func refreshColors() {"),
            dim("        updatePalette()"),
            dim("        scrollToEnd()"),
            dim("    }"),
            "",
            bullet+" Вызов прокрутки здесь лишний. Уберу его",
            "  и проверю, что выделение остаётся на месте.",
            "",
            bullet+" "+paint("Edited","1")+" Sources/Desktop/Pane.swift ("+paint("+1","32")+" "+paint("-1","31")+")",
            "    "+dim(" 86")+"    updatePalette()",
            "    "+paint(" 87 -  scrollToEnd()","31"),
            "    "+paint(" 87 +  requestRedraw()","32"),
            "    "+dim(" 88")+"  }",
            "",
            bullet+" "+paint("Ran","1")+" swift test --filter PaneTests",
            "  "+dim("└ ")+paint("✔","32")+" 3 tests passed in 0.21s",
            "",
            dim("─ Worked for 21s ───────────────────────────────"),
            "",
            bullet+" Теперь смена темы сохраняет позицию и выделение.",
            "",
            "› "+paint(" ","7")+dim("Ask Codex to do anything"),
            "",
            "  GPT-6.3 Astra xhigh "+dim("·")+" ~/Developer/nekyia-prism",
            "  "+dim("← for agents · ? for shortcuts")
        ])
    }()
    static let openCode:String = {
        let blue = 0x0087ff
        let bar = text("┃",blue)
        let muted = 0x94949e
        let row = { (s:String) in bar + paint("  "+pad(s),rgb(0x09090b,true)) }
        return log([
            bar+"  Проверь контраст текста в боковой панели.",
            "",
            "  "+text("$",muted)+" node scripts/contrast.mjs --theme dark",
            "  "+text("19.2",0x65cf88)+"   Primary text",
            "  "+text(" 3.8",0xf0bd56)+"   Muted text    "+text("below 4.5",0xf0bd56),
            "",
            "  У вторичной подписи недостаточный контраст.",
            "  Для чёрного фона подойдёт "+text("#909098",blue)+".",
            "",
            "  "+text("Build",blue)+text(" · DeepSeek V4.1 Flash · 12.4s",muted),
            "",
            row("▏"),
            bar+"  "+text("Build",blue)+"  ·  DeepSeek V4.1 Flash  "+text("OpenCode Go",muted)+"  "+text("max",0xffbc13),
            text("  ~/Developer/nekyia-prism:main       18.2K (2%)",muted)
        ])
    }()
    static let pi:String = {
        let rule = text(String(repeating:"─",count:52),0xf06280)
        func block(_ s:String, _ bg:Int, _ fg:Int=0xececef)->String {
            paint(" "+pad(s),rgb(bg,true)+";"+rgb(fg))
        }
        return log([
            block("$ swift test --filter SidebarTests",0x422326),
            block("✘ secondaryLabelContrast   3.8 < 4.5",0x422326,0xff9299),
            "",
            "  "+paint("Adjusted the secondary label in Sidebar.swift.","3;38;5;246"),
            "",
            block("$ swift test --filter SidebarTests",0x213022),
            block("✔ secondaryLabelContrast   6.6 ≥ 4.5",0x213022,0xa6e3a1),
            block("Took 0.3s",0x213022,0xa4a7b5),
            "",
            rule,
            "▏",
            rule,
            text("~/Developer/nekyia-prism (design/prism)",0x888a94),
            text("↑12k ↓3.2k  8.4%/1.0M (auto)   deepseek-v4.1-flash",0x888a94)
        ])
    }()
}
