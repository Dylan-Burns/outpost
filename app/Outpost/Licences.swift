import SwiftUI

/// Every part of the app and its licence, with a link to the source.
enum Licences {
    struct Part: Identifiable {
        let name: String
        let licence: String
        let what: String
        let url: String
        var id: String { name }
    }

    static let source = URL(string: "https://github.com/Dylan-Burns/outpost")!

    static let parts: [Part] = [
        Part(name: "Outpost", licence: "GPL-3.0-or-later (this app); the node inside it, Apache-2.0", what: "The app, its node and its pages", url: "https://github.com/Dylan-Burns/outpost"),
        Part(name: "libkiwix", licence: "GPL-3.0-or-later", what: "Serves and searches the library's archives", url: "https://github.com/kiwix/libkiwix"),
        Part(name: "libzim", licence: "GPL-2.0-or-later", what: "Reads ZIM archives", url: "https://github.com/openzim/libzim"),
        Part(name: "Xapian", licence: "GPL-2.0-or-later", what: "Full-text search inside archives", url: "https://xapian.org"),
        Part(name: "llama.cpp", licence: "MIT", what: "Runs the assistant's models on this device", url: "https://github.com/ggml-org/llama.cpp"),
        Part(name: "go-pmtiles", licence: "BSD-3-Clause", what: "Cuts map regions", url: "https://github.com/protomaps/go-pmtiles"),
        Part(name: "MapLibre GL JS", licence: "BSD-3-Clause", what: "Draws the maps", url: "https://github.com/maplibre/maplibre-gl-js"),
        Part(name: "Preact", licence: "MIT", what: "The pages", url: "https://preactjs.com"),
        Part(name: "Go", licence: "BSD-3-Clause", what: "The language the node is written in, and its libraries", url: "https://go.dev"),
        Part(name: "Map data", licence: "ODbL, © OpenStreetMap contributors; tiles by Protomaps", what: "The maps you download", url: "https://www.openstreetmap.org/copyright"),
        Part(name: "Archives and models", licence: "Each its publisher's own, shown beside it under Content", what: "What you choose to download", url: "https://projectoutpost.org/catalog"),
    ]
}

struct LicencesView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("Outpost is free software. Its source, and the licence texts in full, are at the address below.")
                    Link("github.com/Dylan-Burns/outpost", destination: Licences.source)
                }
                Section("Parts") {
                    ForEach(Licences.parts) { part in
                        VStack(alignment: .leading, spacing: 4) {
                            Link(part.name, destination: URL(string: part.url)!).font(.headline)
                            Text(part.what).font(.callout)
                            Text(part.licence).font(.caption).foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
            .navigationTitle("Licences")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 560)
        #endif
    }
}
