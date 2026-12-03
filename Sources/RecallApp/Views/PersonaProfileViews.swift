import SwiftUI
import RecallKit

struct PersonaEvidenceSheet: View {
    @EnvironmentObject private var model: RecallAppModel
    @Environment(\.dismiss) private var dismiss
    @State private var source: CaptureRecord?
    private var observations: [PersonaTraitObservation] { model.state.personaTraitObservations.sorted { $0.day > $1.day } }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(RecallLocalization.both("旧版观察记录", "Legacy observations")).font(.title2.bold())
                Spacer()
                if !observations.isEmpty {
                    Button(RecallLocalization.both("全部清空", "Clear all"), role: .destructive) {
                        Task {
                            _ = await model.updatePersonaProfile(.clear)
                            dismiss()
                        }
                    }
                }
                Button(RecallLocalization.both("关闭", "Close")) { dismiss() }
            }
            Text(RecallLocalization.both(
                "后台自动性格推断已下线，由「关于我」中的结构化回答偏好与明确个人背景替代。",
                "Background trait inference is retired in favor of structured response preferences and explicit personal context."
            ))
            .font(.caption)
            .foregroundStyle(RecallPalette.secondary)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if observations.isEmpty {
                        Text(RecallLocalization.both("没有旧版观察记录。", "No legacy observations."))
                            .foregroundStyle(RecallPalette.secondary)
                    }
                    ForEach(observations) { observation in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(RecallLocalization.text(observation.dimension.valueTitle(observation.value)))
                                    .font(.headline)
                                Spacer()
                                Text(observation.day.formatted(date: .abbreviated, time: .omitted))
                                    .font(.caption)
                                    .foregroundStyle(RecallPalette.secondary)
                            }
                            Text(observation.evidenceQuote)
                                .font(.callout)
                                .textSelection(.enabled)
                        }
                        .recallSurface(padding: 14)
                    }
                }
            }
        }
        .padding(24)
        .frame(minWidth: 600, idealWidth: 680, minHeight: 380, idealHeight: 500)
        .sheet(item: $source) { CaptureDetailSheet(capture: $0).environmentObject(model) }
    }
}
