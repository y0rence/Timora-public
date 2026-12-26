import SwiftUI

/// Знак ВКонтакте — официальный векторный логотип из брендбука VK (Assets: BrandVKMark).
struct VKLogo: View {
    var size: CGFloat = 18
    var color: Color = .white

    var body: some View {
        Image("BrandVKMark")
            .renderingMode(.template)
            .resizable()
            .scaledToFit()
            .foregroundStyle(color)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}
