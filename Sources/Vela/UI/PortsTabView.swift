import SwiftUI
import VelaCore

struct PortsTabView: View {
    let store: VelaStore

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(store.listeningPorts.isEmpty
                     ? "No local dev servers detected"
                     : "\(store.listeningPorts.count) active localhost port\(store.listeningPorts.count == 1 ? "" : "s")")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.55))

                Spacer()

                Button {
                    Task { await store.refreshListeningPorts() }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text(store.isScanningPorts ? "Scanning…" : "Refresh")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .foregroundStyle(.white.opacity(0.75))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(Color.white.opacity(0.08), in: Capsule())
                }
                .buttonStyle(.plain)
            }

            if store.listeningPorts.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "network")
                        .font(.system(size: 20))
                        .foregroundStyle(.white.opacity(0.32))
                    Text("Start Next.js, Vite, Python, or Go on any localhost port and click Refresh.")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.45))
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 6) {
                        ForEach(store.listeningPorts) { item in
                            HStack(spacing: 10) {
                                Circle()
                                    .fill(Color(hex: "#34D399"))
                                    .frame(width: 7, height: 7)

                                VStack(alignment: .leading, spacing: 1.5) {
                                    HStack(spacing: 6) {
                                        Text(":\(String(item.port))")
                                            .font(.system(size: 12, weight: .bold, design: .monospaced))
                                            .foregroundStyle(.white)
                                        Text(item.friendlyLabel)
                                            .font(.system(size: 11, weight: .medium))
                                            .foregroundStyle(.white.opacity(0.7))
                                    }
                                    Text("PID \(String(item.pid)) · \(item.address)")
                                        .font(.system(size: 9.5, design: .monospaced))
                                        .foregroundStyle(.white.opacity(0.4))
                                }

                                Spacer()

                                Button {
                                    store.openEventURL(item.localhostURL)
                                } label: {
                                    Text("Open")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(.black)
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 4)
                                        .background(Color.white, in: Capsule())
                                }
                                .buttonStyle(.plain)

                                Button {
                                    Task { await store.killListeningPort(item) }
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundStyle(Color(hex: "#FCA5A5"))
                                        .frame(width: 22, height: 22)
                                        .background(Color(hex: "#EF4444").opacity(0.18), in: Circle())
                                }
                                .buttonStyle(.plain)
                                .help("Stop PID \(item.pid)")
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.07), lineWidth: 0.75)
                            )
                        }
                    }
                }
                .frame(maxHeight: 164)
            }
        }
        .onAppear {
            Task { await store.refreshListeningPorts() }
        }
    }
}
