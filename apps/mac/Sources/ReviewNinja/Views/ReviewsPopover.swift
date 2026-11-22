import ReviewCore
import SwiftUI

/// Automations that review code, which are shown among the reviewers rather than on their own.
let reviewingBots: Set<String> = ["Codex"]

extension PullDetail {
    var reviewBots: [BotSummary] { bots.filter { reviewingBots.contains($0.name) } }

    /// The reviewers who decide the review: those who approved, and those yet to review.
    var deciders: [ReviewerState] { reviewers.filter { $0.state == .approved || $0.state == nil } }

    /// Amber while anyone is yet to review, green once everyone has approved.
    var reviewsBadge: BotStatus? {
        let people = deciders
        if people.isEmpty { return nil }
        return people.contains { $0.state == nil } ? .warning : .success
    }
}

private func reviewLabel(_ state: ReviewState?) -> String {
    switch state {
    case .approved: "Approved"
    case .changesRequested: "Changes requested"
    case .commented: "Commented"
    case .dismissed: "Dismissed"
    case .pending: "Pending"
    case nil: "Requested"
    }
}

private struct ReviewStateIcon: View {
    let state: ReviewState?

    var body: some View {
        switch state {
        case .approved: Image(systemName: "checkmark").foregroundStyle(Color.diffAdd)
        case .changesRequested: Image(systemName: "xmark").foregroundStyle(Color.diffDel)
        case .commented: Image(systemName: "text.bubble").foregroundStyle(.secondary)
        default: Image(systemName: "circle.dashed").foregroundStyle(.tertiary)
        }
    }
}

/// A reviewing bot's summary without the "Code review:" its row already implies.
private func reviewText(_ text: String) -> String {
    let rest = text.replacing(#/^Code review: /#, with: "")
    return rest.prefix(1).uppercased() + rest.dropFirst()
}

/// A bot's logo in place of an avatar.
struct BotFace: View {
    let bot: BotSummary
    let size: CGFloat

    var body: some View {
        if let logo = BrandLogo.bots[bot.name] {
            logo.fill(.primary)
                .frame(width: size * 0.62, height: size * 0.62)
                .frame(width: size, height: size)
                .background(Color.primary.opacity(0.12), in: Circle())
                // Opaque, as the faces overlap.
                .background(Color(nsColor: .windowBackgroundColor), in: Circle())
        } else {
            Avatar(actor: Actor(login: bot.name, avatarURL: bot.avatarURL), size: size)
        }
    }
}

/// The deciding reviewers' faces, overlapping.
struct ReviewFaces: View {
    let detail: PullDetail

    var body: some View {
        let faces = detail.deciders.map { Avatar(actor: $0.reviewer, size: 18) }
        if faces.isEmpty {
            Image(systemName: "person.2").font(.system(size: 13)).foregroundStyle(.primary)
        } else {
            HStack(spacing: -5) {
                ForEach(Array(faces.prefix(3).enumerated()), id: \.offset) { _, face in
                    face.overlay {
                        Circle().strokeBorder(Color(nsColor: .windowBackgroundColor), lineWidth: 1.5).padding(-1.5)
                    }
                }
                if faces.count > 3 {
                    Text("+\(faces.count - 3)")
                        .font(.system(size: 9.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                        .frame(minWidth: 18, minHeight: 18)
                        .background(Color(nsColor: .windowBackgroundColor), in: Capsule())
                        .overlay { Capsule().fill(Color.primary.opacity(0.12)) }
                }
            }
        }
    }
}

/// A reviewing bot, highlighted under the pointer and opening its review when clicked.
private struct BotReviewRow: View {
    let bot: BotSummary
    @State private var hovering = false
    @Environment(\.openURL) private var openURL

    var body: some View {
        let label = HStack(spacing: 8) {
            BotFace(bot: bot, size: 20)
            Text(bot.name).fontWeight(.medium)
            Spacer(minLength: 8)
            BotStatusIcon(status: bot.status).font(.system(size: 10, weight: .bold))
            Text(reviewText(bot.text)).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.trailing)
        }
        .padding(.horizontal, 8)
        .frame(minHeight: 30)
        .background(
            hovering && bot.url != nil ? Color.primary.opacity(0.08) : Color.clear, in: RoundedRectangle(cornerRadius: 5)
        )
        .contentShape(Rectangle())
        .onHover { hovering = $0 }

        if let url = bot.url {
            Button { openURL(url) } label: { label }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .help("Open the review on GitHub")
                .handCursor()
        } else {
            label
        }
    }
}

/// Everyone reviewing the pull request, people and automations alike.
struct ReviewsPopover: View {
    let detail: PullDetail

    var body: some View {
        let bots = detail.reviewBots
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("Reviews").fontWeight(.semibold)
                Spacer()
                decision.font(.system(size: 12))
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 6)

            VStack(alignment: .leading, spacing: 0) {
                if detail.reviewers.isEmpty && bots.isEmpty {
                    Text("No reviewers yet").foregroundStyle(.tertiary).padding(.horizontal, 8).frame(height: 30)
                }
                ForEach(detail.reviewers, id: \.reviewer.login) { entry in
                    HStack(spacing: 8) {
                        Avatar(actor: entry.reviewer, size: 20)
                        Text(entry.reviewer.login).fontWeight(.medium).lineLimit(1)
                        Spacer(minLength: 8)
                        ReviewStateIcon(state: entry.state).font(.system(size: 10, weight: .bold))
                        Text(reviewLabel(entry.state)).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 30)
                }
                ForEach(bots, id: \.id) { BotReviewRow(bot: $0) }
            }
            .padding(.horizontal, 6)
            .padding(.bottom, 6)
        }
        .font(.system(size: 13))
        .frame(width: 320)
    }

    private var decision: Text {
        switch detail.summary.reviewDecision {
        case .approved: Text("Approved").foregroundStyle(Color.diffAdd)
        case .changesRequested: Text("Changes requested").foregroundStyle(Color.diffDel)
        case .reviewRequired: Text("Review required").foregroundStyle(.secondary)
        case nil: Text("")
        }
    }
}
