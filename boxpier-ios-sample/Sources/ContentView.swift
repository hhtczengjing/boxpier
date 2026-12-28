import SwiftUI

struct ContentView: View {
    @StateObject private var model = SampleServerModel()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    HStack(spacing: 14) {
                        Image(systemName: "externaldrive.badge.checkmark")
                            .font(.system(size: 42))
                            .foregroundStyle(.tint)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("BoxPier")
                                .font(.title2.bold())
                            Text("Peertalk SDK sample")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }

                    GroupBox("Server") {
                        VStack(alignment: .leading, spacing: 10) {
                            Label(model.status, systemImage: model.isListening ? "checkmark.circle.fill" : "clock")
                                .foregroundStyle(model.isListening ? .green : .secondary)

                            Label(model.webSocketStatus, systemImage: model.isWebSocketListening ? "checkmark.circle.fill" : "wifi")
                                .foregroundStyle(model.isWebSocketListening ? .green : .secondary)
                                .font(.footnote)

                            HStack {
                                Text("Ports")
                                Spacer()
                                Text("\(model.port) / \(model.webSocketPort)")
                                    .font(.system(.body, design: .monospaced))
                            }

                            HStack {
                                Text("Pairing token")
                                Spacer()
                                Text(model.token)
                                    .font(.system(.body, design: .monospaced))
                                    .textSelection(.enabled)
                            }

                            Button("Restart Server") {
                                model.restart()
                            }
                            .buttonStyle(.bordered)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(4)
                    }

                    GroupBox("Try it") {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Connect over USB, Wi-Fi/Bonjour, or 127.0.0.1 for the iOS Simulator.")
                            Text("Keep this app in the foreground while browsing or transferring files.")
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(4)
                    }

                    GroupBox("Sample files") {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Documents/welcome.txt")
                            Text("Documents/profile.json")
                            Text("Documents/settings.plist")
                            Text("Documents/sample-image.png")
                            Text("Documents/sample.sqlite")
                            Text("Documents/Nested/nested.txt")
                        }
                        .font(.system(.footnote, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(4)
                    }

                    if let sampleDataError = model.sampleDataError {
                        Text("Sample data error: \(sampleDataError)")
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
                .padding(20)
            }
            .navigationTitle("Sample App")
            .onAppear { model.startIfNeeded() }
        }
    }
}

#Preview {
    ContentView()
}
