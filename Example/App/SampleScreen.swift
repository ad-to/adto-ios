import SwiftUI

struct SampleScreen: View {
  @Bindable var sample: Sample

  var body: some View {
    NavigationStack {
      if sample.hasKey {
        calls
      } else {
        ContentUnavailableView(
          "No SDK key", systemImage: "key",
          description: Text("Copy Local.xcconfig.example to Local.xcconfig, fill it in and build again. See README.md.")
        )
      }
    }
  }

  private var calls: some View {
    List {
      Section("Collection") {
        Toggle("Collection", isOn: Binding(get: { sample.isCollecting }, set: { sample.setCollecting($0) }))
          .accessibilityIdentifier("collect")
      }

      Section("Customer and events") {
        TextField("Customer id", text: $sample.customerID)
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
          .accessibilityIdentifier("customer")
        row {
          Button("Identify", action: sample.identify)
          Button("Log out", action: sample.logout)
          Button("Send now", action: sample.flush)
        }
        row {
          Button("Event", action: sample.trackEvent)
          Button("Conversion", action: sample.trackConversion)
          Button("Screen view", action: sample.trackScreenView)
        }
      }

      Section("Links") {
        TextField("https://\(sample.settings.linkHost)/…", text: $sample.link)
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
          .keyboardType(.URL)
          .accessibilityIdentifier("link")
        row {
          Button("Create link", action: sample.createLink)
          Button("Referral link", action: sample.createReferralLink)
          Button("First link", action: sample.showInitialLink)
        }
        Group {
          row {
            Button("Copy", action: sample.copyLink)
            Button("Browser", action: sample.openLinkInBrowser)
          }
          row {
            Button("Handle in app", action: sample.handleLink)
            Button("Resolve", action: sample.resolveLink)
          }
        }
        .disabled(sample.link.isEmpty)
      }

      Section("Install and setup") {
        row {
          Button("Current install", action: sample.showCurrentInstall)
          Button("Attribution", action: sample.showAttribution)
        }
        row { Button("Diagnostics", action: sample.showDiagnostics) }
      }

      Section {
        if sample.entries.isEmpty { Text("Nothing yet").foregroundStyle(.secondary) }
        ForEach(sample.entries) { EntryRow(entry: $0) }
      } header: {
        HStack {
          Text("What came in (UTC)")
          Spacer()
          Button("Copy all", action: sample.copyList).font(.caption)
          Button("Clear", action: sample.clear).font(.caption)
        }
      }
    }
    .navigationTitle("AdTo Sample")
    .navigationBarTitleDisplayMode(.inline)
    .scrollDismissesKeyboard(.immediately)
  }

  private func row(@ViewBuilder _ buttons: () -> some View) -> some View {
    // With a style of their own the buttons of one row can be tapped one by one.
    HStack { buttons() }
      .buttonStyle(.bordered)
      .controlSize(.small)
      .lineLimit(1)
  }
}

private struct EntryRow: View {
  let entry: Sample.Entry

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      HStack {
        Text(entry.title).font(.subheadline.bold()).foregroundStyle(color)
        Spacer()
        Text(Describe.time(entry.time)).font(.caption2).foregroundStyle(.secondary)
      }
      if !entry.lines.isEmpty {
        Text(entry.lines.joined(separator: "\n")).font(.caption.monospaced()).textSelection(.enabled)
      }
    }
  }

  private var color: Color {
    switch entry.kind {
    case .call: .primary
    case .link: .blue
    case .install: .green
    case .error: .red
    }
  }
}
