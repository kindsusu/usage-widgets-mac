import SwiftUI

/// Popover / desktop card content. Same view for both; the card hides the header buttons.
struct UsagePanelView: View {
    @ObservedObject var controller: UsageController
    var isCard = false
    var onMenu: () -> Void = {}
    var onClose: () -> Void = {}
    var onOpenApp: () -> Void = {}

    @Environment(\.colorScheme) private var scheme
    private var palette: Palette { Palette(dark: scheme == .dark) }

    var body: some View {
        let content = PopoverContent.make(controller.state, now: controller.now)
        VStack(alignment: .leading, spacing: 0) {
            header(content)
            if let notice = content.notice, !isCard {
                HStack {
                    Text(notice)
                    Spacer(minLength: 6)
                    Button { controller.dismissNotice() } label: { Text("×") }
                        .buttonStyle(.plain)
                        .accessibilityLabel("변경 알림 닫기")
                }
                .modifier(CalloutStyle(palette: palette))
            }
            if let callout = content.callout {
                VStack(alignment: .leading, spacing: 2) {
                    Text(callout.title).fontWeight(.semibold)
                    Text(callout.message).fixedSize(horizontal: false, vertical: true)
                }
                .modifier(CalloutStyle(palette: palette))
            }
            if let summary = content.summary {
                Text(summary).font(.system(size: 12)).foregroundStyle(palette.muted.swiftUI).padding(.top, 12)
            }
            ForEach(Array(content.meters.enumerated()), id: \.element.id) { index, meter in
                if index > 0 { Divider().overlay(palette.line.swiftUI) }
                meterView(meter)
            }
            ForEach(content.extras, id: \.self) { extra in
                Text(extra).modifier(CalloutStyle(palette: palette))
            }
            footer(content)
        }
        .padding(17)
        .frame(width: 320, alignment: .leading)
        .foregroundStyle(palette.text.swiftUI)
        .font(.system(size: 13))
        .onExitCommand { if !isCard { onClose() } }
    }

    private func header(_ content: PopoverContent) -> some View {
        HStack(spacing: 6) {
            Image(nsImage: BrandMark.image(for: controller.state.kind, size: 18))
                .accessibilityHidden(true)
            Text(content.title).font(.system(size: 17, weight: .semibold)).lineLimit(1).fixedSize()
            Text(content.plan)
                .font(.system(size: 12)).foregroundStyle(palette.muted.swiftUI)
                .lineLimit(1).truncationMode(.tail)
                .padding(.horizontal, 7).padding(.vertical, 1)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(palette.line.swiftUI))
                .layoutPriority(-1)
            Spacer(minLength: 4)
            if !isCard {
                Button(action: onMenu) { Text("•••").frame(width: 26, height: 26) }
                    .buttonStyle(.plain).foregroundStyle(palette.muted.swiftUI)
                    .accessibilityLabel("사용량 메뉴 열기")
                Button(action: onClose) { Text("×").font(.system(size: 18)).frame(width: 26, height: 26) }
                    .buttonStyle(.plain).foregroundStyle(palette.muted.swiftUI)
                    .accessibilityLabel("상세 닫기")
            }
        }
        .padding(.bottom, 12)
        .overlay(alignment: .bottom) { Rectangle().fill(palette.line.swiftUI).frame(height: 1) }
    }

    private func meterView(_ meter: MeterModel) -> some View {
        let color = palette.fill(meter.level).swiftUI
        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text(meter.name).font(.system(size: 14, weight: .semibold))
                Text(meter.state.text).font(.system(size: 11))
                    .foregroundStyle(meter.level == .ok ? palette.muted.swiftUI : color)
                Spacer()
                Text("\(meter.remaining)%").font(.system(size: 21, weight: .semibold).monospacedDigit())
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(palette.track.swiftUI)
                    Capsule().fill(color).frame(width: geo.size.width * CGFloat(meter.remaining) / 100)
                }
            }
            .frame(height: 5)
            if let relative = meter.resetRelative {
                (Text("초기화 ") + Text(relative).fontWeight(.semibold).foregroundColor(palette.text.swiftUI)
                    + Text(meter.resetAbsolute.map { " · " + $0 } ?? ""))
                    .font(.system(size: 12)).foregroundStyle(palette.muted.swiftUI)
                    .padding(.top, 1)
            }
        }
        .padding(.vertical, 9)
        .accessibilityElement(children: .combine)
    }

    private func footer(_ content: PopoverContent) -> some View {
        HStack {
            Text(content.footer).font(.system(size: 12)).foregroundStyle(palette.muted.swiftUI)
            Spacer()
            Button(content.buttonTitle) {
                switch content.buttonAction {
                case .refresh: controller.refresh(manual: true)
                case .openApp: onOpenApp()
                }
            }
            .disabled(!content.buttonEnabled)
            .controlSize(.small)
        }
        .padding(.top, 10)
        .overlay(alignment: .top) { Rectangle().fill(palette.line.swiftUI).frame(height: 1) }
        .padding(.top, 7)
    }
}

private struct CalloutStyle: ViewModifier {
    let palette: Palette
    func body(content: Content) -> some View {
        content
            .font(.system(size: 13))
            .padding(.horizontal, 10).padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.soft.swiftUI, in: RoundedRectangle(cornerRadius: 7))
            .padding(.top, 10)
    }
}
