import SwiftUI

struct ReviewCardFace<Picture: View, Answer: View>: View {
    let title: String
    let passage: String
    @ViewBuilder let picture: () -> Picture
    @ViewBuilder let answer: () -> Answer

    var body: some View {
        VStack(spacing: 18) {
            Text(title.isEmpty ? "Flashcard" : title)
                .font(.largeTitle.bold())
                .multilineTextAlignment(.center)
            picture()
            if !passage.isEmpty {
                Text(passage)
                    .font(.title3)
                    .multilineTextAlignment(.center)
                    .padding()
                    .frame(maxWidth: 620)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            }
            answer()
        }
    }
}

struct ReviewCompletion: View {
    let reviewed: Int
    let successful: Int
    let next: Date?
    let done: () -> Void

    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "party.popper.fill").font(.system(size: 58)).foregroundStyle(.tint)
                .accessibilityHidden(true)
            Text("Review Complete").font(.largeTitle.bold())
            Text(reviewed == 1 ? "1 card reviewed" : "\(reviewed) cards reviewed").font(.title3)
            let accuracy = reviewed == 0 ? 0 : Int((Double(successful) * 100 / Double(reviewed)).rounded())
            Text("Accuracy: \(accuracy)%").foregroundStyle(.secondary)
            if let next {
                Text("Next due: \(next.formatted(date: .abbreviated, time: .shortened))")
                    .foregroundStyle(.secondary)
            }
            Button("Done", action: done).buttonStyle(.borderedProminent).controlSize(.large)
        }.multilineTextAlignment(.center)
    }
}
