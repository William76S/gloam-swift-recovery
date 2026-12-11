import SwiftUI
#if SWIFT_PACKAGE
    import GloamKit
#endif

struct MaxModeNotice: View {
    let close: () -> Void
    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                Text(label("camera.max.usage-tips.title", "How to Use MAX Mode"))
                    .font(.system(size: 20, weight: .bold)).multilineTextAlignment(.center)
                Artwork(name: "MAX_MODE_TIPS1").frame(maxWidth: 350).frame(height: 260)
                Text(label("camera.max.usage-tips.description", "MAX takes longer to process."))
                    .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Button(action: close) {
                    Text(label("film-management.understood", "OK")).font(.headline).frame(maxWidth: 320).frame(
                        height: 48
                    )
                    .background(Brand.orange, in: Capsule()).foregroundStyle(.white)
                }.buttonStyle(.plain)
            }.padding(28).frame(maxWidth: .infinity)
        }.background(Brand.panel.ignoresSafeArea()).preferredColorScheme(.dark)
    }
}

struct QuickPreviewTip: View {
    let close: () -> Void
    var body: some View {
        Button(action: close) {
            HStack(spacing: 12) {
                Image(systemName: "hand.tap.fill").foregroundStyle(Brand.orange)
                Text(
                    label(
                        "album.quick-preview.tip.title",
                        "Press and hold the album button to preview your latest photo.")
                )
                .font(.system(size: 13, weight: .medium)).lineLimit(3).multilineTextAlignment(.leading)
                Image(systemName: "xmark").font(.caption.bold()).foregroundStyle(.secondary)
            }.padding(14).background(Color(white: 0.13), in: RoundedRectangle(cornerRadius: 19, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 19, style: .continuous).strokeBorder(
                        .white.opacity(0.13), lineWidth: 0.5)
                )
                .shadow(color: .black.opacity(0.4), radius: 7)
        }.buttonStyle(.plain)
    }
}
