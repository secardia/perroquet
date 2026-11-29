import AppKit
import PerroquetCore
import SwiftUI

/// Main window content: a sidebar of pages and the selected page.
struct MainWindow: View {
    /// Scene identifier used to open the window.
    static let id = "main"

    /// A page of the sidebar, in display order.
    enum Page: Hashable {
        /// General page.
        case general
        /// Shortcuts page.
        case shortcuts
        /// Microphone page.
        case microphone
        /// To review page.
        case review
        /// Validated page.
        case validated

        /// Sidebar and window title.
        var title: LocalizedStringKey {
            switch self {
            case .general: "General"
            case .shortcuts: "Shortcuts"
            case .microphone: "Microphone"
            case .review: "To review"
            case .validated: "Validated"
            }
        }
    }

    @Environment(AnnotationStore.self) private var annotation
    @Environment(ValidatedStore.self) private var validated
    @Environment(MainNavigation.self) private var navigation

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 200)
            let page = navigation.page
            Group {
                switch page {
                case .general: GeneralSettingsView()
                case .shortcuts: ShortcutSettingsView()
                case .microphone: MicrophoneSettingsView()
                case .review: AnnotationView()
                case .validated: ValidatedListView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle(page.title)
            .toolbar(removing: .title)
            .toolbarBackground(.hidden, for: .windowToolbar)
        }
        .background(AppColors.background)
        .containerBackground(AppColors.background, for: .window)
        .preferredColorScheme(.dark)
        .frame(minWidth: 920, minHeight: 540)
        .task {
            await annotation.reload()
            await validated.reload()
        }
        .onAppear {
            navigation.page = .general
            MainWindowPresenter.showInDock()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            if MainWindowPresenter.concernsMainWindow(note) {
                MainWindowPresenter.showInDock()
                Task {
                    await annotation.reload()
                    await validated.reload()
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { note in
            if MainWindowPresenter.concernsMainWindow(note) {
                navigation.page = .general
                MainWindowPresenter.hideFromDock()
            }
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            sidebarHeader("Dictation")
            row(.general, icon: "gearshape")
            row(.shortcuts, icon: "keyboard")
            row(.microphone, icon: "mic")
            sidebarHeader("Data").padding(.top, 10)
            row(.review, icon: "text.badge.checkmark", count: annotation.pendingCount)
            row(
                .validated, icon: "checkmark.circle", count: validated.validatedCount,
                highlightsIncrease: navigation.page == .review)
            Spacer()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    private func sidebarHeader(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(AppColors.textTertiary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
    }

    private func row(
        _ page: Page, icon: String, count: Int = 0, highlightsIncrease: Bool = false
    ) -> some View {
        SidebarRow(
            title: page.title, icon: icon, count: count, isSelected: navigation.page == page,
            highlightsIncrease: highlightsIncrease
        ) { navigation.page = page }
    }
}

/// Sidebar row: rounded, filled when selected, red-orange icon only on the selected page, count in a gray pill.
/// When `highlightsIncrease` is on, a rising count rolls up and the pill flashes red-orange.
private struct SidebarRow: View {
    let title: LocalizedStringKey
    let icon: String
    let count: Int
    let isSelected: Bool
    let highlightsIncrease: Bool
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Count shown in the pill, set inside an animation so the digits can roll.
    @State private var shownCount = 0
    /// Whether the pill is in its highlighted state, just after an increase.
    @State private var isHighlighted = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 13))
                    .foregroundStyle(isSelected ? AppColors.accent : AppColors.textTertiary)
                    .frame(width: 18)
                Text(title)
                    .font(.system(size: 13))
                    .foregroundStyle(isSelected ? AppColors.textPrimary : AppColors.text)
                Spacer()
                if shownCount > 0 {
                    Text(verbatim: String(shownCount))
                        .font(.system(size: 11, weight: .medium))
                        .monospacedDigit()
                        .contentTransition(.numericText(value: Double(shownCount)))
                        .foregroundStyle(isHighlighted ? AppColors.accent : AppColors.textSecondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(isHighlighted ? AppColors.accentMuted : AppColors.button))
                        .scaleEffect(isHighlighted && !reduceMotion ? 1.25 : 1)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: ControlCorners.button, style: .continuous)
                    .fill(isSelected ? AppColors.selection : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: ControlCorners.button, style: .continuous))
        }
        .buttonStyle(.plain)
        .focusable(false)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .onChange(of: count, initial: true) { old, new in
            guard highlightsIncrease, new > old else {
                shownCount = new
                return
            }
            withAnimation(.spring(duration: 0.35, bounce: 0.5)) {
                shownCount = new
                isHighlighted = true
            } completion: {
                withAnimation(.easeOut(duration: 0.6).delay(0.4)) { isHighlighted = false }
            }
        }
    }
}
