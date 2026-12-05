//
//  LicensesView.swift
//  Moonbeam
//
//  Open-source licenses for Moonbeam and the code it includes, opened from
//  the About card. The texts live in ThirdPartyLicenses.json.
//

import SwiftUI

struct ThirdPartyLicense: Decodable, Identifiable {
    let name: String
    let license: String
    let text: String
    var id: String { name }

    static let all: [ThirdPartyLicense] = {
        guard let url = Bundle.main.url(forResource: "ThirdPartyLicenses", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let licenses = try? JSONDecoder().decode([ThirdPartyLicense].self, from: data) else {
            return []
        }
        return licenses
    }()
}

struct LicensesView: View {
    var onDone: () -> Void

    var body: some View {
        NavigationView {
            List(ThirdPartyLicense.all) { item in
                NavigationLink(destination: LicenseTextView(item: item)) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.name)
                        Text(item.license)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
            }
            .navigationTitle(LocalizationHelper.localizedString(forKey: "Licenses"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(LocalizationHelper.localizedString(forKey: "Done"), action: onDone)
                }
            }
            #endif
        }
        .navigationViewStyle(.stack)
    }
}

private struct LicenseTextView: View {
    let item: ThirdPartyLicense

    /// Paragraphs, so long texts (the GPL) load lazily and, on Apple TV,
    /// each can take focus for scrolling.
    private var paragraphs: [String] {
        item.text.components(separatedBy: "\n\n")
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(Array(paragraphs.enumerated()), id: \.offset) { _, paragraph in
                    Text(paragraph)
                        .font(.footnote)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        #if os(tvOS)
                        .focusable()
                        #endif
                }
            }
            .padding()
        }
        .navigationTitle(item.name)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}
