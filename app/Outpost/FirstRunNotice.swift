import SwiftUI

/// Shown once, before the first setup: what Outpost is and is not.
struct FirstRunNotice: View {
    static let text = """
        Outpost is a reference, not a doctor. In an emergency, call your local emergency number first.

        The assistant can be wrong. Outpost's own notes say what to do and where that advice comes from; check them, above all on medical or safety questions.
        """

    private static let key = "outpost.firstRunNoticeUnderstood"

    static func shouldShow(_ defaults: UserDefaults = .standard) -> Bool {
        !defaults.bool(forKey: key)
    }

    static func understood(_ defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: key)
    }

    let done: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Image(systemName: "cross.case")
                .font(.system(size: 44, weight: .regular))
            Text("Before you start")
                .font(.largeTitle.bold())
            Text(Self.text)
                .font(.body)
                .fixedSize(horizontal: false, vertical: true)
            Text("Everything Outpost downloads stays on this device. It works with no internet once it is set up.")
                .font(.callout)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
            Button {
                Self.understood()
                done()
            } label: {
                Text("I understand").font(.headline).frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.white)
            .foregroundStyle(.black)
            .controlSize(.large)
        }
        .padding(28)
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black)
        .presentationBackground(Color.black)
        .interactiveDismissDisabled()
    }
}
