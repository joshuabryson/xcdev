// Throwaway probe screens for examining idb: each control idb's reads and input are checked against, and a touch
// canvas that reports where each touch landed, so coordinates can be checked in every orientation.
import CoreLocation
import SwiftUI
import UIKit
import UserNotifications
import WebKit

struct ProbeRoot: View {
    var body: some View {
        TabView {
            ContentView().tabItem { Label("Sample", systemImage: "house") }
            ControlsView().tabItem { Label("Controls", systemImage: "slider.horizontal.3") }
            TouchView().tabItem { Label("Touch", systemImage: "hand.tap") }
            WebProbe().tabItem { Label("Web", systemImage: "globe") }
            ListsView().tabItem { Label("Lists", systemImage: "list.bullet") }
        }
    }
}

@MainActor final class LocationAsker: NSObject, CLLocationManagerDelegate {
    static let shared = LocationAsker()
    let manager = CLLocationManager()
    func ask() { manager.delegate = self; manager.requestWhenInUseAuthorization() }
}

struct ControlsView: View {
    @State private var name = ""
    @State private var secret = ""
    @State private var notes = ""
    @State private var level = 0.5
    @State private var count = 0
    @State private var flavor = "Mint"
    @State private var size = "M"
    @State private var date = Date(timeIntervalSince1970: 1_700_000_000)
    @State private var alert = false
    @State private var sheet = false
    @State private var dialog = false
    @State private var last = "none"

    var body: some View {
        NavigationStack {
            Form {
                Section("Text") {
                    TextField("Name", text: $name).accessibilityIdentifier("nameField")
                    SecureField("Password", text: $secret).accessibilityIdentifier("secretField")
                    TextField("Notes", text: $notes, axis: .vertical).lineLimit(3...5).accessibilityIdentifier("notesField")
                    Text("name=\(name) secret=\(secret.count) notes=\(notes.count)").accessibilityIdentifier("textEcho")
                }
                Section("Values") {
                    Slider(value: $level, in: 0...1).accessibilityIdentifier("levelSlider")
                    Stepper("Count \(count)", value: $count).accessibilityIdentifier("countStepper")
                    Picker("Size", selection: $size) { ForEach(["S", "M", "L"], id: \.self) { Text($0) } }
                        .pickerStyle(.segmented).accessibilityIdentifier("sizeSegments")
                    Picker("Flavor", selection: $flavor) {
                        ForEach(["Mint", "Lemon", "Cocoa"], id: \.self) { Text($0) }
                    }.accessibilityIdentifier("flavorMenu")
                    DatePicker("When", selection: $date, displayedComponents: .date).accessibilityIdentifier("whenDate")
                    Text("level=\(String(format: "%.2f", level)) size=\(size) flavor=\(flavor)")
                        .accessibilityIdentifier("valueEcho")
                }
                Section("Presented") {
                    Button("Show alert") { alert = true }.accessibilityIdentifier("showAlert")
                    Button("Show sheet") { sheet = true }.accessibilityIdentifier("showSheet")
                    Button("Show dialog") { dialog = true }.accessibilityIdentifier("showDialog")
                    Button("Ask location") { LocationAsker.shared.ask() }.accessibilityIdentifier("askLocation")
                    Button("Ask notifications") {
                        UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { _, _ in }
                    }.accessibilityIdentifier("askNotifications")
                    Text("Context me").contextMenu {
                        Button("Copy") { last = "copy" }
                        Button("Delete", role: .destructive) { last = "delete" }
                    }.accessibilityIdentifier("contextTarget")
                    Menu("Open menu") {
                        Button("First") { last = "first" }
                        Button("Second") { last = "second" }
                    }.accessibilityIdentifier("menuButton")
                    NavigationLink("Push detail") { Text("Detail screen").accessibilityIdentifier("detailText") }
                        .accessibilityIdentifier("pushDetail")
                    Text("last=\(last)").accessibilityIdentifier("lastAction")
                }
            }
            .navigationTitle("Controls")
            .alert("Probe alert", isPresented: $alert) {
                Button("OK") { last = "alert-ok" }
                Button("Cancel", role: .cancel) { last = "alert-cancel" }
            } message: { Text("An app alert") }
            .sheet(isPresented: $sheet) {
                VStack(spacing: 20) {
                    Text("A sheet").accessibilityIdentifier("sheetTitle")
                    Button("Close sheet") { sheet = false; last = "sheet-closed" }.accessibilityIdentifier("closeSheet")
                }.presentationDetents([.medium])
            }
            .confirmationDialog("Probe dialog", isPresented: $dialog, titleVisibility: .visible) {
                Button("Keep") { last = "keep" }
                Button("Discard", role: .destructive) { last = "discard" }
            }
        }
    }
}

