// jammer — embeds a live piece of a web page inline in kitty, as a real
// screenshot pushed through the kitty graphics protocol. Same technique as
// markmore's -t mode (hidden WKWebView, WKSnapshotConfiguration, crop, PNG),
// just pointed at a URL + CSS selector instead of rendered markdown.
//
// Built for jam-station's now-playing card (.board): the actual mini player
// is a Chrome-only Document Picture-in-Picture window, which no WebKit-based
// tool can ever screenshot — .board is the same state, live, on the real page.

import Cocoa
import WebKit

// MARK: CLI

let args = Array(CommandLine.arguments.dropFirst())

func flag(_ names: [String]) -> Bool { args.contains(where: names.contains) }

func opt(_ names: [String], default def: String) -> String {
    for (i, a) in args.enumerated() where names.contains(a) {
        if i + 1 < args.count { return args[i + 1] }
    }
    return def
}

func die(_ msg: String, code: Int32) -> Never {
    FileHandle.standardError.write((msg + "\n").data(using: .utf8)!)
    exit(code)
}

if flag(["-h", "--help"]) {
    print("""
    jammer — embed a live web element inline in kitty (real pixels, kitty graphics protocol)

    Usage: jammer [url] [--selector CSS] [--follow] [--interval SECS] [--width PX]

    Defaults:
      url        http://jam-brain.localhost:8080
      selector   .board            (jam-station's now-playing + transport card)
      interval   2                 (seconds between redraws in --follow mode)
      width      1280              (viewport CSS width used for layout)

    Ctrl+C to stop --follow mode.
    """)
    exit(0)
}

let urlString = args.first(where: { !$0.hasPrefix("-") }) ?? "http://jam-brain.localhost:8080"
let selector = opt(["--selector", "-s"], default: ".board")
let followMode = flag(["--follow", "-f"])
let interval = Double(opt(["--interval", "-i"], default: "2")) ?? 2
let cssWidth: CGFloat = CGFloat(Int(opt(["--width", "-w"], default: "1280")) ?? 1280)

func parseURL(_ s: String) -> URL {
    guard let u = URL(string: s) else { die("jammer: not a valid URL: \(s)", code: 64) }
    return u
}
let url = parseURL(urlString)

func jsString(_ s: String) -> String {
    let data = try! JSONSerialization.data(withJSONObject: [s])
    let json = String(data: data, encoding: .utf8)!
    return String(json.dropFirst().dropLast())
}

// MARK: kitty graphics protocol (same wire format as markmore's emitImage)

var emittedImage = false

func emitImage(_ png: Data) {
    let b64 = png.base64EncodedString()
    var out = Data()
    var first = true
    var idx = b64.startIndex
    while idx < b64.endIndex {
        let end = b64.index(idx, offsetBy: 4096, limitedBy: b64.endIndex) ?? b64.endIndex
        let more = end < b64.endIndex ? 1 : 0
        let ctrl = first ? "f=100,a=T,m=\(more)" : "m=\(more)"
        out.append("\u{1b}_G\(ctrl);\(String(b64[idx..<end]))\u{1b}\\".data(using: .utf8)!)
        first = false
        idx = end
    }
    out.append(contentsOf: [0x0a])
    FileHandle.standardOutput.write(out)
    emittedImage = true
}

func clearImage() {
    FileHandle.standardOutput.write("\u{1b}_Ga=d\u{1b}\\".data(using: .utf8)!)
}

// MARK: app delegate

final class JammerDelegate: NSObject, NSApplicationDelegate, WKNavigationDelegate {
    var window: NSWindow!
    var webView: WKWebView!
    var loaded = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        let frame = NSRect(x: -32000, y: -32000, width: cssWidth * 2, height: 2000)
        window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        webView = WKWebView(frame: NSRect(origin: .zero, size: frame.size))
        webView.navigationDelegate = self
        webView.pageZoom = 2.0
        window.contentView = webView
        window.orderFrontRegardless()
        webView.load(URLRequest(url: url))

        signal(SIGINT) { _ in
            print("")
            exit(0)
        }

        if !followMode {
            DispatchQueue.main.asyncAfter(deadline: .now() + 20) {
                if !self.loaded { die("jammer: timed out loading \(urlString)", code: 70) }
            }
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard !loaded else { return }   // ignore SPA-internal navigations after first load
        loaded = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self.captureLoop() }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        die("jammer: failed to load \(urlString): \(error.localizedDescription)", code: 70)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        die("jammer: could not reach \(urlString): \(error.localizedDescription)", code: 69)
    }

    func captureLoop() {
        capture { ok in
            if followMode {
                DispatchQueue.main.asyncAfter(deadline: .now() + interval) { self.captureLoop() }
            } else {
                exit(ok ? 0 : 70)
            }
        }
    }

    func capture(_ done: @escaping (Bool) -> Void) {
        let js = "(function(){var e=document.querySelector(\(jsString(selector)));" +
                 "if(!e)return null;var r=e.getBoundingClientRect();return [r.x,r.y,r.width,r.height];})()"
        webView.evaluateJavaScript(js) { result, _ in
            guard let rect = result as? [Double], rect.count == 4, rect[2] > 2, rect[3] > 2 else {
                FileHandle.standardError.write("jammer: selector \(selector) not found on page\n".data(using: .utf8)!)
                done(false)
                return
            }
            let config = WKSnapshotConfiguration()
            config.rect = self.webView.bounds
            self.webView.takeSnapshot(with: config) { image, error in
                guard let image, let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                    FileHandle.standardError.write("jammer: snapshot failed: \(error?.localizedDescription ?? "unknown")\n".data(using: .utf8)!)
                    done(false)
                    return
                }
                // Scale from image pixels to CSS px (layout is at pageZoom 2).
                let pxPerCSS = CGFloat(cg.width) / cssWidth
                let x = CGFloat(rect[0]) * pxPerCSS
                let y = CGFloat(rect[1]) * pxPerCSS
                let w = CGFloat(rect[2]) * pxPerCSS
                let h = CGFloat(rect[3]) * pxPerCSS
                guard w > 2, h > 2, let crop = cg.cropping(to: CGRect(x: x, y: y, width: w, height: h)) else {
                    done(false)
                    return
                }
                // Normalize to 2x CSS so kitty shows it at the intended size.
                let targetW = Int(CGFloat(rect[2]) * 2)
                let targetH = Int(CGFloat(rect[3]) * 2)
                guard let rep = NSBitmapImageRep(
                    bitmapDataPlanes: nil, pixelsWide: targetW, pixelsHigh: targetH,
                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
                    let ctx = NSGraphicsContext(bitmapImageRep: rep) else {
                    done(false)
                    return
                }
                NSGraphicsContext.saveGraphicsState()
                ctx.imageInterpolation = .high
                NSGraphicsContext.current = ctx
                NSImage(cgImage: crop, size: .zero).draw(
                    in: NSRect(x: 0, y: 0, width: targetW, height: targetH),
                    from: .zero, operation: .copy, fraction: 1.0)
                NSGraphicsContext.restoreGraphicsState()
                guard let png = rep.representation(using: .png, properties: [:]) else {
                    done(false)
                    return
                }
                if followMode {
                    FileHandle.standardOutput.write("\u{1b}[H".data(using: .utf8)!)
                    if emittedImage { clearImage() }
                }
                emitImage(png)
                done(true)
            }
        }
    }
}

let app = NSApplication.shared
let delegate = JammerDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
