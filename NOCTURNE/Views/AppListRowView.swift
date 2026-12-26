import SwiftUI

struct AppListRowView: View {
    let app: ManagedApp
    let onUpdate: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(nsImage: AppIconCache.shared.icon(for: app.path))
                .resizable()
                .interpolation(.high)
                .antialiased(true)
                .aspectRatio(contentMode: .fit)
                .frame(width: 36, height: 36)

            VStack(alignment: .leading, spacing: 3) {
                Text(app.name)
                    .font(.body.weight(.medium))
                    .lineLimit(1)

                subtitleView
            }

            Spacer(minLength: 8)

            trailingControl
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var subtitleView: some View {
        if app.phase.isActive {
            VStack(alignment: .leading, spacing: 4) {
                Text(app.phase.compactStatusText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
                if let progress = app.phase.numericProgress {
                    ProgressView(value: progress)
                        .progressViewStyle(.linear)
                        .controlSize(.mini)
                }
            }
        } else if case .failed(let msg) = app.phase {
            Text(msg)
                .font(.caption)
                .foregroundStyle(.red)
                .lineLimit(1)
        } else if app.phase == .completed {
            Text("Updated to \(app.installedVersion)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        } else if app.hasUpdate, let info = app.updateInfo {
            HStack(spacing: 4) {
                Text(app.installedVersion)
                    .foregroundStyle(.secondary)
                Text("→")
                    .foregroundStyle(.tertiary)
                Text(info.cleanDisplayVersion)
                    .foregroundStyle(.primary)
                    .fontWeight(.medium)
                if let size = info.formattedSize {
                    Text("· \(size)")
                        .foregroundStyle(.tertiary)
                }
            }
            .font(.caption)
            .monospacedDigit()
            .lineLimit(1)
        } else {
            HStack(spacing: 5) {
                Text(app.installedVersion)
                    .monospacedDigit()
                Text("·")
                Text(app.effectiveChannel.displayName)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
    }

    @ViewBuilder
    private var trailingControl: some View {
        if app.phase.isActive {
            ProgressView()
                .controlSize(.small)
        } else if app.phase == .checking {
            ProgressView()
                .controlSize(.small)
        } else if app.phase == .completed {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.secondary)
                .font(.body)
        } else if app.hasUpdate && app.canAutoInstall {
            Button("Update", action: onUpdate)
                .buttonStyle(.glass)
                .controlSize(.small)
        } else if case .failed = app.phase {
            Button("Retry", action: onUpdate)
                .buttonStyle(.glass)
                .controlSize(.small)
        }
    }
}