/// Reports each touch in the canvas's own points and in the window's, with the interface orientation, so a probe
/// can check where idb's touches land.
final class TouchCanvas: UIView {
    var report: (String) -> Void = { _ in }
    private var began = Date()
    private var path: [CGPoint] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        backgroundColor = .secondarySystemBackground
        isAccessibilityElement = true
        accessibilityIdentifier = "touchCanvas"
        accessibilityLabel = "Touch canvas"
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func describe(_ touches: Set<UITouch>, _ phase: String) {
        let points = touches.map { touch -> String in
            let local = touch.location(in: self)
            let screen = touch.location(in: nil)
            return String(format: "local %.0f,%.0f window %.0f,%.0f", local.x, local.y, screen.x, screen.y)
        }
        let orientation = window?.windowScene?.interfaceOrientation.rawValue ?? -1
        let held = Date().timeIntervalSince(began)
        let line = "\(phase) n=\(touches.count) \(points.joined(separator: " | ")) orient=\(orientation) "
            + String(format: "held=%.0fms moves=%d", held * 1000, path.count)
        print("PROBE touch \(line)")
        report(line)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        began = Date()
        path = []
        describe(event?.allTouches ?? touches, "began")
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        path.append(touches.first?.location(in: self) ?? .zero)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { describe(touches, "ended") }
}

struct CanvasView: UIViewRepresentable {
    @Binding var line: String
    func makeUIView(context: Context) -> TouchCanvas {
        let view = TouchCanvas()
        view.report = { text in DispatchQueue.main.async { line = text } }
        return view
    }
    func updateUIView(_ view: TouchCanvas, context: Context) {}
}

struct TouchView: View {
    @State private var line = "no touch yet"
    @State private var scale = 1.0
    var body: some View {
        VStack(spacing: 8) {
            Text(line).font(.caption.monospaced()).lineLimit(3).accessibilityIdentifier("touchReport")
            Text(String(format: "pinch=%.2f", scale)).accessibilityIdentifier("pinchReport")
            CanvasView(line: $line)
                .simultaneousGesture(MagnifyGesture().onChanged { scale = $0.magnification })
        }.padding(.horizontal, 8)
    }
}

struct WebView: UIViewRepresentable {
    func makeUIView(context: Context) -> WKWebView {
        let view = WKWebView()
        view.loadHTMLString("""
            <html><head><meta name="viewport" content="width=device-width"></head><body style="font-size:22px">
            <h1>Web heading</h1><p>A paragraph of web text.</p>
            <input id="q" placeholder="Search the web" aria-label="Web search">
            <button onclick="document.getElementById('out').textContent='clicked'">Web button</button>
            <a href="#anchor">A web link</a><p id="out">not clicked</p>
            </body></html>
            """, baseURL: nil)
        return view
    }
    func updateUIView(_ view: WKWebView, context: Context) {}
}

struct WebProbe: View {
    var body: some View { WebView().accessibilityIdentifier("webArea") }
}

struct ListsView: View {
    @State private var items = (1...200).map { "Item \($0)" }
    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView(.horizontal) {
                    HStack { ForEach(1...30, id: \.self) { Text("Card \($0)").padding().background(.yellow) } }
                }.accessibilityIdentifier("carousel")
                List {
                    ForEach(items, id: \.self) { item in
                        Text(item).swipeActions { Button("Remove", role: .destructive) { items.removeAll { $0 == item } } }
                    }
                }.accessibilityIdentifier("bigList")
            }.navigationTitle("Lists")
        }
    }
}
